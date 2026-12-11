import AppKit

@MainActor
enum JJEditorCheck {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = "JJ editor: " + message }
    }

    static func run(in document: DocumentWindow, captureWrappedTrack: ((NSWindow) throws -> Void)? = nil) async throws {
        let window = document.window
        let editor = document.editor
        let scroll = document.scrollView
        defer { window.close() }

        let row = String(repeating: "long text ", count: 18) + "\n"
        let starts = (0..<240).map { $0 * row.utf16.count }
        let marks: [JJLineMark] = [
            JJLineMark(kind: .insertion, lines: 2..<5),
            JJLineMark(kind: .deletion, lines: 70..<70),
            JJLineMark(kind: .conflict, lines: 150..<155),
        ]
        let sampleBackground = NSColor(srgbRed: 0.2, green: 0.6, blue: 0.4, alpha: 1)
        scroll.backgroundColor = sampleBackground
        editor.backgroundColor = sampleBackground
        editor.string = String(repeating: row, count: starts.count)
        let previousOverview = EditorOverviewGeometry(editor: editor, lineStarts: starts)
        let reservation = EditorLayoutSpacing.Block(id: .replacement, paragraph: starts[2], edge: .after, height: 72)
        editor.layoutSpacing.set([reservation], for: .find)
        let expandedOverview = EditorOverviewGeometry(editor: editor, lineStarts: starts)
        guard abs(expandedOverview.position(at: 150) - previousOverview.position(at: 150) - 72) < 0.5,
              abs(expandedOverview.height - previousOverview.height - 72) < 0.5 else {
            throw Failure("include earlier editor reservations in both overview positioning and the offscreen jump")
        }
        editor.layoutSpacing.set([], for: .find)
        let selection = NSRange(location: 2, length: 3)
        editor.setSelectedRange(selection)
        window.makeFirstResponder(editor)

        for style: NSScroller.Style in [.legacy, .overlay] {
            editor.setJJLineMarks([])
            scroll.scrollerStyle = style
            window.layoutIfNeeded()
            editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
            scroll.scrollToVisibleContentOrigin(NSPoint(x: 34, y: 0))
            let before = scroll.visibleContentOrigin
            guard scroll.scrollerStyle == style, let scroller = scroll.verticalScroller, let parent = scroll.superview else {
                throw Failure("missing native \(style) scrollbar")
            }
            let slot = scroller.rect(for: .knobSlot)
            guard !slot.isEmpty, before.x > 0 else { throw Failure("sample has no scroll range") }
            func point(at fraction: CGFloat) -> NSPoint {
                let y = scroller.isFlipped ? slot.minY + slot.height * fraction : slot.maxY - slot.height * fraction
                return scroller.convert(NSPoint(x: slot.midX, y: y), to: nil)
            }
            let destination = point(at: 152.5 / CGFloat(starts.count))
            let unmarked = point(at: 0.43)
            let unmarkedHit = scroll.hitTest(parent.convert(unmarked, from: nil))
            let nativeHit = scroll.hitTest(parent.convert(destination, from: nil))
            let editorPaint = try editorBodyPaint(in: scroll)
            editor.setJJLineMarks(marks, lineStarts: starts)
            guard try editorBodyPaint(in: scroll) == editorPaint else {
                throw Failure("markers cover the editor body in \(style)")
            }
            guard editor.jjLineMarks == marks,
                  scroll.hitTest(parent.convert(unmarked, from: nil)) === unmarkedHit,
                  let marker = scroll.hitTest(parent.convert(destination, from: nil)), marker !== nativeHit,
                  let click = NSEvent.mouseEvent(with: .leftMouseDown, location: destination, modifierFlags: [],
                                                 timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                 eventNumber: 0, clickCount: 1, pressure: 1) else {
                throw Failure("exposed marker and unmarked track route clicks in \(style)")
            }
            editor.suspendJJMarkerNavigation()
            guard editor.jjLineMarks == marks, scroll.hitTest(parent.convert(destination, from: nil)) === nativeHit else {
                throw Failure("pending markers stay visible and yield clicks to the native scroll view in \(style)")
            }
            editor.setJJLineMarks(marks, lineStarts: starts)
            guard scroll.hitTest(parent.convert(destination, from: nil)) === marker else {
                throw Failure("a matching refresh restores marker clicks in \(style)")
            }

            marker.mouseDown(with: click)
            guard let layout = editor.textLayoutManager,
                  let location = layout.location(layout.documentRange.location, offsetBy: starts[150]),
                  let target = layout.textLayoutFragment(for: location), target.state == .layoutAvailable else {
                throw Failure("marker destination is laid out")
            }
            let targetCenter = target.layoutFragmentFrame.midY + editor.textContainerOrigin.y
            let visible = scroll.documentVisibleRect
            guard targetCenter > visible.minY, targetCenter < visible.maxY,
                  abs(scroll.visibleContentOrigin.x - before.x) < 1,
                  editor.selectedRange() == selection, window.firstResponder === editor else {
                throw Failure("marker scroll preserves horizontal viewport, selection, and focus in \(style)")
            }
            if style == .legacy {
                let thumb = scroller.convert(NSPoint(x: scroller.rect(for: .knob).midX,
                                                    y: scroller.rect(for: .knob).midY), to: nil)
                guard scroll.hitTest(parent.convert(thumb, from: nil)) === scroller else {
                    throw Failure("native scrollbar thumb retains its hit target")
                }
            }
        }

        scroll.scrollToVisibleContentOrigin(.zero)
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        guard let line = editor.lineBounds(at: starts[3]) else { throw Failure("lay out a visible gutter mark") }
        let gutterX = editor.convert(scroll.visibleContentOrigin, to: scroll).x
        let sample = NSRect(x: max(gutterX, scroll.contentView.frame.minX) + 3,
                            y: scroll.convert(line, from: editor).midY, width: 1, height: 1)
        func gutterPixel() throws -> NSColor {
            let bitmap = try capture(scroll, in: sample)
            guard let color = bitmap.colorAt(x: 0, y: 0) else { throw Failure("sample the gutter") }
            return color
        }
        let painted = try gutterPixel()
        editor.setJJLineMarks([])
        guard try gutterPixel() != painted else { throw Failure("draw the gutter mark on the running editor") }
        editor.setJJLineMarks(marks, lineStarts: starts)
        editor.suspendJJMarkerNavigation()
        editor.insertText("edited ", replacementRange: NSRange(location: 0, length: 0))
        guard try gutterPixel() == painted else { throw Failure("keep the gutter painted before a new diff arrives") }

        try await checkWrappedTrack(captureWindow: captureWrappedTrack)
        try checkTrackAfterResize(in: document)
        try checkGutterUnderTitlebar(in: document)
        try checkGutterTransparency()
    }

    private static func checkWrappedTrack(captureWindow: ((NSWindow) throws -> Void)?) async throws {
        let bounds = NSRect(x: 0, y: 0, width: 680, height: 480)
        let window = EditorFocusCheckWindow(contentRect: bounds, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        let (scroll, editor) = EditorTextView.scrollingEditor(in: bounds)
        scroll.scrollerStyle = .overlay
        window.contentView = scroll
        defer { window.close() }
        let long = String(repeating: "long words ", count: 22)
        let changedLine = 120
        let lines = (0..<200).map { $0 < 60 || $0 == changedLine ? long : "short" }
        editor.string = lines.joined(separator: "\n")
        editor.isEditable = false
        let starts = EditorTextRows(in: editor.string as NSString, range: NSRange(location: 0, length: editor.string.utf16.count)).starts
        let selection = NSRange(location: 2, length: 4)
        editor.setSelectedRange(selection)
        window.makeFirstResponder(editor)
        let mark = JJLineMark(kind: .insertion, lines: changedLine..<(changedLine + 1))
        editor.setJJLineMarks([mark], lineStarts: starts)
        var previousFraction: CGFloat?

        func layoutText(wrap: Bool, width: CGFloat) throws -> Int {
            window.setContentSize(NSSize(width: width, height: bounds.height))
            editor.setWordWrap(wrap)
            scroll.scrollToVisibleContentOrigin(.zero)
            window.layoutIfNeeded()
            guard let manager = editor.textLayoutManager else { throw Failure("find native wrapped text") }
            manager.textViewportLayoutController.layoutViewport()
            let first = manager.textLayoutFragment(for: manager.documentRange.location)
            guard let rows = first?.textLineFragments.count, wrap == (rows > 1) else {
                throw Failure("exercise the requested wrap mode before checking the track")
            }
            return rows
        }

        func clickMark(at fraction: CGFloat, centering: Bool = true, targetY: () -> CGFloat?) async throws {
            guard let scroller = scroll.verticalScroller, let parent = scroll.superview else {
                throw Failure("find the native scrollbar")
            }
            let slot = scroller.rect(for: .knobSlot)
            let y = scroller.isFlipped ? slot.minY + slot.height * fraction : slot.maxY - slot.height * fraction
            let destination = scroller.convert(NSPoint(x: slot.midX, y: y), to: nil)
            func markerHit() -> NSView? {
                let view = scroll.hitTest(parent.convert(destination, from: nil))
                return view is any ClickTarget ? view : nil
            }
            for _ in 0..<100 where markerHit() == nil { try await Task.sleep(for: .milliseconds(10)) }
            guard let marker = markerHit(),
                  let click = NSEvent.mouseEvent(with: .leftMouseDown, location: destination, modifierFlags: [],
                                                 timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                 eventNumber: 0, clickCount: 1, pressure: 1) else {
                throw Failure("hit the change mark at the native visual fraction \(fraction)")
            }
            let strip = NSRect(x: marker.bounds.midX - 1, y: 0, width: 2, height: marker.bounds.height)
            let beforeClick = try capture(marker, in: strip).tiffRepresentation
            marker.mouseDown(with: click)
            let visible = scroll.documentVisibleRect
            guard let target = targetY(), centering ? abs(target - visible.midY) <= 1 : (visible.minY...visible.maxY).contains(target),
                  editor.selectedRange() == selection, window.firstResponder === editor else {
                throw Failure("center the start of the clicked change without disturbing selection or focus")
            }
            let thumb = scroller.rect(for: .knob)
            guard (thumb.minY - 1...thumb.maxY + 1).contains(y) else {
                throw Failure("place the native thumb over the clicked change after reflow")
            }
            window.layoutIfNeeded()
            guard try capture(marker, in: strip).tiffRepresentation == beforeClick else {
                throw Failure("preserve the painted mark when its source line enters the viewport")
            }
        }

        for (wrap, width) in [(false, CGFloat(680)), (true, 680), (true, 480), (false, 480)] {
            let rows = try layoutText(wrap: wrap, width: width)
            let before = 60 * rows + changedLine - 60
            let total = 61 * rows + lines.count - 61
            let fraction = (CGFloat(before) + CGFloat(rows) / 2) / CGFloat(total)
            if wrap, let previousFraction, abs(fraction - previousFraction) < 0.01 {
                throw Failure("resize the test enough to change the mark's vertical position")
            }
            previousFraction = fraction
            try await clickMark(at: fraction) { editor.laidOutLineBounds(at: starts[changedLine])?.minY }
        }

        let rows = try layoutText(wrap: true, width: 480)
        var base = lines
        base[changedLine] = String(repeating: "past words ", count: 22)
        let analysis = JJLineDiff.analyze(base: base.joined(separator: "\n"), current: editor.string,
                                          isConflicted: false, recordedConflict: nil)
        guard let change = analysis.hunks.first, change.mark.kind == .replacement else {
            throw Failure("prepare a wrapped replacement in a read-only revision")
        }
        editor.setJJLineMarks(analysis.marks, lineStarts: analysis.lineStarts, hunks: analysis.hunks)
        guard editor.jjInlineDiff?.expandAll() == true else { throw Failure("expand the wrapped replacement") }
        let before = 60 * rows + changedLine - 60
        let total = 62 * rows + lines.count - 61
        // Hit the removed edge and the live edge of the same mark. Either click lands at the removed row.
        for position in [CGFloat(before) + CGFloat(rows) * 0.25, CGFloat(before) + CGFloat(rows) * 1.75] {
            scroll.scrollToVisibleContentOrigin(.zero)
            editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
            try await clickMark(at: position / CGFloat(total)) { editor.jjInlineDiff?.expandedRegion(for: change.mark)?.minY }
        }
        try captureWindow?(window)

        let current = editor.string + "\n"
        editor.string = current
        editor.setSelectedRange(selection)
        scroll.scrollToVisibleContentOrigin(.zero)
        let deletion = JJLineDiff.analyze(base: current + long + "\n", current: current,
                                          isConflicted: false, recordedConflict: nil)
        editor.setJJLineMarks(deletion.marks, lineStarts: deletion.lineStarts, hunks: deletion.hunks)
        guard let lastChange = deletion.hunks.first, lastChange.mark.lines == lines.count..<lines.count,
              editor.jjInlineDiff?.expandAll() == true else { throw Failure("expand a wrapped deletion at EOF") }
        let liveRows = total - rows
        let layout = EditorProjectedTextLayout(text: current, style: .init(editor: editor, wrapsToEditor: true))
        guard let height = await layout.lineBoundaryOffsets(deletion.lineStarts)?.last,
              abs(height - CGFloat(liveRows) * layout.style.lineHeight) <= 0.5 else {
            throw Failure("exclude the trailing insertion row from the scrollbar's document height")
        }
        let endFraction = (CGFloat(liveRows) + CGFloat(rows) / 2) / CGFloat(total)
        try await clickMark(at: endFraction, centering: false) { editor.jjInlineDiff?.expandedRegion(for: lastChange.mark)?.minY }
    }

    private static func checkGutterTransparency() throws {
        let bounds = NSRect(x: 0, y: 0, width: 720, height: 480)
        let window = EditorFocusCheckWindow(contentRect: bounds, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        let (scroll, editor) = EditorTextView.scrollingEditor(in: bounds)
        window.contentView = scroll
        window.makeFirstResponder(editor)
        defer { window.close() }
        let row = String(repeating: "M", count: 240) + "\n"
        let starts = [0, 1] + (0..<80).map { 2 + $0 * row.utf16.count }
        editor.string = "\n\n" + String(repeating: row, count: 80)
        window.layoutIfNeeded()
        editor.setJJLineMarks([JJLineMark(kind: .insertion, lines: 0..<1),
                               JJLineMark(kind: .conflict, lines: 3..<4)], lineStarts: starts)

        func pixel(x: CGFloat, at offset: Int) throws -> NSColor {
            guard let line = editor.laidOutLineBounds(at: offset) else { throw Failure("lay out the current line at \(offset)") }
            let sample = NSRect(x: scroll.safeAreaRect.minX + x, y: scroll.convert(line, from: editor).midY,
                                width: 1, height: 1)
            guard let color = try capture(scroll, in: sample).colorAt(x: 0, y: 0) else {
                throw Failure("sample the current-line background")
            }
            return color
        }

        for horizontalOffset: CGFloat in [0, 55] {
            for activeLine in [0, 1] {
                editor.setSelectedRange(NSRange(location: activeLine, length: 0))
                scroll.scrollToVisibleContentOrigin(NSPoint(x: horizontalOffset, y: 0))
                editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
                editor.refreshCurrentLine()
                let active = try pixel(x: 25, at: activeLine)
                let inactive = try pixel(x: 25, at: 1 - activeLine)
                guard active != inactive, try pixel(x: 1, at: activeLine) == active,
                      try pixel(x: 1, at: 1 - activeLine) == inactive,
                      try pixel(x: 3, at: 0) != (activeLine == 0 ? active : inactive) else {
                    throw Failure("extend the current-line background through the gutter while keeping the marker visible")
                }
            }
        }

        func gutterSample(at line: Int, inset: CGFloat, width: CGFloat) throws -> NSBitmapImageRep {
            guard let bounds = editor.laidOutLineBounds(at: starts[line]) else { throw Failure("lay out text under the gutter") }
            let row = scroll.convert(bounds, from: editor)
            return try capture(scroll, in: NSRect(x: scroll.safeAreaRect.minX + inset, y: row.minY,
                                                  width: width, height: row.height))
        }

        guard scroll.visibleContentOrigin.x > 0 else { throw Failure("scroll wide text beneath the gutter") }
        let unmarked = try gutterSample(at: 2, inset: 0, width: 7)
        let hatched = try gutterSample(at: 3, inset: 3, width: 1)
        editor.setJJLineMarks([])
        let bare = try gutterSample(at: 2, inset: 0, width: 7)
        let bareHatching = try gutterSample(at: 3, inset: 3, width: 1)
        guard let bareText = bare.representation(using: .png, properties: [:]),
              bareText == unmarked.representation(using: .png, properties: [:]),
              bareText != (try gutterSample(at: 0, inset: 0, width: 7)).representation(using: .png, properties: [:]) else {
            throw Failure("leave horizontally scrolled glyphs visible between gutter marks")
        }
        let hatchCoverage = (0..<hatched.pixelsHigh).map { y in
            hatched.colorAt(x: 0, y: y) != bareHatching.colorAt(x: 0, y: y)
        }
        guard hatchCoverage.contains(true), hatchCoverage.contains(false) else {
            throw Failure("show text in the gaps between purple conflict strokes")
        }

        window.appearance = NSAppearance(named: .darkAqua)
        let markers = [3, 65].map { NSRange(location: starts[$0], length: row.utf16.count) }
        editor.setJJConflictHighlights(markers.map { .init(range: $0, role: .marker) })
        for marker in markers.reversed() {
            editor.scrollRangeToVisible(NSRange(location: marker.location, length: 1))
            editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
            guard let line = editor.laidOutLineBounds(at: marker.location) else { throw Failure("lay out the scrolled marker") }
            let sample = NSRect(x: editor.textContainerOrigin.x + 2, y: ceil(line.minY) + 1, width: 1, height: 1)
            guard let pixel = try capture(editor, in: sample).colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB),
                  pixel.blueComponent > pixel.greenComponent + 0.07 else {
                throw Failure("paint the violet marker band in the first scroll frame at \(marker.location)")
            }
        }
    }

    private static func checkGutterUnderTitlebar(in document: DocumentWindow) throws {
        let window = document.window
        let editor = document.editor
        let scroll = document.scrollView
        let row = String(repeating: "long test line ", count: 24) + "\n"
        let starts = (0..<80).map { $0 * row.utf16.count }
        let marker = JJLineMark(kind: .replacement, lines: 0..<6)
        editor.string = String(repeating: row, count: starts.count)
        window.layoutIfNeeded()
        scroll.scrollToVisibleContentOrigin(.zero)
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        guard let splitLine = editor.lineBounds(at: starts[3]) else {
            throw Failure("lay out a changed range that can scroll under the titlebar")
        }

        let gutterX = scroll.safeAreaRect.minX + 3
        for horizontalOffset: CGFloat in [0, 55] {
            editor.setJJLineMarks([])
            scroll.scrollToVisibleContentOrigin(NSPoint(x: horizontalOffset, y: splitLine.minY))
            editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
            guard let covered = editor.lineBounds(at: starts[2]), let exposed = editor.lineBounds(at: starts[4]),
                  abs(scroll.visibleContentOrigin.x - horizontalOffset) < 1 else {
                throw Failure("scroll a changed range with the sidebars open")
            }
            let titlebarBottom = window.contentLayoutRect.maxY
            guard editor.convert(covered, to: nil).midY > titlebarBottom,
                  editor.convert(exposed, to: nil).midY < titlebarBottom else {
                throw Failure("straddle the titlebar edge with the marked text")
            }
            let documentX = editor.convert(NSPoint(x: gutterX, y: 0), from: scroll).x
            let samples = [covered, exposed].map { NSRect(x: documentX, y: $0.midY, width: 1, height: 1) }
            let barePixels = try samples.map { try capture(editor, in: $0).colorAt(x: 0, y: 0) }
            editor.setJJLineMarks([marker], lineStarts: starts)
            for (sample, barePixel) in zip(samples, barePixels) {
                guard let barePixel, let painted = try capture(editor, in: sample).colorAt(x: 0, y: 0),
                      painted != barePixel else {
                    throw Failure("paint the same document gutter above and below the titlebar edge")
                }
            }
        }
    }

    private static func checkTrackAfterResize(in document: DocumentWindow) throws {
        let window = document.window
        let editor = document.editor
        let scroll = document.scrollView
        editor.setJJLineMarks([])
        editor.string = "one\ntwo\nthree\nfour\n"
        var frame = window.frame
        frame.size.width = 1120
        window.setFrame(frame, display: false)
        document.setFolder(FileManager.default.temporaryDirectory)
        document.toggleSidebarFocus(.worktree)
        scroll.scrollerStyle = .overlay
        window.layoutIfNeeded()
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        let undockedEdge = scroll.safeAreaRect.maxX
        let mark = JJLineMark(kind: .insertion, lines: 1..<2)
        let starts = [0, 4, 8, 14]
        editor.setJJLineMarks([mark], lineStarts: starts)

        document.restoreTerminal(DocumentTerminalState(
            panel: TerminalPanelState(dock: .right, spaces: [], selectedSpace: nil, nextSpaceNumber: 1),
            sizes: TerminalDockSizes(), isVisible: true, wasFocused: false
        ))
        window.layoutIfNeeded()
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()

        func checkShortTrack(previousEdge: CGFloat) throws {
            let clip = scroll.contentView
            let rightEdge = scroll.safeAreaRect.maxX
            guard document.isTerminalDockedRight, let sidebar = document.documentSplitView.arrangedSubviews.last,
                  abs(scroll.convert(sidebar.bounds, from: sidebar).minX - rightEdge) < 2,
                  rightEdge + 100 < scroll.bounds.maxX, editor.frame.height <= clip.bounds.height else {
                throw Failure("put the scrollbar at the exposed edge of a split editor with a short document")
            }
            let size = scroll.verticalScroller?.controlSize ?? .regular
            let width = NSScroller.scrollerWidth(for: size, scrollerStyle: .overlay)
            let idle = NSScroller(frame: NSRect(x: 0, y: 0, width: width, height: 120))
            idle.controlSize = size
            idle.scrollerStyle = .overlay
            idle.knobProportion = 0.5
            let center = rightEdge - width + idle.rect(for: .knob).midX
            let y = scroll.isFlipped ? clip.frame.minY + clip.frame.height * 0.375 : clip.frame.maxY - clip.frame.height * 0.375
            let strip = NSRect(x: center - 5, y: y, width: 10, height: 1)
            let oldEdge = NSRect(x: center + previousEdge - rightEdge, y: y, width: 1, height: 1)
            let painted = try capture(scroll, in: strip)
            let paintedBody = try capture(scroll, in: oldEdge).colorAt(x: 0, y: 0)
            editor.setJJLineMarks([])
            try checkCenteredMark(painted: painted, bare: capture(scroll, in: strip), strip: strip)
            guard let paintedBody,
                  try capture(scroll, in: oldEdge).colorAt(x: 0, y: 0) == paintedBody else {
                throw Failure("clear the short document's previous scrollbar position after the split changes")
            }
        }
        try checkShortTrack(previousEdge: undockedEdge)
        let dockedEdge = scroll.safeAreaRect.maxX
        editor.setJJLineMarks([mark], lineStarts: starts)
        frame.size.width += 250
        window.setFrame(frame, display: false)
        window.layoutIfNeeded()
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        guard scroll.safeAreaRect.maxX > dockedEdge + 100 else {
            throw Failure("resize the exposed editor pane beside Terminal")
        }
        try checkShortTrack(previousEdge: dockedEdge)

        let row = "A long line for the scrollbar check.\n"
        editor.string = String(repeating: row, count: 240)
        window.layoutIfNeeded()
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        scroll.scrollToVisibleContentOrigin(.zero)
        scroll.flashScrollers()
        guard let scroller = scroll.verticalScroller else { throw Failure("show the overlay scrollbar beside Terminal") }
        let slot = scroller.rect(for: .knobSlot)
        let knob = scroller.rect(for: .knob)
        let fraction = 0.75
        let markY = scroller.isFlipped ? slot.minY + slot.height * fraction : slot.maxY - slot.height * fraction
        let point = NSPoint(x: knob.midX, y: markY)
        guard slot.contains(point), !knob.contains(point) else {
            throw Failure("sample the overlay track outside its thumb")
        }
        let origin = scroll.convert(point, from: scroller)
        let strip = NSRect(x: origin.x - 5, y: origin.y, width: 10, height: 1)
        let bareTrack = try capture(scroll, in: strip)
        editor.setJJLineMarks([JJLineMark(kind: .insertion, lines: 174..<186)],
                             lineStarts: (0..<240).map { $0 * row.utf16.count })
        try checkCenteredMark(painted: capture(scroll, in: strip), bare: bareTrack, strip: strip)
    }

    private static func checkCenteredMark(painted: NSBitmapImageRep, bare: NSBitmapImageRep, strip: NSRect) throws {
        let pixels = (0..<painted.pixelsWide).filter { x in
            painted.colorAt(x: x, y: 0) != bare.colorAt(x: x, y: 0)
        }
        guard let first = pixels.first, let last = pixels.last else { throw Failure("paint the scrollbar mark") }
        let scale = CGFloat(painted.pixelsWide) / strip.width
        let width = CGFloat(last + 1 - first) / scale
        let center = CGFloat(first + last + 1) / (2 * scale)
        guard abs(width - 8.0 / 3.0) <= 1 / scale, abs(center - strip.width / 2) <= 0.5 else {
            throw Failure("paint a slim mark centered on the resting scrollbar (width \(width), center \(center))")
        }
    }

    private static func editorBodyPaint(in scroll: NSScrollView) throws -> [NSColor] {
        let bitmap = try capture(scroll, in: scroll.bounds)
        return try [2, 3, 4].map { row in
            guard let color = bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh * row / 6) else {
                throw Failure("sample the rendered editor body")
            }
            return color
        }
    }

    private static func capture(_ view: NSView, in rect: NSRect) throws -> NSBitmapImageRep {
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: rect) else {
            throw Failure("capture the editor")
        }
        view.cacheDisplay(in: rect, to: bitmap)
        return bitmap
    }
}
