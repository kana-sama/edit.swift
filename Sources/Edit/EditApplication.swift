import AppKit
import EditHost

/// A custom click target whose hit test already limits it to its actionable area.
@MainActor
protocol ClickTarget: AnyObject {}

typealias EditApplication = EditHost.EditApplication

@MainActor
extension EditApplication {
    static func pointerMoved(in window: NSWindow, at location: NSPoint) -> NSCursor? {
        // Hover and cursor must use the same window when the system frame detaches.
        if let row = (window as? EditorDocumentWindow)?.headerView as? DocumentHeaderRow {
            row.updateHover(at: location)
        }
        return clickCursor(in: window, at: location)
    }

    static func clickCursor(in window: NSWindow, at location: NSPoint) -> NSCursor? {
        clickCursor(in: window, at: location, modifiers: NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags)
    }

    static func clickCursor(in window: NSWindow, at location: NSPoint, modifiers: NSEvent.ModifierFlags) -> NSCursor? {
        let titlebar = window.styleMask.contains(.titled) && location.y >= window.contentLayoutRect.maxY
        let background: NSCursor? = titlebar ? .arrow : nil
        let foregroundHit: NSView?
        // Resolve the visible row in its own coordinate system before consulting
        // the native frame, whose bounds can exclude part of the full-screen row.
        if let row = (window as? EditorDocumentWindow)?.headerView as? DocumentHeaderRow,
           row.bounds.contains(row.convert(location, from: nil)), let container = row.superview {
            if location.x < row.controlsWidth { return .arrow }
            foregroundHit = row.hitTest(container.convert(location, from: nil))
        } else {
            guard let content = window.contentView, let root = content.superview,
                  root.bounds.contains(root.convert(location, from: nil)) else { return nil }
            let frameHit = root.hitTest(root.superview?.convert(location, from: nil) ?? location)
            foregroundHit = frameHit === root && !titlebar ? content.hitTest(root.convert(location, from: nil)) : frameHit
        }
        var view = foregroundHit
        while let hit = view {
            switch hit {
            case let button as NSButton:
                return button.isEnabled ? .pointingHand : .arrow
            // Returning nil here can restore the editor's I-beam after leaving a control.
            case is DocumentHeaderRow, is DocumentSidebar.ContentView, is ServerCardStack:
                return .arrow
            case let frame as PanelFrameView where frame.kind == .empty:
                return .arrow
            case is PanelFrameHeader:
                return .openHand
            case let selector as ModeSelector:
                return selector.isEnabled ? .pointingHand : .arrow
            case let icon as TitleBarIcon where icon.press != nil:
                return .pointingHand
            case let label as TitleBarLabel where label.press != nil:
                return .pointingHand
            case let split as NSSplitView where hit === foregroundHit:
                return split.dividerResizeCursor ?? background
            case let divider as SidebarDivider:
                return divider.isMovable ? .rowResize : .arrow
            case is ClickTarget:
                return .pointingHand
            case is JJEditorActionBar:
                // Disabled buttons can yield hit testing to the panel's background.
                return .arrow
            case let field as NSTextField where field.isEditable || field.isSelectable:
                return background
            case let text as SourceControlRevisionCardText:
                if titlebar { return .arrow }
                return text.hasLink(at: text.convert(location, from: nil)) ? .pointingHand : .iBeam
            case let text as HoverTextView:
                return text.pointerCursor(atWindowPoint: location)
            case let editor as EditorTextView:
                if titlebar { return .arrow }
                if editor.isSelectable, modifiers.intersection([.command, .option, .shift, .control]) == .option { return .iBeam }
                return editor.hasLanguageDefinitionLink(at: editor.convert(location, from: nil)) ? .pointingHand : nil
            case is NSTextView:
                return background
            case let table as NSTableView:
                if titlebar { return .arrow }
                let point = table.convert(location, from: nil)
                let row = table.row(at: point)
                guard row >= 0, table.rect(ofRow: row).contains(point) else { return .arrow }
                // AppKit can report the row hit while its shared field editor is in front.
                if let editor = window.firstResponder as? NSTextView, editor.isFieldEditor,
                   editor.visibleRect.contains(editor.convert(location, from: nil)) { return nil }
                let selectable = table.delegate?.tableView?(table, shouldSelectRow: row) ?? true
                return table.isEnabled && selectable ? .pointingHand : .arrow
            default:
                view = hit.superview
            }
        }
        return background
    }
}
