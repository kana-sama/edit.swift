import AppKit

@MainActor
final class DiagnosticErrorNavigation: HeaderNavigation {
    private static let iconWidth: CGFloat = 14
    static let minimumWidth = width(label: iconWidth, counter: counterWidth("1"))

    private unowned let document: DocumentWindow
    private let icon = NSImageView()
    private var errors: [LSPError] = []
    private var visitedIndex: Int?
    private var position: HeaderNavigationPosition?

    init(document: DocumentWindow) {
        self.document = document
        super.init()
        identifier = .init("DiagnosticErrorNavigation")
        setAccessibilityLabel("Navigate errors")
        nameControls(prefix: "Diagnostic", noun: "Error")
        appearance = NSAppearance(named: .darkAqua)
        fillColor = NSColor.systemRed.blended(withFraction: 0.6, of: NSColor(white: 0.14, alpha: 1)) ?? .systemRed
        icon.image = NSImage(systemSymbolName: "xmark.octagon.fill", accessibilityDescription: "Errors")?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
        icon.contentTintColor = .labelColor
        labelWidth = Self.iconWidth
        contents.addSubview(icon)
        onNavigate = { [weak self] in self?.navigate(by: $0) }
    }

    required init?(coder: NSCoder) { nil }

    override func setHeaderEmphasis(_ active: Bool) {
        super.setHeaderEmphasis(active)
        icon.contentTintColor = active ? .labelColor : NSColor.white.withAlphaComponent(0.65)
    }

    override func layout() {
        super.layout()
        icon.frame = NSRect(x: 7, y: 0, width: labelWidth, height: contents.bounds.height)
    }

    func setErrors(_ errors: [LSPError]) {
        // A point diagnostic can expand backward to underline a whole word.
        let visited = visitedIndex.map { self.errors[$0] }
        self.errors = errors.sorted { $0.displayRange.location < $1.displayRange.location }
        visitedIndex = visited.flatMap { self.errors.firstIndex(of: $0) }
        position = nil
        selectionChanged()
    }

    func selectionChanged() {
        let selection = document.editor.caretSelections.last ?? document.editor.selectedRange()
        let updated: HeaderNavigationPosition
        if let visitedIndex, errors[visitedIndex].displayRange == selection {
            // Several distinct messages can have the same underline.
            updated = .init(count: errors.count, current: visitedIndex)
        } else {
            visitedIndex = nil
            updated = .init(errors, range: \.displayRange, caret: document.editor.activeEnd(of: selection))
        }
        guard updated != position else { return }
        position = updated
        update(position: updated, available: true)
        toolTip = updated.current.map { errors[$0].message } ?? "Errors in this document"
    }

    func canNavigate(by direction: Int) -> Bool {
        document.canReplaceBuffer && !document.editor.hasMarkedText() && !isHidden &&
            (direction < 0 ? position?.previous : position?.next) != nil
    }

    func navigate(by direction: Int) {
        guard canNavigate(by: direction),
              let index = direction < 0 ? position?.previous : position?.next else { return }
        let range = errors[index].displayRange
        if document.isShowingMarkdownPreview { document.setMarkdownPreview(false, focus: false) }
        visitedIndex = index
        document.navigate(to: range, from: document.navigationLocation)
        selectionChanged()
    }
}
