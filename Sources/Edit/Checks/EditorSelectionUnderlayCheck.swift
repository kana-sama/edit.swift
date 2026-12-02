import AppKit

@MainActor
enum EditorSelectionUnderlayCheck {
    static func run(in document: DocumentWindow) throws {
        let (window, editor, scroll) = (document.window, document.editor, document.scrollView)
        defer { window.close() }
        window.setContentSize(NSSize(width: 1060, height: 600))
        document.performFind(.toggleSidebar)
        document.togglePanel(.right)
        document.focusContent()
        guard let split = window.contentViewController as? NSSplitViewController,
              let inspector = split.splitViewItems.last, inspector.behavior == .inspector else {
            throw Failure("open the trailing inspector")
        }

        let lines = ["first", "middle", "", "last", String(repeating: "wide ", count: 20)]
        editor.string = lines.joined(separator: "\n")
        let text = editor.string as NSString
        let middle = text.range(of: "middle")
        let last = text.range(of: "last")
        let selection = NSRange(2..<(last.location + 2))
        let clip = scroll.contentView
        func pixel(at x: CGFloat, onRowAt offset: Int) throws -> NSColor {
            guard let row = editor.laidOutLineBounds(at: offset) else { throw Failure("lay out row at \(offset)") }
            let y = clip.convert(row, from: editor).midY
            let point = NSRect(x: x.rounded(.down), y: y.rounded(.down), width: 1, height: 1)
            let rect = scroll.convert(point, from: clip)
            guard clip.bounds.contains(point), let bitmap = scroll.bitmapImageRepForCachingDisplay(in: rect) else {
                throw Failure("capture \(point) in editor clip \(clip.bounds)")
            }
            scroll.cacheDisplay(in: rect, to: bitmap)
            guard let color = bitmap.colorAt(x: 0, y: 0) else { throw Failure("sample the editor underlay") }
            return color
        }

        for wrapped in [false, true] {
            editor.setWordWrap(wrapped)
            window.layoutIfNeeded()
            editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
            for x in wrapped ? [0] : [0, editor.frame.width] {
                editor.setSelectedRange(selection)
                scroll.scrollToVisibleContentOrigin(NSPoint(x: x, y: 0))
                editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
                let panel = clip.convert(inspector.viewController.view.bounds, from: inspector.viewController.view)
                let outside = panel.minX - 30
                let selected = try pixel(at: outside, onRowAt: middle.location)
                let plain = try pixel(at: outside, onRowAt: last.location)
                guard selected != plain else { throw Failure("see the multiline selection before the inspector") }
                let glassSamples = [panel.minX + 20, panel.maxX - 20]
                for underGlass in glassSamples {
                    for row in [middle.location, middle.upperBound + 1, last.location] {
                        let actual = try pixel(at: underGlass, onRowAt: row)
                        let expected = row == last.location ? plain : selected
                        guard actual == expected else {
                            throw Failure("continue the selection under the inspector at x=\(underGlass), row=\(row), wrap=\(wrapped), scroll=\(scroll.visibleContentOrigin), editor=\(editor.frame), panel=\(panel), expected=\(expected), actual=\(actual)")
                        }
                    }
                }
                editor.setSelectedRange(NSRange(location: selection.location, length: 0))
                editor.refreshCurrentLine()
                for underGlass in glassSamples {
                    guard try pixel(at: underGlass, onRowAt: middle.location) == plain else {
                        throw Failure("clear the selection under the inspector when the range collapses at x=\(underGlass)")
                    }
                }
            }
        }

        guard window.alphaValue == 0, window.ignoresMouseEvents, !NSApp.isActive else {
            throw Failure("prepare the isolated scrolling window")
        }
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.orderBack(nil)
        editor.setWordWrap(false)
        editor.setSelectedRange(selection)
        scroll.scrollToVisibleContentOrigin(.zero)
        window.layoutIfNeeded()
        let initialPanel = editor.convert(inspector.viewController.view.bounds, from: inspector.viewController.view)
        let start = max(0, editor.bounds.maxX - initialPanel.midX)
        scroll.scrollToVisibleContentOrigin(NSPoint(x: start, y: 0))
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        window.displayIfNeeded()
        CATransaction.flush()

        guard let backing = editor.layer,
              let selectedRow = editor.laidOutLineBounds(at: middle.location),
              let lastRow = editor.laidOutLineBounds(at: last.location),
              let sample = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let bytes = sample.data?.assumingMemoryBound(to: UInt32.self) else {
            throw Failure("read the submitted editor layer")
        }
        func backingPixel(_ x: CGFloat, _ y: CGFloat) -> UInt32 {
            sample.clear(CGRect(x: 0, y: 0, width: 1, height: 1))
            sample.saveGState()
            sample.translateBy(x: -floor(x), y: -floor(y))
            backing.render(in: sample)
            sample.restoreGState()
            return bytes.pointee
        }
        let panel = editor.convert(inspector.viewController.view.bounds, from: inspector.viewController.view)
        guard panel.minX < editor.bounds.maxX, editor.bounds.maxX < panel.maxX else {
            throw Failure("place the editor boundary inside the glass (panel \(panel), editor \(editor.bounds))")
        }
        let reference = backingPixel(panel.minX - 30, selectedRow.midY)
        let plain = backingPixel(panel.minX - 30, lastRow.midY)
        guard reference != plain else { throw Failure("resolve selected pixels in the submitted frame") }

        // A trackpad can move the clip on the compositor before AppKit repaints it.
        // Read the backing that will enter at the right of the inspector during that scroll.
        let step: CGFloat = 96
        let incoming = panel.maxX + step - 8
        let color = backingPixel(incoming, selectedRow.midY)
        guard color == reference else {
            throw Failure("keep selection on the first horizontal scroll frame at x=\(incoming), old panel=\(panel), editor=\(editor.frame), expected=\(reference), actual=\(color)")
        }
        guard backingPixel(incoming, lastRow.midY) != reference else {
            throw Failure("keep the last partially selected row clear during horizontal scrolling")
        }
        guard scroll.scrollToVisibleContentOrigin(NSPoint(x: start + step, y: 0)),
              editor.convert(inspector.viewController.view.bounds, from: inspector.viewController.view).contains(
                NSPoint(x: incoming, y: selectedRow.midY)
              ) else { throw Failure("scroll the sampled backing under the inspector") }
    }

    private struct Failure: LocalizedError {
        let detail: String
        init(_ detail: String) { self.detail = detail }
        var errorDescription: String? { "Failed editor selection check: \(detail)." }
    }
}
