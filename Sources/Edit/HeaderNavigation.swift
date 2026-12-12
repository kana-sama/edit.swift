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
    private let count = NSTextField(labelWithString: "")
    let previous = NSButton()
    let next = NSButton()
    let contents = NSView()
    private var countWidth: CGFloat = 0
    var labelWidth: CGFloat = 0
    static let defaultArrowWidth: CGFloat = 22
    var arrowWidth = HeaderNavigation.defaultArrowWidth

    init() {
        super.init(frame: .zero)
        boxType = .custom
        titlePosition = .noTitle
        borderWidth = 0
        contentViewMargins = .zero
        wantsLayer = true
        cornerRadius = ModeSelector.cornerRadius
        contentView = contents
        count.font = MonospaceFont.semibold.at(11)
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
        for view in [count, previous, next] { contents.addSubview(view) }
    }

    required init?(coder: NSCoder) { nil }

    func setHeaderEmphasis(_ active: Bool) {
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

    override var intrinsicContentSize: NSSize { NSSize(width: width(arrow: arrowWidth), height: ModeSelector.height) }

    func width(arrow: CGFloat) -> CGFloat {
        Self.width(label: labelWidth, counter: countWidth, arrow: arrow)
    }

    static func width(label: CGFloat, counter: CGFloat, arrow: CGFloat = defaultArrowWidth) -> CGFloat {
        7 + label + 5 + counter + 4 + 2 * arrow + 3
    }

    static func counterWidth(_ total: String) -> CGFloat {
        ceil(((total + "/" + total) as NSString).size(withAttributes: [.font: MonospaceFont.semibold.at(11)]).width) + 2
    }

    override func layout() {
        super.layout()
        let height = contents.bounds.height
        let countHeight = count.intrinsicContentSize.height
        count.frame = NSRect(x: 7 + labelWidth + 5, y: (height - countHeight) / 2, width: countWidth, height: countHeight)
        previous.frame = NSRect(x: count.frame.maxX + 4, y: 0, width: arrowWidth, height: height)
        next.frame = previous.frame.offsetBy(dx: arrowWidth, dy: 0)
    }

    func update(position: HeaderNavigationPosition, available: Bool) {
        let total = String(position.count)
        // Reserve both halves so the arrows stay in place as the caret leaves a change.
        let newWidth = Self.counterWidth(total)
        if countWidth != newWidth {
            countWidth = newWidth
            invalidateIntrinsicContentSize()
        }
        count.stringValue = position.current.map { "\($0 + 1)/\(total)" } ?? total
        previous.isEnabled = available && position.previous != nil
        next.isEnabled = available && position.next != nil
        needsLayout = true
    }

    @objc private func navigate(_ sender: NSButton) { onNavigate?(sender.tag) }
}
