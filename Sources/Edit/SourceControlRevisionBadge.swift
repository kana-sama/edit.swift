import AppKit

@MainActor
struct SourceControlRevisionStatus {
    static let iconWidth: CGFloat = 12
    let symbol: String
    let name: String
    let color: NSColor

    static func statuses(for revision: JJSourceControlRevision) -> [Self] {
        guard !revision.isRoot else { return [] }
        var statuses: [Self] = []
        if revision.isWorkingCopy { statuses.append(.init(symbol: "at", name: "Working copy", color: .controlAccentColor)) }
        if revision.isImmutable { statuses.append(.init(symbol: "lock.fill", name: "Immutable", color: .systemTeal)) }
        if revision.isConflicted { statuses.append(.init(symbol: "xmark.circle.fill", name: "Conflict", color: .systemPurple)) }
        if revision.isDivergent { statuses.append(.init(symbol: "arrow.triangle.branch", name: "Divergent", color: .systemOrange)) }
        return statuses
    }

    func makeIcon() -> NSImageView {
        let isConflict = symbol == "xmark.circle.fill"
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: isConflict ? 13 : 10, weight: isConflict ? .bold : .semibold)) ?? NSImage()
        let icon = NSImageView(image: image)
        if isConflict { icon.identifier = .init("JujutsuConflictIcon") }
        if symbol == "lock.fill" { icon.identifier = .init("JujutsuImmutableIcon") }
        icon.imageScaling = .scaleProportionallyDown
        icon.widthAnchor.constraint(equalToConstant: Self.iconWidth).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 13).isActive = true
        return icon
    }
}

@MainActor
final class SourceControlRevisionBadge: SourceControlRevisionIndicator {
    private let horizontalInset: CGFloat = 6
    private let symbols = NSStackView()
    private let changeID = NSTextField(labelWithString: "")
    private var shownSymbols: [String] = []
    private var symbolWidth: NSLayoutConstraint!
    private var statusGap: NSLayoutConstraint!
    private var isWorkingCopy = false

    init(selectable: Bool = false) {
        super.init(frame: .zero)
        setAccessibilityElement(true)
        changeID.font = MonospaceFont.medium.at(11)
        changeID.isSelectable = selectable
        changeID.allowsExpansionToolTips = false
        changeID.maximumNumberOfLines = 1
        // Keep Monaspace's own baseline inside the badge.
        changeID.cell?.usesSingleLineMode = false
        changeID.lineBreakMode = .byTruncatingTail
        symbols.orientation = .horizontal
        symbols.spacing = 4
        symbols.alignment = .centerY
        for child in [symbols, changeID] {
            child.translatesAutoresizingMaskIntoConstraints = false
            addSubview(child)
        }
        statusGap = changeID.leadingAnchor.constraint(equalTo: symbols.trailingAnchor)
        symbolWidth = symbols.widthAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            symbols.leadingAnchor.constraint(equalTo: leadingAnchor, constant: horizontalInset),
            symbols.centerYAnchor.constraint(equalTo: centerYAnchor), symbolWidth,
            statusGap, changeID.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -1),
            changeID.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -horizontalInset),
        ])
    }

    required init?(coder: NSCoder) { fatalError("Change badges are created in code.") }

    override var intrinsicContentSize: NSSize {
        let width = symbolWidth.constant + statusGap.constant + changeID.intrinsicContentSize.width
        return NSSize(width: ceil(width) + 2 * horizontalInset, height: 21)
    }

    var badgeFillColor: NSColor {
        isWorkingCopy ? NSColor.systemBlue.withAlphaComponent(0.20) : NSColor.labelColor.withAlphaComponent(0.10)
    }

    override func draw(_ dirtyRect: NSRect) {
        badgeFillColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    func update(_ revision: JJSourceControlRevision) {
        let statuses = SourceControlRevisionStatus.statuses(for: revision)
        let visible = statuses.filter { $0.symbol != "at" }
        if isWorkingCopy != revision.isWorkingCopy {
            isWorkingCopy = revision.isWorkingCopy
            needsDisplay = true
        }
        if shownSymbols != visible.map(\.symbol) {
            for icon in symbols.arrangedSubviews {
                symbols.removeArrangedSubview(icon)
                icon.removeFromSuperview()
            }
            for status in visible {
                let icon = status.makeIcon()
                icon.contentTintColor = status.color
                symbols.addArrangedSubview(icon)
            }
            shownSymbols = visible.map(\.symbol)
            symbolWidth.constant = CGFloat(visible.count) * SourceControlRevisionStatus.iconWidth
                + CGFloat(max(0, visible.count - 1)) * symbols.spacing
            statusGap.constant = visible.isEmpty ? 0 : 4
        }
        changeID.stringValue = revision.shortID
        invalidateIntrinsicContentSize()
        setAccessibilityLabel(([revision.shortID] + statuses.map(\.name)).joined(separator: ", "))
    }
}
