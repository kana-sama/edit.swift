import AppKit
import CoreText

struct DiagnosticEntry: Equatable {
    let text: String
    let severity: DiagnosticSeverity
}

struct EditorDiagnosticHover: Equatable {
    let anchor: NSRect
    let entries: [DiagnosticEntry]
}

extension EditorTextView {
    private static let diagnosticTrailingSpace: CGFloat = 8

    private var diagnosticGap: CGFloat {
        ("0000" as NSString).size(withAttributes: [.font: font ?? Self.defaultFont]).width
    }

    func rebuildDiagnosticMessages() {
        let font = font ?? Self.defaultFont
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true
        ]
        func textLine(_ text: String) -> CTLine {
            CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        }
        func makeMessage(_ entries: [DiagnosticEntry]) -> DiagnosticMessage? {
            guard let first = entries.first else { return nil }
            let summary = first.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let suffix = entries.count > 1 ? "  +\(entries.count - 1)" : ""
            return DiagnosticMessage(entries: entries,
                                     line: textLine(summary + suffix), truncation: textLine("…" + suffix))
        }
        diagnosticMessagesByLineEnd = Dictionary(grouping: diagnostics, by: \.lineEnd).compactMapValues {
            let entries = $0.filter { $0.message.contains { !$0.isWhitespace } }
                .sorted { $0.severity.rawValue < $1.severity.rawValue }
                .map { DiagnosticEntry(text: $0.message, severity: $0.severity) }
            return makeMessage(entries)
        }
        for (end, outputs) in Dictionary(grouping: leanInlineOutputs, by: { $0.sourceLine.upperBound })
            where diagnosticMessagesByLineEnd[end] == nil {
            diagnosticMessagesByLineEnd[end] = makeMessage(outputs.map { DiagnosticEntry(text: $0.message, severity: .information) })
        }
        updateDiagnosticWidth()
    }

    func updateDiagnosticWidth() {
        var width: CGFloat = 0
        diagnosticWidthsBeforeFix.removeAll(keepingCapacity: true)
        if !wrapsWords, !diagnosticMessagesByLineEnd.isEmpty, let source = textStorage?.mutableString {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font ?? Self.defaultFont, .paragraphStyle: defaultParagraphStyle ?? .default
            ]
            let gap = diagnosticGap
            let buttonWidths = testCodeLens?.unwrappedButtonWidths(in: source) ?? [:]
            for (end, message) in diagnosticMessagesByLineEnd where end <= source.length {
                let start = LineEditing.line(at: end, in: source).start
                let code = source.substring(with: NSRange(location: start, length: end - start)) as NSString
                let textEnd = textContainerOrigin.x + (textContainer?.lineFragmentPadding ?? 0)
                    + code.size(withAttributes: attributes).width
                let base = textEnd + (buttonWidths[end] ?? 0) + gap + messageWidth(message) + Self.diagnosticTrailingSpace
                diagnosticWidthsBeforeFix[end] = base
                width = max(width, base + quickFixLens.extraWidth(at: end))
            }
        }
        setDiagnosticMinimumWidth(width)
    }

    func includeQuickFixWidth(at end: Int) {
        guard let base = diagnosticWidthsBeforeFix[end] else { return }
        setDiagnosticMinimumWidth(max(diagnosticMinimumWidth, base + quickFixLens.extraWidth(at: end)))
    }

    private func setDiagnosticMinimumWidth(_ width: CGFloat) {
        let minimum = ceil(width)
        let previous = diagnosticMinimumWidth
        guard previous != minimum else { return }
        diagnosticMinimumWidth = minimum
        if frame.width < minimum {
            setFrameSize(NSSize(width: minimum, height: frame.height))
        } else if !wrapsWords, minimum < previous, frame.width <= previous,
                  let scroll = enclosingScrollView, let layout = textLayoutManager {
            let textWidth = ceil(layout.usageBoundsForTextContainer.maxX + 2 * textContainerOrigin.x)
            let width = max(scroll.contentSize.width, textWidth, minimum)
            if width < frame.width { setFrameSize(NSSize(width: width, height: frame.height)) }
        }
        needsDisplay = true
    }

    struct DiagnosticMessage {
        let entries: [DiagnosticEntry]
        var severity: DiagnosticSeverity { entries[0].severity }
        let line: CTLine
        let truncation: CTLine
    }

    var diagnosticViewport: NSRange? {
        guard hasDiagnosticDecorations, renameRange == nil, !hasMarkedText(), conflictEdits.isEmpty,
              let manager = textLayoutManager, let viewport = manager.textViewportLayoutController.viewportRange else { return nil }
        return charRange(viewport, in: manager)
    }

    var diagnosticRanges: [NSRange] { diagnostics.map(\.displayRange) }

    func diagnosticRects() -> [NSRect] {
        guard let visible = diagnosticViewport else { return [] }
        return diagnosticRects(for: diagnosticRanges, in: visible)
    }

    private func diagnosticRects(for ranges: [NSRange], in visible: NSRange) -> [NSRect] {
        var rects = highlightRects(for: ranges)
        if let window {
            for range in ranges where range.length == 0 && range.location >= visible.location
                && range.location <= visible.upperBound {
                let screen = firstRect(forCharacterRange: range, actualRange: nil)
                guard screen.height > 0 else { continue }
                let caret = convert(window.convertFromScreen(screen), from: nil)
                rects.append(NSRect(x: caret.minX, y: caret.minY, width: 6, height: caret.height))
            }
        }
        return rects
    }

    private struct DiagnosticRow {
        let end: Int
        let bounds: NSRect
        let baseline: CGFloat
        let message: DiagnosticMessage
    }

    private func diagnosticRows(in visible: NSRange) -> [DiagnosticRow] {
        diagnosticMessagesByLineEnd.compactMap { end, message in
            guard end >= visible.location, end <= visible.upperBound,
                  let row = diagnosticRowMetrics(at: end) else { return nil }
            return DiagnosticRow(end: end, bounds: row.bounds, baseline: row.baseline, message: message)
        }
    }

    func diagnosticMessageFrames(in visible: NSRange) -> [CGFloat: CGFloat] {
        var ends: [CGFloat: CGFloat] = [:]
        for row in diagnosticRows(in: visible) {
            ends[row.bounds.minY] = messageFrame(for: row).maxX
        }
        return ends
    }

    func diagnosticRowMetrics(at end: Int) -> (bounds: NSRect, baseline: CGFloat)? {
        guard let source = textStorage?.mutableString, end == source.length else { return laidOutLineMetrics(at: end) }
        return LineEditing.line(at: end, in: source).start < end
            ? laidOutLineMetrics(at: end - 1) : laidOutFinalEmptyLineMetrics()
    }

    private func messageWidth(_ message: DiagnosticMessage) -> CGFloat {
        ceil(CTLineGetTypographicBounds(message.line, nil, nil, nil))
    }

    private func messageFrame(for row: DiagnosticRow) -> NSRect {
        let gap = diagnosticGap
        let x = max(row.bounds.maxX, testCodeLens?.trailingEdge(on: row.bounds) ?? 0, quickFixLens.trailingEdge(at: row.end)) + gap
        let naturalWidth = messageWidth(row.message)
        // In wrap mode the text view already tracks the unobscured editor width.
        let width = wrapsWords ? min(naturalWidth, bounds.maxX - Self.diagnosticTrailingSpace - x) : naturalWidth
        let tokenWidth = ceil(CTLineGetTypographicBounds(row.message.truncation, nil, nil, nil))
        guard width > 0, width == naturalWidth || width >= max(gap, tokenWidth) else { return .zero }
        return NSRect(x: x, y: row.bounds.minY, width: width, height: row.bounds.height)
    }

    func diagnosticHover(at point: NSPoint) -> EditorDiagnosticHover? {
        guard !diagnosticsArePending, visibleRect.contains(point), let visible = diagnosticViewport else { return nil }
        for row in diagnosticRows(in: visible) where row.bounds.minY <= point.y && point.y < row.bounds.maxY {
            let lens = messageFrame(for: row).intersection(visibleRect)
            if lens.contains(point) {
                return EditorDiagnosticHover(anchor: lens, entries: row.message.entries)
            }
        }

        // Prefer the more specific underline, breaking ties in favor of errors.
        var match: (error: LSPError, anchor: NSRect)?
        for error in diagnostics {
            let range = error.displayRange
            guard range.location <= visible.upperBound, range.upperBound >= visible.location,
                  range.length < (match?.error.displayRange.length ?? Int.max)
                    || (range.length == match?.error.displayRange.length && match?.error.severity == .warning && error.severity == .error),
                  error.message.contains(where: { !$0.isWhitespace }),
                  let rect = diagnosticRects(for: [range], in: visible).first(where: { $0.contains(point) }) else { continue }
            match = (error, rect)
        }
        guard let match else { return nil }
        let entry = DiagnosticEntry(text: match.error.message, severity: match.error.severity)
        return EditorDiagnosticHover(anchor: match.anchor.intersection(visibleRect), entries: [entry])
    }

    private var usesDarkDiagnosticColors: Bool {
        effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    private var warningColor: NSColor {
        usesDarkDiagnosticColors ? .systemYellow : NSColor(srgbRed: 0.55, green: 0.36, blue: 0, alpha: 1)
    }

    func drawDiagnosticBackground(in clip: NSRect) {
        guard let visible = diagnosticViewport, !clip.isEmpty else { return }
        let error = NSColor(srgbRed: 228 / 255, green: 84 / 255, blue: 84 / 255, alpha: (usesDarkDiagnosticColors ? 27 : 32) / 255)
        let warning = NSColor.systemYellow.withAlphaComponent(0.12)
        let information = NSColor(srgbRed: 0, green: 183 / 255, blue: 228 / 255, alpha: 32 / 255)
        for row in diagnosticRows(in: visible) where row.bounds.minY < clip.maxY && row.bounds.maxY > clip.minY {
            switch row.message.severity {
            case .error: error.setFill()
            case .warning: warning.setFill()
            case .information: information.setFill()
            }
            let band = NSRect(x: clip.minX, y: row.bounds.minY, width: clip.width, height: row.bounds.height)
            band.intersection(clip).fill()
        }
    }

    private func drawDiagnosticMessages(in clip: NSRect, visible: NSRange) {
        // Dark uses Error Lens's foreground. Use a deeper red against the tinted light background.
        let error = usesDarkDiagnosticColors
            ? NSColor(srgbRed: 1, green: 100 / 255, blue: 100 / 255, alpha: 1)
            : NSColor(srgbRed: 174 / 255, green: 49 / 255, blue: 49 / 255, alpha: 1)
        let information = usesDarkDiagnosticColors
            ? NSColor(srgbRed: 0, green: 183 / 255, blue: 228 / 255, alpha: 1)
            : NSColor(srgbRed: 0, green: 104 / 255, blue: 137 / 255, alpha: 1)
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        for row in diagnosticRows(in: visible) where row.bounds.minY < clip.maxY && row.bounds.maxY > clip.minY {
            let area = messageFrame(for: row)
            guard area.intersects(clip) else { continue }
            let line = row.message.line
            let displayed: CTLine
            if wrapsWords, messageWidth(row.message) > area.width {
                let token = row.message.truncation
                displayed = CTLineCreateTruncatedLine(line, area.width, .end, token) ?? token
            } else {
                displayed = line
            }
            context.saveGState()
            context.clip(to: clip.intersection(area))
            context.translateBy(x: area.minX, y: row.baseline)
            context.scaleBy(x: 1, y: -1)
            context.textMatrix = .identity
            context.textPosition = .zero
            switch row.message.severity {
            case .error: context.setFillColor(error.cgColor)
            case .warning: context.setFillColor(warningColor.cgColor)
            case .information: context.setFillColor(information.cgColor)
            }
            CTLineDraw(displayed, context)
            context.restoreGState()
        }
    }

    func drawDiagnosticForeground(in dirtyRect: NSRect) {
        guard let visible = diagnosticViewport else { return }
        let clip = dirtyRect.intersection(bounds)
        guard !clip.isEmpty else { return }
        drawDiagnosticMessages(in: clip, visible: visible)
        drawUnderlines(.warning, in: clip, visible: visible)
        drawUnderlines(.error, in: clip, visible: visible)
    }

    private func drawUnderlines(_ severity: DiagnosticSeverity, in clip: NSRect, visible: NSRange) {
        let ranges = diagnostics.compactMap { $0.severity == severity ? $0.displayRange : nil }
        guard !ranges.isEmpty else { return }
        let rects = diagnosticRects(for: ranges, in: visible)
        (severity == .warning ? warningColor : NSColor.systemRed).setStroke()
        let path = NSBezierPath()
        path.lineWidth = 1
        path.lineJoinStyle = .round
        let step: CGFloat = 2
        for rect in rects where rect.intersects(clip) {
            let firstStep = max(0, floor((clip.minX - rect.minX) / step))
            var x = rect.minX + firstStep * step
            let end = min(rect.maxX, clip.maxX + step)
            let baseline = rect.maxY - 2
            var rising = firstStep.truncatingRemainder(dividingBy: 2) == 0
            var y = baseline + (rising ? 1 : -1)
            path.move(to: NSPoint(x: x, y: y))
            while x < end {
                let width = min(step, end - x)
                x += width
                y += rising ? -width : width
                path.line(to: NSPoint(x: x, y: y))
                rising.toggle()
            }
        }
        path.stroke()
    }
}
