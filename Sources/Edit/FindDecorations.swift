import AppKit

@MainActor
final class FindDecorations {
    private static let activeOutline = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 1, green: 0.82, blue: 0.36, alpha: 1)
            : NSColor(srgbRed: 0.58, green: 0.23, blue: 0.02, alpha: 1)
    }

    private struct OverlayMatches {
        var snapshot: String
        var ranges: [NSRange]
        var selected: NSRange?
    }

    private struct PreviewRows {
        let text: String
        let rows: EditorTextRows
        let layout: EditorProjectedTextLayout
    }

    private weak var editor: EditorTextView?
    private var ranges: [NSRange] = []
    private var selected: NSRange?
    private var preview: (NSRange, String)?
    private var snapshot = "" { didSet { bufferDidChange() } }
    private var overlayMatches: OverlayMatches? { didSet { bufferDidChange() } }
    private var snapshotMatchesBuffer: Bool?
    private var matchRects: [NSRect] = []
    private var activeRects: [NSRect] = []
    private var previewAccessibility: NSView?
    private var proposedRows: PreviewRows?
    private var sourceBands: [NSRect] = []
    private var sourceChanges: [NSRect] = []
    private var proposedBand: NSRect?
    private var proposedChange = NSRange()
    private var previewSourceRange: NSRange?
    private var layingOut = false

    #if EDIT_AGENT_CHECKS
    var visibleHighlightsForCheck: [NSRect] { matchRects + activeRects }
    #endif

    init(editor: EditorTextView) {
        self.editor = editor
        editor.findDecorations = self
    }

    func bufferDidChange() { snapshotMatchesBuffer = nil }

    private func matchesBuffer(in editor: EditorTextView) -> Bool {
        if let snapshotMatchesBuffer { return snapshotMatchesBuffer }
        let matches = editor.textStorage?.mutableString.isEqual(to: overlayMatches?.snapshot ?? snapshot) == true
        snapshotMatchesBuffer = matches
        return matches
    }

    func update(snapshot: String, ranges: [NSRange], selected: NSRange?, preview: (NSRange, String)?) {
        guard !(self.snapshot as NSString).isEqual(to: snapshot) || self.ranges != ranges || self.selected != selected ||
                self.preview?.0 != preview?.0 || self.preview?.1 != preview?.1 else { return }
        self.snapshot = snapshot
        self.ranges = ranges
        self.selected = selected
        self.preview = preview
        layout()
    }

    func sourceDidEdit(from previous: String, to text: String, edits: [EditorTextEdit], checkingBoundaries: Bool) -> Bool {
        guard !ranges.isEmpty, (snapshot as NSString).isEqual(to: previous) else { return false }
        // The storage notification updates the offsets. The viewport callback lays them out afterward.
        snapshot = text
        ranges = EditorTextEdit.moving(ranges, through: edits, checkingBoundaries: checkingBoundaries)
        if let selected {
            self.selected = EditorTextEdit.moving([selected], through: edits, checkingBoundaries: checkingBoundaries).first
        }
        preview = nil
        return true
    }

    func clearActiveMatch() { selected = nil }

    func showOverlayMatches(in snapshot: String, ranges: [NSRange], selected: NSRange?) {
        overlayMatches = OverlayMatches(snapshot: snapshot, ranges: ranges, selected: selected)
        layout()
    }

    func overlaySourceDidEdit(_ storage: NSTextStorage, edits: [EditorTextEdit]?, checkingBoundaries: Bool) {
        guard var matches = overlayMatches, !matches.ranges.isEmpty else { return }
        let text = storage.string
        let changes = edits ?? [EditorTextEdit.change(in: storage, from: matches.snapshot, to: text)]
        matches.snapshot = text
        matches.ranges = EditorTextEdit.moving(matches.ranges, through: changes, checkingBoundaries: checkingBoundaries)
        matches.selected = matches.selected.flatMap {
            EditorTextEdit.moving([$0], through: changes, checkingBoundaries: checkingBoundaries).first
        }
        overlayMatches = matches
    }

    func hideOverlayMatches() {
        guard overlayMatches != nil else { return }
        overlayMatches = nil
        layout()
    }

    func refreshPreviewLayout() {
        if preview != nil || proposedRows != nil { layout() }
    }

    func layout(updatingPreview: Bool = true) {
        guard let editor, let manager = editor.textLayoutManager, !layingOut else { return }
        layingOut = true
        defer { layingOut = false }

        let ranges = overlayMatches?.ranges ?? self.ranges
        let selected = overlayMatches == nil ? self.selected : overlayMatches?.selected
        let showsPreview = overlayMatches == nil && preview != nil
        if (ranges.isEmpty && selected == nil && !showsPreview) || !matchesBuffer(in: editor) {
            setHighlightRects(matches: [], active: [], in: editor)
            if updatingPreview { clearRenderedPreview() }
            return
        }

        // A replacement preview can change paragraph spacing. Reserve it outside TextKit's layout callback.
        if updatingPreview {
            if showsPreview { updatePreview(in: editor) }
            else { clearRenderedPreview() }
        }
        guard let viewport = manager.textViewportLayoutController.viewportRange else {
            setHighlightRects(matches: [], active: [], in: editor)
            return
        }
        let visible = editor.charRange(viewport, in: manager)
        guard visible.location >= 0, visible.location != NSNotFound, visible.length > 0 else {
            setHighlightRects(matches: [], active: [], in: editor)
            return
        }

        var visibleMatches: [NSRange] = []
        var index = firstRangeEnding(after: visible.location, in: ranges)
        while index < ranges.count && ranges[index].location < NSMaxRange(visible) {
            let range = ranges[index]
            if range != selected && previewSourceRange.map({ NSIntersectionRange($0, range).length == 0 }) != false {
                visibleMatches.append(range)
            }
            index += 1
        }
        let matchRects = editor.matchHighlightRects(for: visibleMatches)
        let activeRects = previewSourceRange == nil ? selected.map { editor.highlightRects(for: [$0]) } ?? [] : []
        setHighlightRects(matches: matchRects, active: activeRects, in: editor)
    }

    private func setHighlightRects(matches: [NSRect], active: [NSRect], in editor: EditorTextView) {
        guard matches != matchRects || active != activeRects else { return }
        let previous = (matchRects + activeRects).reduce(NSRect.null) { $0.union($1) }
        let next = (matches + active).reduce(NSRect.null) { $0.union($1) }
        matchRects = matches
        activeRects = active
        if !previous.isNull { editor.setNeedsDisplay(previous.insetBy(dx: -2, dy: -2)) }
        if !next.isNull && previous != next { editor.setNeedsDisplay(next.insetBy(dx: -2, dy: -2)) }
    }

    func drawHighlights(in dirtyRect: NSRect) {
        drawPreview(in: dirtyRect)
        if !matchRects.isEmpty {
            NSColor.systemYellow.withAlphaComponent(0.30).setFill()
            for rect in matchRects where rect.intersects(dirtyRect) { rect.intersection(dirtyRect).fill() }
        }
        if !activeRects.isEmpty {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: dirtyRect).addClip()
            NSColor.systemOrange.withAlphaComponent(0.65).setFill()
            Self.activeOutline.setStroke()
            let damage = dirtyRect.insetBy(dx: -2, dy: -2)
            for rect in activeRects where rect.intersects(damage) {
                // AppKit paints its selection over the fill while the Find field has focus.
                // Keep the full stroke outside that selection.
                let outline = NSBezierPath(roundedRect: rect.insetBy(dx: -1, dy: -1), xRadius: 3, yRadius: 3)
                outline.lineWidth = 2
                outline.fill()
                outline.stroke()
            }
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    private func firstRangeEnding(after offset: Int, in ranges: [NSRange]) -> Int {
        var lower = 0
        var upper = ranges.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if NSMaxRange(ranges[middle]) <= offset {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        return lower
    }

    private func updatePreview(in editor: EditorTextView) {
        guard let (range, replacement) = preview, let manager = editor.textLayoutManager else {
            clearRenderedPreview()
            return
        }
        let source = snapshot as NSString
        guard range.location >= 0, NSMaxRange(range) <= source.length, source.length > 0 else {
            clearRenderedPreview()
            return
        }
        let start = LineEditing.line(at: range.location, in: source).start
        let last = LineEditing.line(at: max(range.location, NSMaxRange(range) - 1), in: source)
        let end = max(last.contentEnd, NSMaxRange(range))
        let live = NSRange(location: start, length: end - start)
        let old = source.substring(with: live)
        let added = (old as NSString).replacingCharacters(
            in: NSRange(location: range.location - start, length: range.length), with: replacement
        )
        let style = EditorProjectedTextLayout.Style(editor: editor)
        let proposed: PreviewRows
        if let cached = proposedRows, cached.text == added, cached.layout.style == style {
            proposed = cached
        } else {
            let text = added as NSString
            let rows = EditorTextRows(in: text, range: NSRange(location: 0, length: text.length), includingTrailingLine: true)
            proposed = PreviewRows(text: added, rows: rows, layout: EditorProjectedTextLayout(text: added, style: style))
            proposedRows = proposed
        }

        let paragraph = source.lineRange(for: NSRange(location: min(last.start, source.length - 1), length: 0)).location
        let atEmptyLastLine = last.start == source.length
        let height = CGFloat(proposed.rows.count + (atEmptyLastLine ? 1 : 0)) * style.lineHeight
        editor.layoutSpacing.set([.init(id: .replacement, paragraph: paragraph, edge: .after, height: height)], for: .find)
        let previous = previewBounds
        let viewport = manager.textViewportLayoutController.viewportRange.map { editor.charRange($0, in: manager) }
        let origin = editor.textContainerOrigin
        let visible = viewport.flatMap { range -> NSRange? in
            let known = NSIntersectionRange(NSRange(location: start, length: last.end - start), range)
            guard known.length > 0 else { return nil }
            return source.lineRange(for: known)
        }
        var bands: [NSRect] = []
        if let visible {
            var offset = max(start, visible.location)
            let limit = min(last.end, NSMaxRange(visible))
            while offset < limit {
                if let line = editor.laidOutLineBounds(at: offset) {
                    bands.append(NSRect(x: editor.bounds.minX, y: line.minY, width: editor.bounds.width, height: line.height))
                }
                offset = NSMaxRange(source.lineRange(for: NSRange(location: offset, length: 0)))
            }
        }
        var changes: [NSRect] = []
        if let visible, let segment = editor.textRange(NSIntersectionRange(range, visible), in: manager),
           !segment.isEmpty {
            manager.enumerateTextSegments(in: segment, type: .standard, options: .rangeNotRequired) { _, rect, _, _ in
                if !rect.isEmpty {
                    changes.append(rect.offsetBy(dx: origin.x, dy: origin.y))
                }
                return true
            }
        }
        let reserved = editor.layoutSpacing.rect(for: .replacement)
        if atEmptyLastLine, let reserved {
            bands.append(NSRect(x: reserved.minX, y: reserved.minY, width: reserved.width, height: style.lineHeight))
            proposedBand = NSRect(x: reserved.minX, y: reserved.minY + style.lineHeight,
                                  width: reserved.width, height: reserved.height - style.lineHeight)
        } else {
            proposedBand = reserved
        }
        previewSourceRange = live
        sourceBands = bands
        sourceChanges = changes
        proposedChange = NSRange(location: range.location - start, length: replacement.utf16.count)
        invalidatePreview(previous, editor: editor)
        updateAccessibility(label: "Replace \(old) with \(added)", editor: editor)
    }

    private var previewBounds: NSRect {
        sourceBands.reduce(proposedBand ?? .null) { $0.union($1) }
    }

    private func invalidatePreview(_ previous: NSRect, editor: EditorTextView) {
        let dirty = previous.union(previewBounds).intersection(editor.visibleRect)
        if !dirty.isEmpty { editor.setNeedsDisplay(dirty) }
    }

    private func updateAccessibility(label: String, editor: EditorTextView) {
        let frame = previewBounds.intersection(editor.visibleRect)
        guard !frame.isEmpty else {
            previewAccessibility?.isHidden = true
            return
        }
        let element = previewAccessibility ?? PreviewAccessibility()
        if previewAccessibility == nil {
            editor.addSubview(element)
            element.setAccessibilityElement(true)
            element.setAccessibilityRole(.staticText)
            previewAccessibility = element
        }
        if element.frame != frame { element.frame = frame }
        element.setAccessibilityLabel(label)
        element.isHidden = false
    }

    func clearPreview() {
        preview = nil
        clearRenderedPreview()
    }

    private func clearRenderedPreview() {
        guard let editor else { return }
        let previous = previewBounds
        previewAccessibility?.isHidden = true
        proposedRows = nil
        proposedBand = nil
        previewSourceRange = nil
        sourceBands = []
        sourceChanges = []
        editor.layoutSpacing.set([], for: .find)
        invalidatePreview(previous, editor: editor)
    }

    private func drawPreview(in dirtyRect: NSRect) {
        NSColor.systemRed.withAlphaComponent(0.22).setFill()
        for band in sourceBands where band.intersects(dirtyRect) { band.intersection(dirtyRect).fill() }
        NSColor.systemRed.withAlphaComponent(0.42).setFill()
        for rect in sourceChanges where rect.intersects(dirtyRect) { rect.intersection(dirtyRect).fill() }
        guard let editor, let band = proposedBand, let proposedRows, band.intersects(dirtyRect),
              let context = NSGraphicsContext.current?.cgContext else { return }
        let clipped = band.intersection(dirtyRect)
        NSColor.systemGreen.withAlphaComponent(0.22).setFill()
        clipped.fill()
        proposedRows.layout.draw(proposedRows.rows, at: NSPoint(x: editor.textContainerOrigin.x, y: band.minY),
                                 dirtyRect: clipped, in: context, highlights: [proposedChange],
                                 highlightColor: NSColor.systemGreen.withAlphaComponent(0.42))
    }
}

// The painted preview follows the live text layout. This view only exposes its VoiceOver description.
private final class PreviewAccessibility: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
