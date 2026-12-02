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
    }

    private struct Failure: LocalizedError {
        let detail: String
        init(_ detail: String) { self.detail = detail }
        var errorDescription: String? { "Failed editor selection check: \(detail)." }
    }
}
