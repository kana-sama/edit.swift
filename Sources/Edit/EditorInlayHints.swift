import AppKit
import CoreText

/// Paint beside laid-out source rows. Hints never participate in TextKit measurement or hit testing.
@MainActor
final class EditorInlayHints {
    private weak var editor: EditorTextView?
    private(set) var hints: [LSPInlayHint] = []
    private var transientBaseline: [LSPInlayHint]?
    private var carets: [Int] = []
    private var pointerInWindow: NSPoint?
    var isEmpty: Bool { hints.isEmpty }

    init(editor: EditorTextView) { self.editor = editor }

    func install(_ updated: [LSPInlayHint], replacingBuffer: Bool = false) {
        if replacingBuffer {
            transientBaseline = nil
        } else if transientBaseline != nil {
            transientBaseline = updated
            if !updated.isEmpty { return }
        }
        guard hints != updated, let editor else { return }
        let trackingChanged = isEmpty != updated.isEmpty
        hints = updated
        if isEmpty { pointerInWindow = nil }
        if trackingChanged && !editor.hasPointerHovers { editor.updateTrackingAreas() }
        carets = editor.caretSelections.map { editor.activeEnd(of: $0) }
        editor.refreshTextForeground(redraw: true)
    }

    func pointerMoved(to point: NSPoint?) {
        guard !isEmpty, let editor, pointerInWindow != point else { return }
        if let previous = pointerInWindow { editor.invalidateInlayHints(near: previous) }
        pointerInWindow = point
        if let point { editor.invalidateInlayHints(near: point) }
    }

    func selectionDidChange(_ selections: [NSRange]? = nil) {
        guard !isEmpty, let editor else { return }
        let updated = (selections ?? editor.caretSelections).map { editor.activeEnd(of: $0) }
        guard carets != updated else { return }
        carets = updated
        editor.refreshTextForeground(redraw: true)
    }

    func sourceDidEdit(_ changes: [EditorTextChange], transient: Bool) {
        if transient, transientBaseline == nil { transientBaseline = hints }
        guard !hints.isEmpty else { return }
        defer { editor?.refreshTextForeground(redraw: true) }
        guard !changes.isEmpty else { hints = []; return }
        let changes = changes.sorted { $0.range.location < $1.range.location }
        var index = 0
        var delta = 0
        hints = hints.compactMap { hint in
            while index < changes.count, changes[index].range.upperBound < hint.offset {
                delta += changes[index].delta
                index += 1
            }
            if index < changes.count, changes[index].range.location <= hint.offset { return nil }
            var moved = hint
            moved.offset += delta
            // Keep parameter positions usable while waiting for the next server snapshot.
            if let end = hint.parameters.map(\.argument.upperBound).max() {
                for change in changes[index...].prefix(while: { $0.range.location <= hint.offset + end }).reversed() {
                    let start = change.range.location - hint.offset
                    for i in moved.parameters.indices {
                        var range = moved.parameters[i].argument
                        if start + change.range.length <= range.location && start < range.location {
                            range.location += change.delta
                        } else if start <= range.upperBound {
                            guard start >= range.location, start + change.range.length <= range.upperBound else { return nil }
                            range.length += change.delta
                        }
                        moved.parameters[i].argument = range
                    }
                }
            }
            return moved
        }
    }

    func restoreAfterTransientEdit() {
        guard let baseline = transientBaseline else { return }
        transientBaseline = nil
        install(baseline)
        selectionDidChange()
    }

    private struct Placement {
        var frame: NSRect
        var opacity: CGFloat = 1
        let baseline: CGFloat
        var line: CTLine
        let active: [NSRange]
        let label: String
    }

    private func firstHint(at offset: Int) -> Int {
        var start = 0
        var end = hints.count
        while start < end {
            let middle = start + (end - start) / 2
            if hints[middle].offset < offset { start = middle + 1 }
            else { end = middle }
        }
        return start
    }

    private func placements(includingHidden: Bool = false) -> [Placement] {
        guard !isEmpty, let editor, let layout = editor.textLayoutManager,
              let viewport = layout.textViewportLayoutController.viewportRange else { return [] }
        let visible = editor.charRange(viewport, in: layout)
        let messages = editor.diagnosticMessageFrames(in: visible)
        let sourceFont = editor.font ?? EditorTextView.defaultFont
        let font = MonospaceFont.regular.at(sourceFont.pointSize * 0.9)
        let gap = ("0000000000" as NSString).size(withAttributes: [.font: sourceFont]).width
        let pointer = pointerInWindow.map { editor.convert($0, from: nil) }
        let caretRows = Set(carets.compactMap { offset in
            visible.location <= offset && offset <= visible.upperBound ? editor.laidOutLineBounds(at: offset)?.minY : nil
        })
        // The scroll view extends under glass panels. Measure from the exposed buffer’s leading edge.
        let scroll = editor.enclosingScrollView
        let left = scroll?.visibleContentOrigin.x ?? editor.visibleRect.minX
        let right = scroll.map { $0.contentView.bounds.maxX - $0.contentInsets.right } ?? editor.visibleRect.maxX
        let column = ceil(left + (right - left) * 0.75)
        let edge = min(right, editor.visibleRect.maxX) - 8
        let ellipsis = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: [
            .font: font, .foregroundColor: NSColor.secondaryLabelColor,
        ]))
        var result: [Placement] = []
        var pending: [Placement] = []
        var contentEnd: CGFloat = 0

        // Measure the complete row before deciding whether to borrow space from the left.
        func finishRow() {
            guard let width = pending.last?.frame.maxX else { return }
            defer { pending.removeAll(keepingCapacity: true) }
            let preferred = max(column, contentEnd + 20)
            let start = min(preferred, max(left, contentEnd + gap, edge - width))
            // Fade the entire group together, including the space between type and call.
            let row = pending[0].frame
            var opacity: CGFloat = 1
            if !caretRows.contains(row.minY) {
                if let pointer {
                    let dx = max(0, start - pointer.x, pointer.x - min(edge, start + width))
                    let dy = max(0, row.minY - pointer.y, pointer.y - row.maxY)
                    let t = max(0, 1 - hypot(dx, dy) / (4 * row.height))
                    opacity = t * t * (3 - 2 * t)
                } else {
                    opacity = 0
                }
            }
            guard includingHidden || opacity > 0 else { return }
            for var item in pending {
                item.opacity = opacity
                item.frame.origin.x += start
                let available = edge - item.frame.minX
                if item.frame.width > available {
                    guard available > font.pointSize * 2,
                          let truncated = CTLineCreateTruncatedLine(item.line, available, .end, ellipsis) else { break }
                    item.line = truncated
                    item.frame.size.width = CTLineGetTypographicBounds(truncated, nil, nil, nil)
                }
                result.append(item)
            }
        }

        for hint in hints[firstHint(at: visible.location)..<firstHint(at: visible.upperBound)] {
            guard let row = editor.laidOutLineMetrics(at: hint.offset) else { continue }
            if !includingHidden && !caretRows.contains(row.bounds.minY) {
                guard let pointer, abs(pointer.y - row.bounds.midY) < 4.5 * row.bounds.height else { continue }
            }
            if pending.last?.frame.minY != row.bounds.minY {
                finishRow()
                let lens = editor.testCodeLens?.trailingEdge(on: row.bounds) ?? 0
                let message = messages[row.bounds.minY] ?? 0
                contentEnd = max(row.bounds.maxX, lens, message)
            }
            guard contentEnd + 20 < edge else { continue }
            let x = pending.last.map { $0.frame.maxX + font.pointSize * 1.2 } ?? 0
            let text = NSMutableAttributedString(string: hint.label, attributes: [
                .font: font, .foregroundColor: NSColor.secondaryLabelColor,
            ])
            var active: [NSRange] = []
            for caret in carets {
                let relative = caret - hint.offset
                guard let match = hint.parameters.last(where: {
                    $0.argument.location <= relative && relative <= $0.argument.upperBound
                }) else { continue }
                text.addAttributes([.foregroundColor: NSColor.controlAccentColor,
                                    .font: MonospaceFont.bold.at(font.pointSize)], range: match.name)
                active.append(match.name)
            }
            let line = CTLineCreateWithAttributedString(text)
            let width = CTLineGetTypographicBounds(line, nil, nil, nil)
            let frame = NSRect(x: x, y: row.bounds.minY, width: width, height: row.bounds.height)
            pending.append(Placement(frame: frame, baseline: row.baseline, line: line, active: active, label: hint.label))
        }
        finishRow()
        return result
    }

#if EDIT_AGENT_CHECKS
    var layoutFramesForCheck: [NSRect] { placements(includingHidden: true).map(\.frame) }
    var visibleForCheck: [(frame: NSRect, opacity: CGFloat)] { placements().map { ($0.frame, $0.opacity) } }
    var activeForCheck: [String] {
        placements().flatMap { item in item.active.map { (item.label as NSString).substring(with: $0) } }
    }
#endif

    func draw(in dirtyRect: NSRect, context: CGContext) {
        for item in placements() where item.frame.intersects(dirtyRect) {
            context.saveGState()
            context.setAlpha(item.opacity)
            context.clip(to: item.frame)
            context.translateBy(x: item.frame.minX, y: item.baseline)
            context.scaleBy(x: 1, y: -1)
            context.textMatrix = .identity
            context.textPosition = .zero
            CTLineDraw(item.line, context)
            context.restoreGState()
        }
    }
}
