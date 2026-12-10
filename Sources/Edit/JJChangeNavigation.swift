import AppKit

enum JJNavigationMode: String, CaseIterable {
    case conflicts = "Conflicts"
    case changes = "Changes"

    var singular: String { self == .conflicts ? "Conflict" : "Change" }
}

// Ranges use the same visible UTF-16 coordinates as the source caret.
struct JJNavigationPosition: Equatable {
    let count: Int
    let current: Int?
    let previous: Int?
    let next: Int?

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
final class JJChangeNavigation: NSBox {
    var onNavigate: ((Int) -> Void)?
    var onSelectMode: ((JJNavigationMode) -> Void)?
    private struct State: Equatable {
        let mode: JJNavigationMode
        let canSwitch: Bool
        let position: JJNavigationPosition
        let available: Bool
    }
    private var state: State?
    private(set) var mode: JJNavigationMode = .changes
    private let label = NSTextField(labelWithString: "")
    private let picker = NSPopUpButton(frame: .zero, pullsDown: false)
    private let count = NSTextField(labelWithString: "")
    private let previous = NSButton()
    private let next = NSButton()
    private let contents = NSView()
    private var countWidth: CGFloat = 0
    private var labelWidth: CGFloat = 0
    var arrowWidth: CGFloat = 22

    init() {
        super.init(frame: .zero)
        identifier = .init("JujutsuConflictNavigation")
        boxType = .custom
        titlePosition = .noTitle
        borderWidth = 0
        contentViewMargins = .zero
        wantsLayer = true
        cornerRadius = ModeSelector.cornerRadius
        contentView = contents
        label.font = .systemFont(ofSize: 11, weight: .medium)
        picker.font = label.font
        picker.isBordered = false
        picker.controlSize = .small
        picker.identifier = .init("JujutsuNavigationMode")
        picker.setAccessibilityLabel("Navigation mode")
        picker.addItems(withTitles: JJNavigationMode.allCases.map(\.rawValue))
        picker.target = self
        picker.action = #selector(selectMode)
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
        for view in [label, picker, count, previous, next] { contents.addSubview(view) }
    }

    required init?(coder: NSCoder) { fatalError("Navigation is created in code.") }

    func width(arrow: CGFloat) -> CGFloat { 7 + labelWidth + 5 + countWidth + 4 + 2 * arrow + 3 }

    override func layout() {
        super.layout()
        let height = contents.bounds.height
        let labelHeight = label.intrinsicContentSize.height
        label.frame = NSRect(x: 7, y: (height - labelHeight) / 2, width: labelWidth, height: labelHeight)
        picker.frame = NSRect(x: 4, y: (height - picker.intrinsicContentSize.height) / 2,
                              width: labelWidth + 3, height: picker.intrinsicContentSize.height)
        let countHeight = count.intrinsicContentSize.height
        count.frame = NSRect(x: 7 + labelWidth + 5, y: (height - countHeight) / 2, width: countWidth, height: countHeight)
        previous.frame = NSRect(x: count.frame.maxX + 4, y: 0, width: arrowWidth, height: height)
        next.frame = previous.frame.offsetBy(dx: arrowWidth, dy: 0)
    }

    func update(mode: JJNavigationMode, canSwitch: Bool, position: JJNavigationPosition, available: Bool) {
        let nextState = State(mode: mode, canSwitch: canSwitch, position: position, available: available)
        guard state != nextState else { return }
        state = nextState
        if self.mode != mode || label.stringValue.isEmpty {
            self.mode = mode
            let conflict = mode == .conflicts
            appearance = conflict ? NSAppearance(named: .darkAqua) : nil
            if conflict {
                let purple = NSColor.systemPurple.blended(withFraction: 0.52, of: .black) ?? .systemPurple
                fillColor = purple.blended(withFraction: 0.54, of: NSColor(white: 0.14, alpha: 1)) ?? purple
            } else {
                fillColor = .labelColor.withAlphaComponent(0.10)
            }
            label.stringValue = mode.rawValue
            picker.selectItem(withTitle: mode.rawValue)
            setAccessibilityLabel("Navigate " + mode.rawValue.lowercased())
            count.identifier = .init("Jujutsu" + mode.singular + "Count")
            for button in [previous, next] {
                let direction = button.tag < 0 ? "Previous" : "Next"
                let name = direction + " " + mode.singular
                button.identifier = .init("Jujutsu" + direction + mode.singular)
                button.toolTip = name
                button.setAccessibilityLabel(name)
            }
        }
        label.isHidden = canSwitch
        picker.isHidden = !canSwitch
        picker.isEnabled = canSwitch
        labelWidth = ceil(canSwitch ? picker.intrinsicContentSize.width : label.intrinsicContentSize.width)
        let total = String(position.count)
        // Reserve both halves so the arrows stay in place as the caret leaves a change.
        countWidth = ceil(((total + "/" + total) as NSString).size(withAttributes: [.font: count.font!]).width) + 2
        count.stringValue = position.current.map { "\($0 + 1)/\(total)" } ?? total
        previous.isEnabled = available && position.previous != nil
        next.isEnabled = available && position.next != nil
        needsLayout = true
    }

    func suspend() {
        state = nil
        previous.isEnabled = false
        next.isEnabled = false
        picker.isEnabled = false
    }

    @objc private func selectMode() {
        guard let title = picker.titleOfSelectedItem, let selected = JJNavigationMode(rawValue: title) else { return }
        onSelectMode?(selected)
    }

    @objc private func navigate(_ sender: NSButton) { onNavigate?(sender.tag) }
}
