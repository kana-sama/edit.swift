import AppKit
import Carbon

@MainActor
final class ZigServerChooser: NSView {
    private let onBack: () -> Void
    private let onSelect: (LanguageServer) -> Void
    private let back = ChooserButton(frame: .zero)
    private let heading = NSTextField(labelWithString: "Zig language server")
    private let providers = LanguageServer.zigServers.map { ProviderButton(server: $0) }

    init(onBack: @escaping () -> Void, onSelect: @escaping (LanguageServer) -> Void) {
        self.onBack = onBack
        self.onSelect = onSelect
        super.init(frame: .zero)
        back.identifier = .init("Edit.LanguageServer.back")
        back.title = ""
        back.isBordered = false
        back.image = NSImage(systemSymbolName: "chevron.backward", accessibilityDescription: nil)
        back.symbolConfiguration = .init(pointSize: 12, weight: .semibold)
        back.imagePosition = .imageOnly
        back.setAccessibilityLabel("Back")
        back.toolTip = "Back"
        back.target = self
        back.action = #selector(goBack)
        back.keyEquivalent = "\u{1b}"
        back.keyEquivalentModifierMask = []
        addSubview(back)
        heading.font = .systemFont(ofSize: 12, weight: .semibold)
        addSubview(heading)
        for button in providers {
            button.target = self
            button.action = #selector(choose(_:))
            addSubview(button)
        }
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: 234, height: 80) }

    override func layout() {
        super.layout()
        let top = floor((bounds.height - intrinsicContentSize.height) / 2)
        back.frame = NSRect(x: 0, y: top, width: 23, height: 22)
        heading.sizeToFit()
        heading.setFrameOrigin(NSPoint(x: back.frame.maxX + 4, y: floor(back.frame.midY - heading.frame.height / 2)))
        for (index, button) in providers.enumerated() {
            button.frame = NSRect(x: 0, y: top + 24 + CGFloat(index) * 28, width: bounds.width, height: 27)
        }
    }

    func select(_ server: LanguageServer) {
        for button in providers {
            button.state = button.server == server ? .on : .off
        }
    }

    func focusSelection() {
        if let selected = providers.first(where: { $0.state == .on }) { window?.makeFirstResponder(selected) }
    }

    @objc private func choose(_ sender: ProviderButton) {
        select(sender.server)
        onSelect(sender.server)
    }

    @objc private func goBack() { onBack() }
    override func cancelOperation(_ sender: Any?) { onBack() }

    private func moveFocus(from button: ChooserButton, by offset: Int) {
        let buttons: [ChooserButton] = [back] + providers
        guard let index = buttons.firstIndex(of: button), buttons.indices.contains(index + offset) else { return }
        window?.makeFirstResponder(buttons[index + offset])
    }

    private class ChooserButton: NSButton {
        override var acceptsFirstResponder: Bool { isEnabled }

        override func keyDown(with event: NSEvent) {
            guard let chooser = superview as? ZigServerChooser,
                  event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else {
                super.keyDown(with: event)
                return
            }
            switch Int(event.keyCode) {
            case kVK_Escape: chooser.onBack()
            case kVK_Return, kVK_ANSI_KeypadEnter: performClick(nil)
            case kVK_UpArrow: chooser.moveFocus(from: self, by: -1)
            case kVK_DownArrow: chooser.moveFocus(from: self, by: 1)
            default: super.keyDown(with: event)
            }
        }
    }

    private final class ProviderButton: ChooserButton {
        let server: LanguageServer
        private let logo = NSImageView()
        private let label: NSTextField
        private let check = NSImageView()

        init(server: LanguageServer) {
            self.server = server
            label = NSTextField(labelWithString: server.name)
            super.init(frame: .zero)
            let suffix = server == .zls ? "zls" : "zigAnalyzer"
            identifier = .init("Edit.LanguageServer.provider.\(suffix)")
            setButtonType(.radio)
            title = server.name
            isBordered = false
            focusRingType = .exterior
            setAccessibilityLabel(server.name)
            logo.image = LanguageServerLogo.image(for: server)
            logo.imageScaling = .scaleProportionallyUpOrDown
            label.font = .systemFont(ofSize: 12)
            check.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)
            check.symbolConfiguration = .init(pointSize: 11, weight: .semibold)
            for view in [logo, label, check] {
                view.setAccessibilityElement(false)
                addSubview(view)
            }
            check.isHidden = true
        }

        required init?(coder: NSCoder) { nil }

        override var state: NSControl.StateValue {
            didSet {
                check.isHidden = state != .on
                needsDisplay = true
            }
        }

        override func layout() {
            super.layout()
            logo.frame = NSRect(x: 7, y: floor(bounds.midY - 8.5), width: 19, height: 17)
            label.sizeToFit()
            label.setFrameOrigin(NSPoint(x: logo.frame.maxX + 8, y: floor(bounds.midY - label.frame.height / 2)))
            check.frame = NSRect(x: bounds.maxX - 22, y: floor(bounds.midY - 7), width: 15, height: 14)
        }

        override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

        override func mouseDown(with event: NSEvent) {
            trackClickInBounds(with: event)
        }

        private var outline: NSBezierPath { NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6) }
        override var focusRingMaskBounds: NSRect { bounds }
        override func drawFocusRingMask() { outline.fill() }

        override func draw(_ dirtyRect: NSRect) {
            if isHighlighted || state == .on {
                NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.12 : 0.06).setFill()
                outline.fill()
            }
        }
    }
}
