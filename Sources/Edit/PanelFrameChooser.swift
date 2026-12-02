import AppKit

extension PanelFrameKind {
    var symbolName: String {
        switch self {
        case .empty: "rectangle.dashed"
        case .terminal: "terminal"
        case .preview: "gamecontroller"
        case .log: "list.bullet.rectangle"
        case .tests: "testtube.2"
        }
    }
}

@MainActor
final class PanelFrameChooser: NSView {
    private let buttons = PanelFrameKind.allCases.filter { $0 != .empty }.map { ContentButton($0) }
    private let compact = NSPopUpButton(frame: .zero, pullsDown: true)
    private var columns = 0
    var onChoose: ((PanelFrameKind) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = .init("Edit.Panel.ChooseContent")
        compact.identifier = .init("Edit.Panel.ChooseMenu")
        compact.controlSize = .small
        compact.bezelStyle = .accessoryBarAction
        compact.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        compact.addItem(withTitle: "Choose Content")
        compact.item(at: 0)?.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
        compact.toolTip = "Choose Frame Content"
        compact.setAccessibilityLabel("Choose Frame Content")
        addSubview(compact)
        for button in buttons {
            button.target = self
            button.action = #selector(chooseButton(_:))
            addSubview(button)
            let item = NSMenuItem(title: button.kind.title, action: #selector(chooseMenuItem(_:)), keyEquivalent: "")
            item.image = button.image
            item.target = self
            item.representedObject = button.kind.rawValue
            compact.menu?.addItem(item)
        }
    }

    required init?(coder: NSCoder) { nil }

    /// When the pane is shorter than a button, the header holds the pull-down.
    @discardableResult
    func arrange(in area: NSRect, headerArea: NSRect) -> Bool {
        let focused = window?.firstResponder as? NSView
        let hadFocus = focused?.isDescendant(of: self) == true
        let buttonHeight: CGFloat = 26, gap: CGFloat = 5
        let widths = buttons.map { ceil($0.intrinsicContentSize.width) + 4 }
        let usableWidth = area.width - 12
        for count in [4, 2, 1] {
            let rows = buttons.count / count
            let columnWidths = (0..<count).map { column in
                stride(from: column, to: buttons.count, by: count).map { widths[$0] }.max() ?? 0
            }
            let width = columnWidths.reduce(0, +) + CGFloat(count - 1) * gap
            let height = CGFloat(rows) * buttonHeight + CGFloat(rows - 1) * gap
            guard width <= usableWidth, height + 6 <= area.height else { continue }
            columns = count
            compact.isHidden = true
            frame = NSRect(x: floor(area.midX - width / 2), y: floor(area.midY - height / 2), width: width, height: height)
            var x: CGFloat = 0
            for (index, button) in buttons.enumerated() {
                let column = index % count
                if column == 0 { x = 0 }
                button.frame = NSRect(x: x, y: CGFloat(rows - index / count - 1) * (buttonHeight + gap),
                                      width: columnWidths[column], height: buttonHeight)
                button.isHidden = false
                x += columnWidths[column] + gap
            }
            if hadFocus, focused === compact { focus() }
            return false
        }

        columns = 0
        buttons.forEach { $0.isHidden = true }
        compact.isHidden = false
        let inHeader = area.height < 24
        let host = inHeader ? headerArea : area.insetBy(dx: min(5, area.width / 2), dy: 0)
        let title = host.width >= 125 ? "Choose Content" : host.width >= 75 ? "Choose" : ""
        if compact.item(at: 0)?.title != title { compact.item(at: 0)?.title = title }
        let size = NSSize(width: min(host.width, max(34, ceil(compact.intrinsicContentSize.width) + 4)),
                          height: min(host.height, 24))
        frame = NSRect(x: inHeader ? host.minX : floor(host.midX - size.width / 2),
                       y: floor(host.midY - size.height / 2), width: size.width, height: size.height)
        compact.frame = bounds
        if hadFocus, focused !== compact { focus() }
        return inHeader
    }

    func focus() { window?.makeFirstResponder(columns == 0 ? compact : buttons[0]) }

    @objc private func chooseButton(_ button: ContentButton) { onChoose?(button.kind) }

    @objc private func chooseMenuItem(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String, let kind = PanelFrameKind(rawValue: raw) else { return }
        onChoose?(kind)
    }

    private func move(from button: ContentButton, by offset: Int) {
        guard let index = buttons.firstIndex(of: button), buttons.indices.contains(index + offset) else { return }
        window?.makeFirstResponder(buttons[index + offset])
    }

    private final class ContentButton: NSButton {
        let kind: PanelFrameKind

        init(_ kind: PanelFrameKind) {
            self.kind = kind
            super.init(frame: .zero)
            identifier = .init("Edit.Panel.Choose.\(kind.rawValue)")
            controlSize = .small
            bezelStyle = .accessoryBarAction
            font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
            title = kind.title
            imagePosition = .imageLeading
            imageHugsTitle = true
            image = NSImage(systemSymbolName: kind.symbolName, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
            toolTip = kind.title
            setAccessibilityLabel(kind.title)
        }

        required init?(coder: NSCoder) { nil }
        override var acceptsFirstResponder: Bool { true }

        override func keyDown(with event: NSEvent) {
            guard let chooser = superview as? PanelFrameChooser,
                  event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else {
                super.keyDown(with: event)
                return
            }
            switch event.keyCode {
            case 123: chooser.move(from: self, by: -1)
            case 124: chooser.move(from: self, by: 1)
            case 125: chooser.move(from: self, by: chooser.columns)
            case 126: chooser.move(from: self, by: -chooser.columns)
            case 36, 76: _ = sendAction(action, to: target)
            default: super.keyDown(with: event)
            }
        }
    }
}
