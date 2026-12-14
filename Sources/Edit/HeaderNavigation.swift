import AppKit

// Ranges use the same visible UTF-16 coordinates as the source caret.
struct HeaderNavigationPosition: Equatable {
    let count: Int
    let current: Int?
    let previous: Int?
    let next: Int?

    init(count: Int, current: Int) {
        self.count = count
        self.current = current
        previous = current > 0 ? current - 1 : nil
        next = current + 1 < count ? current + 1 : nil
    }

    init<T>(_ items: [T], range: KeyPath<T, NSRange>, caret: Int) {
        count = items.count
        var low = 0
        var high = count
        while low < high {
            let mid = low + (high - low) / 2
            if items[mid][keyPath: range].location <= caret { low = mid + 1 }
            else { high = mid }
        }
        let preceding = low - 1
        if preceding >= 0 {
            let candidate = items[preceding][keyPath: range]
            current = caret == candidate.location || NSLocationInRange(caret, candidate) ? preceding : nil
        } else { current = nil }
        let before = current.map { $0 - 1 } ?? preceding
        previous = before >= 0 ? before : nil
        next = low < count ? low : nil
    }
}

@MainActor
class HeaderNavigation: NSBox {
    var onNavigate: ((Int) -> Void)?
    private let count = HeaderNavigation.counter("")
    let previous = NSButton()
    let next = NSButton()
    let contents = NSView()
    private var countWidth: CGFloat = 0
    static let iconWidth: CGFloat = 14
    static let leadingInset: CGFloat = 6
    private static let labelGap: CGFloat = 3
    private static let countGap: CGFloat = 2
    private static let arrowWidth: CGFloat = 22
    var labelWidth = HeaderNavigation.iconWidth
    let icon = NSImageView()

    init() {
        super.init(frame: .zero)
        boxType = .custom
        titlePosition = .noTitle
        borderWidth = 0
        contentViewMargins = .zero
        wantsLayer = true
        cornerRadius = ModeSelector.cornerRadius
        contentView = contents
        count.alignment = .center
        count.textColor = .secondaryLabelColor
        previous.tag = -1
        next.tag = 1
        for button in [previous, next] {
            let symbol = button.tag < 0 ? "chevron.up" : "chevron.down"
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
            button.isBordered = false
            button.imagePosition = .imageOnly
            button.target = self
            button.action = #selector(navigate(_:))
        }
        icon.contentTintColor = .labelColor
        for view in [icon, count, previous, next] { contents.addSubview(view) }
    }

    required init?(coder: NSCoder) { nil }

    func setHeaderEmphasis(_ active: Bool) {
        icon.contentTintColor = active ? .labelColor : NSColor.white.withAlphaComponent(0.65)
        count.textColor = active ? .secondaryLabelColor : DocumentHeaderRow.inactiveMetadata
    }

    func nameControls(prefix: String, noun: String) {
        count.identifier = .init(prefix + noun + "Count")
        for button in [previous, next] {
            let direction = button.tag < 0 ? "Previous" : "Next"
            let name = direction + " " + noun
            button.identifier = .init(prefix + direction + noun)
            button.toolTip = name
            button.setAccessibilityLabel(name)
        }
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: Self.width(label: labelWidth, counter: countWidth), height: ModeSelector.height)
    }

    static func width(label: CGFloat, counter: CGFloat) -> CGFloat {
        leadingInset + label + labelGap + counter + countGap + 2 * arrowWidth + 3
    }

    static func counter(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = MonospaceFont.semibold.at(11)
        return field
    }

    override func layout() {
        super.layout()
        let height = contents.bounds.height
        let countHeight = count.intrinsicContentSize.height
        icon.frame = NSRect(x: Self.leadingInset, y: 0, width: Self.iconWidth, height: height)
        count.frame = NSRect(x: Self.leadingInset + labelWidth + Self.labelGap, y: (height - countHeight) / 2,
                             width: countWidth, height: countHeight)
        previous.frame = NSRect(x: count.frame.maxX + Self.countGap, y: 0, width: Self.arrowWidth, height: height)
        next.frame = previous.frame.offsetBy(dx: Self.arrowWidth, dy: 0)
    }

    func update(position: HeaderNavigationPosition, available: Bool) {
        let total = String(position.count)
        // The trailing edge anchors both arrows. Grow only toward the title.
        count.stringValue = position.current.map { "\($0 + 1)/\(total)" } ?? total
        let newWidth = ceil(count.intrinsicContentSize.width)
        if countWidth != newWidth {
            countWidth = newWidth
            invalidateIntrinsicContentSize()
        }
        previous.isEnabled = available && position.previous != nil
        next.isEnabled = available && position.next != nil
        needsLayout = true
    }

    @objc private func navigate(_ sender: NSButton) { onNavigate?(sender.tag) }
}
