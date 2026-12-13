import AppKit

@MainActor
final class FileSettingsPopover: NSObject {
    private unowned let document: DocumentWindow
    private let popover = NSPopover()
    private static let styles: [Indentation.Style?] = [nil, .tabs, .spaces]
    private static let widths: [Int?] = [nil, 2, 4]
    private let style = ModeSelector(styles.map { $0?.rawValue.capitalized ?? "Auto" }, equalWidths: true)
    private let width = ModeSelector(widths.map { $0.map(String.init) ?? "Auto" }, equalWidths: true)
    private let widthLabel = NSTextField(labelWithString: "Tab width")
    private let language = NSButton(title: "", target: nil, action: nil)
    private let wrap = NSSwitch()
    private let unicodeInput = NSSwitch()
    private let saveCleanup = NSSwitch()

    init(document: DocumentWindow) {
        self.document = document
        super.init()
        style.setAccessibilityLabel("Indent Using")
        style.identifier = .init("Edit.FileSettings.IndentStyle")
        style.onSelect = { [weak document] index in
            guard let document else { return }
            var settings = document.indentationOverride
            settings.style = Self.styles[index]
            document.chooseIndentation(settings, resample: settings.style == nil)
        }
        width.setAccessibilityLabel("Tab Width")
        width.identifier = .init("Edit.FileSettings.TabWidth")
        width.onSelect = { [weak document] index in
            guard let document else { return }
            var settings = document.indentationOverride
            settings.width = Self.widths[index]
            document.chooseIndentation(settings, resample: settings.width == nil)
        }

        language.setAccessibilityHelp("Search language modes")
        language.toolTip = "Change Language Mode…"
        language.identifier = .init("Edit.FileSettings.LanguageMode")
        language.target = document.titleBar
        language.action = #selector(DocumentTitleBar.showLanguagePicker)
        wrap.identifier = .init("Edit.FileSettings.WordWrap")
        wrap.setAccessibilityLabel("Word wrap")
        wrap.target = self
        wrap.action = #selector(toggleWordWrap(_:))
        unicodeInput.identifier = .init("Edit.FileSettings.UnicodeInput")
        unicodeInput.setAccessibilityLabel("Unicode input")
        unicodeInput.toolTip = #"Type a backslash abbreviation such as \alpha to insert α"#
        unicodeInput.target = self
        unicodeInput.action = #selector(toggleUnicodeInput(_:))
        saveCleanup.identifier = .init("Edit.FileSettings.CleanUpOnSave")
        saveCleanup.setAccessibilityLabel("Clean up on save")
        saveCleanup.toolTip = "Remove trailing whitespace and extra line endings at the end of the file"
        saveCleanup.target = self
        saveCleanup.action = #selector(toggleSaveCleanup(_:))

        let fields = NSGridView(views: [
            [NSTextField(labelWithString: "Indent using"), style],
            [widthLabel, width],
            [NSTextField(labelWithString: "Language mode"), language],
            [NSTextField(labelWithString: "Word wrap"), wrap],
            [NSTextField(labelWithString: "Unicode input"), unicodeInput],
            [NSTextField(labelWithString: "Clean up on save"), saveCleanup],
        ])
        fields.columnSpacing = 14
        fields.rowSpacing = 8
        fields.yPlacement = .center
        fields.column(at: 0).xPlacement = .leading
        fields.column(at: 1).xPlacement = .fill
        fields.cell(for: wrap)?.xPlacement = .trailing
        fields.cell(for: unicodeInput)?.xPlacement = .trailing
        fields.cell(for: saveCleanup)?.xPlacement = .trailing
        let content = NSStackView(views: [fields])
        content.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        let controller = NSViewController()
        controller.view = content
        popover.contentViewController = controller
        popover.behavior = .transient
    }

    func update() {
        let settings = document.indentationOverride
        let effective = document.editor.indentationSettings
        style.setSelection(Self.styles.firstIndex(of: settings.style) ?? -1)
        width.setSelection(Self.widths.firstIndex(of: settings.width) ?? -1)
        style.setAccessibilityValueDescription(effective.style.rawValue.capitalized)
        width.setAccessibilityValueDescription("\(effective.width) columns")
        widthLabel.stringValue = Self.widths.contains(effective.width) ? "Tab width" : "Tab width (\(effective.width))"
        language.title = document.resolvedSyntaxLanguage.displayName
        language.setAccessibilityLabel("Language mode, \(language.title)")
        wrap.state = document.editor.wrapsWords ? .on : .off
        unicodeInput.state = document.editor.isUnicodeInputEnabled ? .on : .off
        saveCleanup.state = document.isSaveCleanupEnabled ? .on : .off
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

    @objc private func toggleWordWrap(_ sender: NSSwitch) {
        document.toggleWordWrap()
    }

    @objc private func toggleUnicodeInput(_ sender: NSSwitch) {
        document.setUnicodeInputEnabled(sender.state == .on)
    }

    @objc private func toggleSaveCleanup(_ sender: NSSwitch) {
        document.setSaveCleanupEnabled(sender.state == .on)
    }

#if EDIT_AGENT_CHECKS
    var contentForCheck: NSView? { popover.contentViewController?.view }
#endif
}
