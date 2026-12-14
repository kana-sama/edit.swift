import AppKit

enum JJNavigationMode: String, CaseIterable {
    case conflicts = "Conflicts"
    case changes = "Changes"

    var singular: String { self == .conflicts ? "Conflict" : "Change" }
}

@MainActor
final class JJChangeNavigation: HeaderNavigation {
    var onSelectMode: ((JJNavigationMode) -> Void)?
    private struct State: Equatable {
        let mode: JJNavigationMode
        let canSwitch: Bool
        let position: HeaderNavigationPosition
        let available: Bool
    }
    private var state: State?
    private(set) var mode: JJNavigationMode = .changes
    private let label = NSTextField(labelWithString: "")
    private let picker = NSPopUpButton(frame: .zero, pullsDown: false)

    override init() {
        super.init()
        identifier = .init("JujutsuConflictNavigation")
        icon.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "Conflicts")?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
        icon.toolTip = "Conflicts"
        label.font = .systemFont(ofSize: 11, weight: .medium)
        picker.font = label.font
        picker.isBordered = false
        picker.controlSize = .small
        picker.identifier = .init("JujutsuNavigationMode")
        picker.setAccessibilityLabel("Navigation mode")
        picker.addItems(withTitles: JJNavigationMode.allCases.map(\.rawValue))
        picker.item(withTitle: JJNavigationMode.conflicts.rawValue)?.image = icon.image
        picker.target = self
        picker.action = #selector(selectMode)
        for view in [label, picker] { contents.addSubview(view) }
    }

    required init?(coder: NSCoder) { fatalError("Navigation is created in code.") }

    override func layout() {
        super.layout()
        let height = contents.bounds.height
        let labelHeight = label.intrinsicContentSize.height
        label.frame = NSRect(x: Self.leadingInset, y: (height - labelHeight) / 2, width: labelWidth, height: labelHeight)
        picker.frame = NSRect(x: Self.leadingInset - 3, y: (height - picker.intrinsicContentSize.height) / 2,
                              width: labelWidth + 3, height: picker.intrinsicContentSize.height)
    }

    func update(mode: JJNavigationMode, canSwitch: Bool, position: HeaderNavigationPosition, available: Bool) {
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
            picker.imagePosition = conflict ? .imageOnly : .noImage
            label.stringValue = mode.rawValue
            picker.selectItem(withTitle: mode.rawValue)
            setAccessibilityLabel("Navigate " + mode.rawValue.lowercased())
            nameControls(prefix: "Jujutsu", noun: mode.singular)
        }
        icon.isHidden = canSwitch || mode != .conflicts
        label.isHidden = canSwitch || mode == .conflicts
        picker.isHidden = !canSwitch
        picker.isEnabled = canSwitch
        if mode == .conflicts {
            labelWidth = Self.iconWidth + (canSwitch ? 14 : 0)
        } else {
            labelWidth = ceil(canSwitch ? picker.intrinsicContentSize.width : label.intrinsicContentSize.width)
        }
        update(position: position, available: available)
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
}
