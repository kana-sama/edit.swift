import AppKit

@MainActor
final class FileSettingsPopover: NSObject {
    private unowned let document: DocumentWindow
    private let popover = NSPopover()
    private let style = NSPopUpButton(frame: .zero, pullsDown: false)
    private static let widths = [2, 4]
    private let width = ModeSelector(widths.map(String.init), equalWidths: true)
    private let widthLabel = NSTextField(labelWithString: "Tab width")
    private let language = NSPopUpButton(frame: .zero, pullsDown: false)
    private let wrap = NSButton(checkboxWithTitle: "Word wrap", target: nil, action: nil)

    init(document: DocumentWindow) {
        self.document = document
        super.init()
        style.addItems(withTitles: ["Automatic", "Spaces", "Tabs"])
        style.setAccessibilityLabel("Indent Using")
        style.identifier = .init("Edit.FileSettings.IndentStyle")
        style.target = self
        style.action = #selector(changeStyle(_:))
        width.setAccessibilityLabel("Tab Width")
        width.identifier = .init("Edit.FileSettings.TabWidth")
        width.onSelect = { [weak document] index in
            guard let document else { return }
            let style = document.editor.indentationSettings.style
            document.chooseIndentation(Indentation(style: style, width: Self.widths[index]))
        }

        language.addItem(withTitle: "Auto Detect")
        for mode in SyntaxLanguage.pickerLanguages {
            language.addItem(withTitle: mode.displayName)
            language.lastItem?.representedObject = mode.rawValue
        }
        language.setAccessibilityLabel("Language Mode")
        language.identifier = .init("Edit.FileSettings.LanguageMode")
        language.target = self
        language.action = #selector(changeLanguage(_:))
        wrap.identifier = .init("Edit.FileSettings.WordWrap")
        wrap.target = self
        wrap.action = #selector(toggleWordWrap(_:))

        let fields = NSGridView(views: [
            [NSTextField(labelWithString: "Indent using"), style],
            [widthLabel, width],
            [NSTextField(labelWithString: "Language mode"), language],
            [wrap, NSGridCell.emptyContentView],
        ])
        fields.row(at: 3).mergeCells(in: NSRange(location: 0, length: 2))
        fields.columnSpacing = 14
        fields.rowSpacing = 8
        fields.yPlacement = .center
        fields.column(at: 0).xPlacement = .leading
        fields.column(at: 1).xPlacement = .fill
        let content = NSStackView(views: [fields])
        content.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        let controller = NSViewController()
        controller.view = content
        popover.contentViewController = controller
        popover.behavior = .transient
    }

    func update() {
        let detected = document.detectedIndentation
        style.item(at: 0)?.title = detected.style == .tabs ? "Automatic (Tabs)" : "Automatic (Spaces)"
        style.selectItem(at: document.indentationOverride.map { $0.style == .tabs ? 2 : 1 } ?? 0)
        let columns = document.editor.indentationSettings.width
        let segment = Self.widths.firstIndex(of: columns)
        width.setSelection(segment ?? -1)
        widthLabel.stringValue = segment == nil ? "Tab width (\(columns))" : "Tab width"
        width.setAccessibilityValueDescription("\(columns) columns")
        language.item(at: 0)?.title = "Auto Detect (\(document.detectedSyntaxLanguage.displayName))"
        if let mode = document.manualSyntaxLanguage {
            language.selectItem(at: language.indexOfItem(withRepresentedObject: mode.rawValue))
        } else {
            language.selectItem(at: 0)
        }
        wrap.state = document.editor.wrapsWords ? .on : .off
        if popover.isShown, let view = popover.contentViewController?.view { popover.contentSize = view.fittingSize }
    }

    func toggle(at anchor: NSView, testing: Bool) {
        if popover.isShown { close(); return }
        guard anchor.window != nil, let view = popover.contentViewController?.view else { return }
        // AppKit uses the content view's frame during the first presentation.
        let size = view.fittingSize
        view.setFrameSize(size)
        popover.contentSize = size
        guard !testing else { return }
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    }

    func close() {
        if popover.isShown { popover.close() }
    }

    @objc private func changeStyle(_ sender: NSPopUpButton) {
        let selected = sender.indexOfSelectedItem
        document.chooseIndentation(selected == 0 ? nil : Indentation(style: selected == 2 ? .tabs : .spaces,
                                                                     width: document.editor.indentationSettings.width))
    }

    @objc private func changeLanguage(_ sender: NSPopUpButton) {
        let raw = sender.selectedItem?.representedObject as? String
        document.setSyntaxLanguage(raw.flatMap(SyntaxLanguage.init(rawValue:)))
    }

    @objc private func toggleWordWrap(_ sender: NSButton) {
        document.toggleWordWrap()
    }

#if EDIT_AGENT_CHECKS
    var contentForCheck: NSView? { popover.contentViewController?.view }
#endif
}
