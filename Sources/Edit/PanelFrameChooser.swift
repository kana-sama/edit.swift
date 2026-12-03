import AppKit

extension PanelFrameKind {
    var symbolName: String {
        switch self {
        case .empty: "rectangle.dashed"
        case .terminal: "terminal"
        case .preview: "gamecontroller"
        case .log: "list.bullet.rectangle"
        case .tests: "testtube.2"
        case .leanInfoview: "function"
        }
    }
}

@MainActor
final class PanelFrameChooser: NSView {
    private let buttons = PanelFrameKind.allCases.filter { $0 != .empty }.map { ContentButton($0) }
    private let compact = NSPopUpButton(frame: .zero, pullsDown: true)
    private let focusRing = CAShapeLayer()
    private var columns = 0
    var onChoose: ((PanelFrameKind) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = .init("Edit.Panel.ChooseContent")
        // Keep the ring in the chooser hierarchy so compositor transforms move
        // it with the control from the first frame of a gesture.
        wantsLayer = true
        clipsToBounds = false
        focusRing.fillColor = nil
        focusRing.lineWidth = 3
        focusRing.zPosition = 1
        focusRing.isHidden = true
        layer?.addSublayer(focusRing)
        compact.identifier = .init("Edit.Panel.ChooseMenu")
        compact.controlSize = .small
        compact.bezelStyle = .accessoryBarAction
        compact.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        compact.addItem(withTitle: "Choose Content")
        compact.item(at: 0)?.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
        compact.toolTip = "Choose Frame Content"
        compact.setAccessibilityLabel("Choose Frame Content")
        compact.focusRingType = .none
        addSubview(compact)
        for button in buttons {
            button.target = self
            button.action = #selector(chooseButton(_:))
            button.focusRingType = .none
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
        defer { refreshFocusRing() }
        let focused = window?.firstResponder as? NSView
        let hadFocus = focused?.isDescendant(of: self) == true
        let gap: CGFloat = 8
        let singleLineWidth = buttons.map(\.singleLineWidth).max() ?? 0
        let wrappedWidth = buttons.map(\.wrappedWidth).max() ?? 0
        // Prefer two rows, then one row in shallow panels. Narrow frames can fit more rows.
        let twoRowColumns = (buttons.count + 1) / 2
        let columnCounts = [twoRowColumns, buttons.count] + (1..<twoRowColumns).reversed()
        for count in columnCounts {
            let rows = (buttons.count + count - 1) / count
            let columnGap = CGFloat(count - 1) * gap
            let rowGap = CGFloat(rows - 1) * gap
            let buttonWidth = min(max(108, singleLineWidth), floor((area.width - 16 - columnGap) / CGFloat(count)))
            let buttonHeight = min(72, floor((area.height - 12 - rowGap) / CGFloat(rows)))
            guard buttonWidth >= wrappedWidth, buttonHeight >= (buttonWidth < singleLineWidth ? 68 : 56) else { continue }
            let width = CGFloat(count) * buttonWidth + columnGap
            let height = CGFloat(rows) * buttonHeight + rowGap
            columns = count
            compact.isHidden = true
            frame = NSRect(x: floor(area.midX - width / 2), y: floor(area.midY - height / 2), width: width, height: height)
            for (index, button) in buttons.enumerated() {
                button.fitTitle(to: buttonWidth)
                button.frame = NSRect(x: CGFloat(index % count) * (buttonWidth + gap),
                                      y: CGFloat(rows - index / count - 1) * (buttonHeight + gap),
                                      width: buttonWidth, height: buttonHeight)
                button.isHidden = false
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

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refreshFocusRing()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshFocusRing()
    }

    func refreshFocusRing() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let window = window as? EditorDocumentWindow, window.showsPanelControlFocus,
              let control = window.firstResponder as? NSControl, control.superview === self,
              !control.isHiddenOrHasHiddenAncestor, !control.bounds.isEmpty else {
            focusRing.isHidden = true
            return
        }
        let radius: CGFloat = control === compact ? 7 : 9
        let halfStroke = focusRing.lineWidth / 2
        focusRing.frame = control.frame.insetBy(dx: -2 - halfStroke, dy: -2 - halfStroke)
        let outline = focusRing.bounds.insetBy(dx: halfStroke, dy: halfStroke)
        focusRing.path = CGPath(roundedRect: outline, cornerWidth: radius, cornerHeight: radius, transform: nil)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            focusRing.strokeColor = NSColor.keyboardFocusIndicatorColor.cgColor
        }
        focusRing.contentsScale = window.backingScaleFactor
        focusRing.isHidden = false
    }

#if EDIT_AGENT_CHECKS
    var focusRingForCheck: CALayer? { focusRing.isHidden ? nil : focusRing }
#endif

    @objc private func chooseButton(_ button: ContentButton) { onChoose?(button.kind) }

    @objc private func chooseMenuItem(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String, let kind = PanelFrameKind(rawValue: raw) else { return }
        onChoose?(kind)
    }

    private func move(from button: ContentButton, by offset: Int) {
        guard let index = buttons.firstIndex(of: button), buttons.indices.contains(index + offset) else { return }
        window?.makeFirstResponder(buttons[index + offset])
    }

    private final class ContentButtonCell: NSButtonCell {
        // Keep the group centered while adding six points between symbol and caption.
        private let halfGap: CGFloat = 3

        override func drawImage(_ image: NSImage, withFrame frame: NSRect, in controlView: NSView) {
            let raised = frame.offsetBy(dx: 0, dy: controlView.isFlipped ? -halfGap : halfGap)
            super.drawImage(image, withFrame: raised, in: controlView)
        }

        override func drawTitle(_ title: NSAttributedString, withFrame frame: NSRect, in controlView: NSView) -> NSRect {
            let lowered = frame.offsetBy(dx: 0, dy: controlView.isFlipped ? halfGap : -halfGap)
            return super.drawTitle(title, withFrame: lowered, in: controlView)
        }
    }

    private final class ContentButton: NSButton {
        private struct MetricKey: Hashable {
            let kind: PanelFrameKind
            let appearance: NSAppearance.Name
            let font: NSFont?
        }

        // Native flexible-push sizing lays out the complete bezel and symbol.
        // Every chooser uses the same style and symbol configuration.
        private static var widths: [MetricKey: (single: CGFloat, wrapped: CGFloat)] = [:]
        let kind: PanelFrameKind
        private(set) var singleLineWidth: CGFloat = 0
        private(set) var wrappedWidth: CGFloat = 0

        init(_ kind: PanelFrameKind) {
            self.kind = kind
            super.init(frame: .zero)
            cell = ContentButtonCell(textCell: "")
            identifier = .init("Edit.Panel.Choose.\(kind.rawValue)")
            bezelStyle = .flexiblePush
            font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
            title = kind.title
            imagePosition = .imageAbove
            imageHugsTitle = true
            image = NSImage(systemSymbolName: kind.symbolName, accessibilityDescription: nil)
            symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 22, weight: .regular)
            cell?.usesSingleLineMode = false
            cell?.wraps = true
            let key = MetricKey(kind: kind, appearance: effectiveAppearance.name, font: font)
            if let cached = Self.widths[key] {
                singleLineWidth = cached.single
                wrappedWidth = cached.wrapped
            } else {
                singleLineWidth = ceil(intrinsicContentSize.width)
                let wrapped = kind.title.replacingOccurrences(of: " ", with: "\n")
                if wrapped == kind.title {
                    wrappedWidth = singleLineWidth
                } else {
                    title = wrapped
                    wrappedWidth = ceil(intrinsicContentSize.width)
                    title = kind.title
                }
                Self.widths[key] = (singleLineWidth, wrappedWidth)
            }
            toolTip = kind.title
            setAccessibilityLabel(kind.title)
        }

        required init?(coder: NSCoder) { nil }
        override var acceptsFirstResponder: Bool { true }

        func fitTitle(to width: CGFloat) {
            let text = width < singleLineWidth ? kind.title.replacingOccurrences(of: " ", with: "\n") : kind.title
            if title != text { title = text }
        }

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
