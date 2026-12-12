import AppKit

@MainActor
final class SidebarPanes: NSView {
    enum Position { case top, bottom }

    private let topHeader: NSView
    private let top: NSView
    private let bottomHeader: NSView
    private let bottom: NSView
    private let divider = SidebarDivider()
    private let fixedPane: Position
    private(set) var preferredHeight: CGFloat
    var topExpanded = true { didSet { needsLayout = true } }
    var bottomExpanded = true { didSet { needsLayout = true } }
    var singlePane: Position? { didSet { needsLayout = true } }

    var showsTop: Bool { singlePane.map { $0 == .top } ?? topExpanded }
    var showsBottom: Bool { singlePane.map { $0 == .bottom } ?? bottomExpanded }

    override var isFlipped: Bool { true }

    init(topHeader: NSView, top: NSView, bottomHeader: NSView, bottom: NSView,
         fixedPane: Position = .top, preferredHeight: CGFloat = 200) {
        self.topHeader = topHeader
        self.top = top
        self.bottomHeader = bottomHeader
        self.bottom = bottom
        self.fixedPane = fixedPane
        self.preferredHeight = preferredHeight
        super.init(frame: .zero)
        clipsToBounds = true
        top.clipsToBounds = true
        bottom.clipsToBounds = true
        for child in [topHeader, top, divider, bottomHeader, bottom] { addSubview(child) }
        divider.onDrag = { [weak self] movement in
            guard let self else { return }
            let pane = fixedPane == .top ? self.top : self.bottom
            self.preferredHeight = pane.frame.height + (fixedPane == .top ? movement : -movement)
            needsLayout = true
            layoutSubtreeIfNeeded()
            self.preferredHeight = pane.frame.height
        }
    }

    required init?(coder: NSCoder) { fatalError("Sidebar panes are created in code.") }

    override func layout() {
        super.layout()
        for view in [topHeader, divider, bottomHeader] { view.isHidden = singlePane != nil }
        top.isHidden = !showsTop
        bottom.isHidden = !showsBottom
        if let singlePane {
            (singlePane == .top ? top : bottom).frame = bounds
            divider.isMovable = false
            return
        }

        let topHeaderHeight: CGFloat = 34
        let bottomHeaderHeight: CGFloat = 32
        let dividerHeight: CGFloat = 7
        let available = max(0, bounds.height - topHeaderHeight - bottomHeaderHeight - dividerHeight)
        let topArea: CGFloat
        if !topExpanded { topArea = 0 }
        else if !bottomExpanded { topArea = available }
        else {
            let minimum = min(76, available * 0.4)
            let maximum = available - min(125, available * 0.45)
            let fixed = min(max(minimum, preferredHeight), maximum)
            topArea = fixedPane == .top ? fixed : available - fixed
        }
        let bottomArea = bottomExpanded ? available - topArea : 0
        var y: CGFloat = 0
        for (child, height) in [(topHeader, topHeaderHeight), (top, topArea), (divider, dividerHeight),
                                (bottomHeader, bottomHeaderHeight), (bottom, bottomArea)] {
            child.frame = NSRect(x: 0, y: y, width: bounds.width, height: height)
            y += height
        }
        divider.isMovable = topExpanded && bottomExpanded && available > 0
    }
}

@MainActor
final class SidebarDisclosure: NSButton {
    private static let collapsedChevron = disclosureImage("chevron.forward")
    private static let expandedChevron = disclosureImage("chevron.down")

    func configure(_ title: String, target: AnyObject, action: Selector) {
        self.title = title
        self.target = target
        self.action = action
        controlSize = .small
        bezelStyle = .rounded
        isBordered = false
        imagePosition = .imageTrailing
        imageHugsTitle = true
        alignment = .natural
        font = .systemFont(ofSize: 12, weight: .semibold)
        contentTintColor = .secondaryLabelColor
        heightAnchor.constraint(equalToConstant: 24).isActive = true
    }

    func setExpanded(_ expanded: Bool) {
        image = expanded ? Self.expandedChevron : Self.collapsedChevron
        setAccessibilityExpanded(expanded)
        setAccessibilityHelp("\(expanded ? "Collapse" : "Expand") \(title)")
    }

    private static func disclosureImage(_ name: String) -> NSImage? {
        guard let glyph = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold)) else { return nil }
        // Give both symbol shapes the same size and alignment for the button cell.
        let image = NSImage(size: NSSize(width: 14, height: 12), flipped: false) { bounds in
            glyph.draw(in: NSRect(x: bounds.midX - glyph.size.width / 2, y: bounds.midY - glyph.size.height / 2,
                                  width: glyph.size.width, height: glyph.size.height))
            return true
        }
        image.isTemplate = true
        return image
    }

    func header(identity: NSView? = nil, actions: [NSButton] = []) -> NSView {
        let title = self
        let header = NSView()
        let row = NSStackView(views: actions)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 2
        for child in [title, row] {
            header.addSubview(child)
            child.translatesAutoresizingMaskIntoConstraints = false
        }
        if let identity {
            header.addSubview(identity)
            identity.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                identity.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 8),
                identity.trailingAnchor.constraint(equalTo: row.leadingAnchor, constant: -6),
                identity.centerYAnchor.constraint(equalTo: title.centerYAnchor)
            ])
        }
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 11), title.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            row.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -9), row.centerYAnchor.constraint(equalTo: header.centerYAnchor)
        ])
        return header
    }
}

@MainActor
final class SidebarDivider: NSView {
    var onDrag: ((CGFloat) -> Void)?
    var isMovable = true {
        didSet {
            guard isMovable != oldValue else { return }
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        NSRect(x: bounds.minX, y: bounds.midY - 0.5, width: bounds.width, height: 1).fill()
        if isMovable {
            NSColor.tertiaryLabelColor.setFill()
            NSBezierPath(roundedRect: NSRect(x: bounds.midX - 10, y: bounds.midY - 1.5, width: 20, height: 3),
                         xRadius: 1.5, yRadius: 1.5).fill()
        }
    }

    override func resetCursorRects() {
        if isMovable { addCursorRect(bounds, cursor: .rowResize) }
    }

    override func mouseDragged(with event: NSEvent) {
        if isMovable { onDrag?(event.deltaY) }
    }
}
