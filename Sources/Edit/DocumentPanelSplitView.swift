import AppKit
import Carbon

enum TerminalShortcuts {
    static var toggleKeyCode: UInt16 {
        keyAboveTab(keyboardType: Int16(LMGetKbdType()))
    }

    static func isToggle(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown,
              event.modifierFlags.intersection([.control, .command, .option, .shift]) == .control else { return false }
        let keyboardType = event.cgEvent?.getIntegerValueField(.keyboardEventKeyboardType) ?? 0
        let keyCode = keyboardType == 0 ? toggleKeyCode : keyAboveTab(keyboardType: Int16(truncatingIfNeeded: keyboardType))
        return event.keyCode == keyCode
    }

    static func zoom(_ event: NSEvent) -> TerminalZoom? {
        let modifiers = event.modifierFlags.intersection([.control, .command, .option, .shift])
        switch (event.charactersIgnoringModifiers, modifiers) {
        case ("=", .command), ("+", .command), ("+", [.command, .shift]): return .increase
        case ("-", .command): return .decrease
        case ("0", .command): return .reset
        default: return nil
        }
    }

    static func isToggleContentWidth(_ event: NSEvent) -> Bool {
        event.modifierFlags.intersection([.control, .command, .option, .shift]) == .option &&
            (event.keyCode == UInt16(kVK_ANSI_Z) || event.charactersIgnoringModifiers?.lowercased() == "z")
    }

    static func isClear(_ event: NSEvent) -> Bool {
        event.modifierFlags.intersection([.control, .command, .option, .shift]) == .command &&
            (event.keyCode == UInt16(kVK_ANSI_K) || event.charactersIgnoringModifiers?.lowercased() == "k")
    }

    private static func keyAboveTab(keyboardType: Int16) -> UInt16 {
        // macOS swaps the grave and section key codes on ISO hardware.
        UInt16(KBGetLayoutType(keyboardType) == kKeyboardISO ? kVK_ISO_Section : kVK_ANSI_Grave)
    }
}

struct TerminalDockSizes: Codable, Sendable, Equatable {
    var rightWidth: CGFloat = 360
}

@MainActor
final class DocumentPanelSplitView: NSSplitView {
    var onDividerChange: (() -> Void)?

    override func setPosition(_ position: CGFloat, ofDividerAt index: Int) {
        // AppKit copies the outgoing tab's dividers to the incoming window before
        // selecting it. That can expand a pane without loading its content.
        if let window = window as? EditorDocumentWindow, let selected = window.tabGroup?.selectedWindow, selected !== window {
            // The tab bar has already moved. Align it without relying on a split resize.
            window.sizeTabAccessory()
            return
        }
        setPanelPosition(position, ofDividerAt: index)
    }

    // Edit can restore a document's own panel widths while its tab is in the background.
    func setPanelPosition(_ position: CGFloat, ofDividerAt index: Int) {
        super.setPosition(position, ofDividerAt: index)
    }

    override func mouseDown(with event: NSEvent) {
        let frames = arrangedSubviews.map(\.frame)
        super.mouseDown(with: event)
        if frames != arrangedSubviews.map(\.frame) { onDividerChange?() }
    }
}
