import AppKit

@MainActor
final class DocumentTitleBar: NSObject {
    private static let toolbarItemSpacing: CGFloat = 8
    static let panelButtonSlotWidth = HeaderIconButton.buttonSize.width + toolbarItemSpacing
    private static let leadingInset: CGFloat = 8
    private static let itemSpacing: CGFloat = 7
    private static let iconWidth: CGFloat = 17
    private static let iconSpacing: CGFloat = 2
    private static let titleFontSize = NSFont.titleBarFont(ofSize: 0).pointSize

    private unowned let document: DocumentWindow
    private unowned let app: Edit
    private weak var folderButton: NSButton?
    private weak var fileLabel: TitleBarLabel?
    private weak var pathLabel: TitleBarLabel?
    private weak var caretLabel: TitleBarLabel?
    private(set) weak var fileTitle: NSStackView?
    private weak var languageIcon: TitleBarIcon?
    private weak var titleWidthLimit: NSLayoutConstraint?
    private weak var folderWidth: NSLayoutConstraint?
    private weak var fileWidth: NSLayoutConstraint?
    private weak var pathWidth: NSLayoutConstraint?
    private weak var revisionStatus: SourceControlRevisionBanner?
    private(set) var errorNavigation: DiagnosticErrorNavigation?
    private var diagnosticNavigationHidden = false
    private weak var conflictControls: JJConflictPanel?
    private var sidebarHeaderVisible = false
    private var terminalDocked = false
    private(set) weak var leftHeader: PanelToolbarControls?
    private(set) weak var rightHeader: PanelToolbarControls?
    private var leftPanelButton: NSButton? { leftHeader?.toggle }
    private var rightPanelButton: NSButton? { rightHeader?.toggle }
    let row = DocumentHeaderRow()
    private(set) lazy var windowControls = FullScreenWindowControls(
        window: document.window, title: self, observeInput: !app.isAgentCheck)
    private var siblingRequest: Task<Void, Never>?
    private var fileSettingsPopover: FileSettingsPopover?
    private(set) var agentContextMenu: NSMenu?
    private(set) lazy var toolbar = makeToolbar()

    init(document: DocumentWindow, app: Edit) {
        self.document = document
        self.app = app
    }

    deinit { siblingRequest?.cancel() }

    private func makeToolbar() -> NSToolbar {
        // Reserve the compact frame for the standard window buttons only.
        let toolbar = NSToolbar(identifier: .init("Edit.Document.\(UUID().uuidString)"))
        toolbar.displayMode = .iconOnly
        toolbar.allowsDisplayModeCustomization = false
        toolbar.autosavesConfiguration = false
        return toolbar
    }

    func setSidebarHeaderVisible(_ visible: Bool) {
        updatePanelButtons()
        guard sidebarHeaderVisible != visible else { return }
        sidebarHeaderVisible = visible
        leftHeader?.setExpanded(visible)
        fitLabels()
        // Programmatic opens expose these actions immediately, including their hit regions.
        row.layoutSubtreeIfNeeded()
    }

    func setTerminalDocked(_ docked: Bool) {
        guard terminalDocked != docked else { return }
        terminalDocked = docked
        rightHeader?.setExpanded(docked)
        fitLabels()
        row.layoutSubtreeIfNeeded()
    }

    private(set) var sidebarMenu: SidebarMenuItem?

    func install(in split: NSSplitViewController) {
        let leftHeader = makePanelControls(left: true)
        let rightHeader = makePanelControls(left: false)
        self.leftHeader = leftHeader
        self.rightHeader = rightHeader
        updatePanelButtons()
        let fileTitle = makeFileTitle()
        row.install(in: split, left: leftHeader, right: rightHeader, file: fileTitle,
                    status: document.languageFeatures.statusButton)
        updateAccessories()
        resize()
    }

    func updateEmphasis() {
        // The native titlebar dims secondary metadata and the file icon in an inactive window.
        let active = document.window.isKeyWindow || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        languageIcon?.alphaValue = active ? 1 : 0.5
        errorNavigation?.setHeaderEmphasis(active)
        conflictControls?.navigation.setHeaderEmphasis(active)
        for label in [pathLabel, caretLabel] {
            label?.textColor = active ? .secondaryLabelColor : DocumentHeaderRow.inactiveMetadata
        }
    }

    private func updateAccessories() {
        let errors = diagnosticNavigationHidden ? nil : errorNavigation
        row.setAccessories([errors, conflictControls].compactMap { $0 })
        updateEmphasis()
    }

    private func makeFileTitle() -> NSStackView {
        let button = ProjectButton(title: "", target: self, action: #selector(showFolderMenu(_:)))
        button.isBordered = false
        button.controlSize = .small
        button.font = .systemFont(ofSize: Self.titleFontSize, weight: .light)
        button.contentTintColor = DocumentHeaderRow.secondaryTint
        button.cell?.lineBreakMode = .byTruncatingMiddle
        button.setAccessibilityHelp("Show recent worktrees")
        folderWidth = constrainWidth(of: button)
        folderButton = button

        let label = makeLabel("Filename", weight: .bold, color: .textColor)
        fileWidth = constrainWidth(of: label)
        let path = makeLabel("Path", weight: .light, color: .secondaryLabelColor)
        path.lineBreakMode = .byTruncatingHead
        pathWidth = limitWidth(of: path)
        pathLabel = path
        let caret = makeLabel("Caret", weight: .light, color: .secondaryLabelColor)
        caretLabel = caret
        let icon = TitleBarIcon()
        icon.imageScaling = .scaleProportionallyDown
        icon.widthAnchor.constraint(equalToConstant: Self.iconWidth).isActive = true
        icon.heightAnchor.constraint(equalTo: icon.widthAnchor).isActive = true
        fileLabel = label
        languageIcon = icon

        let title = NSStackView()
        title.addArrangedSubview(button)
        title.addArrangedSubview(path)
        title.addArrangedSubview(icon)
        title.addArrangedSubview(label)
        title.addArrangedSubview(caret)
        title.alignment = .centerY
        title.spacing = 0
        title.setCustomSpacing(Self.itemSpacing, after: button)
        title.setCustomSpacing(Self.iconSpacing, after: icon)
        title.setCustomSpacing(Self.itemSpacing, after: caret)
        // Let the stack yield space before truncating the project button.
        title.widthAnchor.constraint(greaterThanOrEqualToConstant: 1).isActive = true
        let widthLimit = title.widthAnchor.constraint(lessThanOrEqualToConstant: 1)
        widthLimit.isActive = true
        titleWidthLimit = widthLimit
        title.setClippingResistancePriority(.fittingSizeCompression, for: .horizontal)
        title.setVisibilityPriority(.detachOnlyIfNecessary, for: path)
        fileTitle = title
        installRevisionStatus(in: title)

        update()
        return title
    }

    private func makePanelControls(left: Bool) -> PanelToolbarControls {
        let name = left ? "Left Sidebar" : "Right Panel"
        let button = HeaderIconButton(symbol: left ? "sidebar.left" : "sidebar.right")
        button.target = self
        button.action = left ? #selector(toggleLeftSidebar) : #selector(toggleRightPanel)
        button.identifier = .init(left ? "Edit.Panel.ToggleLeft" : "Edit.Panel.ToggleRight")
        button.setButtonType(.pushOnPushOff)
        button.setAccessibilityLabel(name)
        let content: NSView
        if left {
            let menu = document.sidebar.makeSidebarHeader()
            guard let view = menu.view else { preconditionFailure("Missing sidebar controls") }
            sidebarMenu = menu
            content = view
        } else {
            let spaces = NSButton(title: "All spaces", target: document, action: #selector(DocumentWindow.toggleInspectorOverview(_:)))
            spaces.controlSize = .small
            spaces.isBordered = false
            spaces.toolTip = "Toggle Right Panel Space Overview"
            spaces.identifier = .init("Edit.Inspector.Spaces")
            content = spaces
        }
        let header = PanelToolbarControls(toggle: button, content: content, leading: left) { [weak document] in
            guard let split = document?.window.contentViewController as? NSSplitViewController else { return nil }
            return split.splitViewItems.first { $0.behavior == (left ? .sidebar : .inspector) }?.viewController.view
        }
        header.setExpanded(left ? sidebarHeaderVisible : terminalDocked)
        return header
    }

    @objc private func toggleLeftSidebar() { document.sidebar.toggleFromToolbar() }
    @objc private func toggleRightPanel() { document.togglePanel(.right, animated: true) }

    func updatePanelButtons() {
        for (visible, button, name) in [(document.isSidebarVisible, leftPanelButton, "Left Sidebar"),
                                        (document.isTerminalDockedRight, rightPanelButton, "Right Panel")] {
            button?.state = visible ? .on : .off
            button?.contentTintColor = visible ? .controlAccentColor : DocumentHeaderRow.secondaryTint
            button?.toolTip = (visible ? "Hide " : "Show ") + name
        }
    }

    private func makeLabel(_ name: String, weight: NSFont.Weight, color: NSColor) -> TitleBarLabel {
        let label = TitleBarLabel(labelWithString: "")
        label.identifier = .init("Edit.DocumentHeader.\(name)")
        label.font = .systemFont(ofSize: Self.titleFontSize, weight: weight)
        label.textColor = color
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    // The path can yield on the first toolbar layout, before fitLabels receives the new pane width.
    private func limitWidth(of view: NSView) -> NSLayoutConstraint {
        view.setContentCompressionResistancePriority(.fittingSizeCompression, for: .horizontal)
        let limit = view.widthAnchor.constraint(lessThanOrEqualToConstant: 0)
        limit.isActive = true
        return limit
    }

    private func constrainWidth(of view: NSView) -> NSLayoutConstraint {
        let width = view.widthAnchor.constraint(equalToConstant: 0)
        width.isActive = true
        return width
    }

    private var tabOverlay = false

    func updateTabLayout() {
        let window = document.window
        window.sizeTabAccessory()
        if tabOverlay != windowControls.tabsOverlayHeader { resize() }
    }

    func resize() {
        let window = document.window
        tabOverlay = windowControls.tabsOverlayHeader
        // The revealed system frame needs its own background above the still-live header.
        if window.titlebarAppearsTransparent == tabOverlay { window.titlebarAppearsTransparent = !tabOverlay }
        window.sizeTabAccessory()
        row.setTabs(window.tabAccessory != nil, overlay: tabOverlay)
        row.updateWindowGeometry()
        windowControls.measure()
        leftHeader?.needsLayout = true
        fitLabels()
    }

    func fullScreenTransitionDidFinish() {
        let window = document.window
        if !window.styleMask.contains(.fullScreen), window.styleMask.contains(.titled) {
            if window.toolbar !== toolbar { window.toolbar = toolbar }
            if !toolbar.isVisible { toolbar.isVisible = true }
            window.layoutIfNeeded()
        }
        resize()
        document.window.layoutIfNeeded()
    }

    func fitLabels() {
        let window = document.window
        let editor = document.editorContentView
        let exposed = editor.window === window ? editor.convert(editor.safeAreaRect, to: nil) : window.contentLayoutRect
        let controls = row.controlsWidth
        let button = document.languageFeatures.statusButton
        // Each accessory button reserves one native toolbar item gap.
        let buttonSpacing = Self.toolbarItemSpacing
        let serverWidth = ceil(button.intrinsicContentSize.width) + buttonSpacing
        let buttonSlot = Self.panelButtonSlotWidth
        let buttonsWidth = (sidebarHeaderVisible ? 0 : buttonSlot) + (terminalDocked ? 0 : buttonSlot)
        let showsFile = !document.showsEmptyFolder || document.symbolPreview != nil
        let iconSpacing = showsFile ? Self.iconSpacing : 0
        let width = max(0, floor(exposed.maxX - max(exposed.minX, controls) - 40 - iconSpacing - serverWidth - buttonsWidth))
        let fileIdeal = showsFile ? fileLabel?.intrinsicContentSize.width ?? 0 : 0
        let folderIdeal = document.folderURL == nil ? 0 : min(folderButton?.intrinsicContentSize.width ?? 0, 160)

        // Reserve the names before selecting a presentation for the actions.
        let file = min(fileIdeal, width)
        let folderRoom = min(folderIdeal, width - file)
        let folder = folderRoom >= min(32, folderIdeal) ? folderRoom : 0
        let remaining = max(0, width - fileIdeal - folderIdeal)
        var format = JJConflictPanel.Presentation.segments
        var revision = SourceControlRevisionBanner.Presentation.full
        var showRevision = revisionStatus != nil
        var showChanges = conflictControls != nil
        var showErrors = !diagnosticNavigationHidden && errorNavigation != nil
        func controlsWidth() -> CGFloat {
            // The compact menu only needs the gap to the file icon.
            let gap: CGFloat = format == .compactMenu ? 4 : 12
            let conflict = !showChanges ? 0 : conflictControls.map { $0.width(for: format) + gap } ?? 0
            let status = !showRevision ? 0 : revisionStatus.map { $0.width(for: revision) + Self.itemSpacing } ?? 0
            let errors = !showErrors ? 0 : errorNavigation.map {
                $0.intrinsicContentSize.width + buttonSpacing
            } ?? 0
            return ceil(conflict + errors + status)
        }
        // Pick a stable conflict format before the first diagnostic arrives.
        // The path may still use this space while the error count is absent.
        var formatRoom = remaining
        if let conflictControls, !showErrors, !diagnosticNavigationHidden, !showRevision {
            let reserve = DiagnosticErrorNavigation.minimumWidth + buttonSpacing
            if conflictControls.width(for: .compactMenu) + 4 + reserve <= remaining { formatRoom -= reserve }
        }
        if showChanges, controlsWidth() > formatRoom { format = .menu }
        if showRevision, controlsWidth() > formatRoom { revision = .label }
        if showRevision, controlsWidth() > formatRoom { revision = .icon }
        if showChanges, controlsWidth() > formatRoom { format = .compactMenu }
        if controlsWidth() > remaining { showErrors = false }
        if controlsWidth() > remaining { showChanges = false }
        if controlsWidth() > remaining { showRevision = false }
        if let revisionStatus, revisionStatus.isHidden == showRevision { revisionStatus.isHidden = !showRevision }
        if let errorNavigation, errorNavigation.isHidden == showErrors { errorNavigation.isHidden = !showErrors }
        if let conflictControls, conflictControls.isHidden == showChanges { conflictControls.isHidden = !showChanges }
        let missingAction = (!showChanges && conflictControls != nil) || (!showRevision && revisionStatus != nil)
            || (!showErrors && !diagnosticNavigationHidden && errorNavigation != nil)
        let metadataRoom = missingAction ? 0 : remaining - controlsWidth()
        let caretIdeal = caretLabel.flatMap { $0.stringValue.isEmpty ? nil : ceil($0.intrinsicContentSize.width) } ?? 0
        let showCaret = caretIdeal > 0 && caretIdeal <= metadataRoom
        let pathIdeal = pathLabel.flatMap { $0.stringValue.isEmpty ? nil : ceil($0.intrinsicContentSize.width) } ?? 0
        let pathRoom = metadataRoom - (showCaret ? caretIdeal : 0)
        let path = pathRoom >= min(28, pathIdeal) ? min(pathIdeal, pathRoom) : 0

        revisionStatus?.presentation = revision
        conflictControls?.presentation = format
        let hideFolder = folder == 0
        if let folderButton, folderButton.isHidden != hideFolder { folderButton.isHidden = hideFolder }
        // Align the project bezel with the sidebar title when the sidebar collapses.
        let inset: CGFloat = hideFolder ? Self.leadingInset : 6
        if let fileTitle, fileTitle.edgeInsets.left != inset { fileTitle.edgeInsets.left = inset }
        let iconWidth = showsFile ? Self.iconWidth + iconSpacing : 0
        let gap = hideFolder || !showsFile ? 0 : Self.itemSpacing
        let revisionWidth = !showRevision ? 0 : revisionStatus.map { $0.width(for: revision) + Self.itemSpacing } ?? 0
        // Match the whole-point slot of the compact toolbar.
        let titleWidth = ceil(inset + folder + gap + path + iconWidth + file + (showCaret ? caretIdeal : 0) + revisionWidth)
        if titleWidthLimit?.constant != titleWidth { titleWidthLimit?.constant = titleWidth }
        if folderWidth?.constant != folder { folderWidth?.constant = folder }
        if fileWidth?.constant != file { fileWidth?.constant = file }
        if pathWidth?.constant != path { pathWidth?.constant = path }
        if let pathLabel, pathLabel.isHidden != (path == 0) { pathLabel.isHidden = path == 0 }
        if let caretLabel, caretLabel.isHidden == showCaret {
            caretLabel.isHidden = !showCaret
            if let fileLabel { fileTitle?.setCustomSpacing(showCaret ? 0 : Self.itemSpacing, after: fileLabel) }
        }
    }

    func setDocumentStatus(revision: SourceControlRevisionBanner?, conflict: JJConflictPanel?) {
        let revisionChanged = revisionStatus !== revision
        let conflictChanged = conflictControls !== conflict
        guard revisionChanged || conflictChanged else { return }
        if revisionChanged {
            revisionStatus?.removeFromSuperview()
            revisionStatus = revision
            if let fileTitle { installRevisionStatus(in: fileTitle) }
        }
        if conflictChanged {
            conflictControls?.onPreferredSizeChange = nil
            conflictControls = conflict
            conflict?.isHidden = false
            conflict?.onPreferredSizeChange = { [weak self] in self?.fitLabels() }
        }
        updateAccessories()
        fitLabels()
    }

    func setDiagnostics(_ diagnostics: [LSPError]) {
        let errors = diagnostics.filter { $0.severity == .error }
        guard !errors.isEmpty || errorNavigation != nil else { return }
        let previousWidth = errorNavigation?.intrinsicContentSize.width
        if errors.isEmpty {
            errorNavigation = nil
        } else {
            if errorNavigation == nil { errorNavigation = DiagnosticErrorNavigation(document: document) }
            errorNavigation?.setErrors(errors)
        }
        if previousWidth != errorNavigation?.intrinsicContentSize.width { updateErrorItem() }
    }

    func setDiagnosticNavigationHidden(_ hidden: Bool) {
        guard diagnosticNavigationHidden != hidden else { return }
        diagnosticNavigationHidden = hidden
        if errorNavigation != nil { updateErrorItem() }
    }

    private func updateErrorItem() {
        updateAccessories()
        fitLabels()
    }

    private func installRevisionStatus(in title: NSStackView) {
        if let revisionStatus { title.addArrangedSubview(revisionStatus) }
    }

    func update() {
        if let folder = document.folderURL {
            let name = folder.lastPathComponent
            folderButton?.title = name.isEmpty ? folder.path : name
            folderButton?.toolTip = folder.path
        }
        let previewURL = document.symbolPreview?.url
        fileLabel?.isHidden = document.showsEmptyFolder && previewURL == nil
        languageIcon?.isHidden = document.showsEmptyFolder && previewURL == nil
        fileLabel?.stringValue = previewURL?.lastPathComponent ?? document.displayName
        let settingsAvailable = previewURL == nil && document.canChooseIndentation
        languageIcon?.press = settingsAvailable ? { [weak self] in self?.showFileSettingsPopover() ?? false } : nil
        languageIcon?.setAccessibilityRole(settingsAvailable ? .button : .image)
        languageIcon?.setAccessibilityLabel(settingsAvailable ? "File Settings" : "File icon")
        languageIcon?.toolTip = settingsAvailable ? "File Settings" : nil
        if !settingsAvailable { closeFileSettingsPopover() }
        let canShowSiblings = siblingFile != nil
        fileLabel?.press = canShowSiblings ? { [weak self] in self?.showSiblingMenu() ?? false } : nil
        fileLabel?.setAccessibilityRole(canShowSiblings ? .button : .staticText)
        fileLabel?.setAccessibilityHelp(canShowSiblings ? "Show files in this folder" : nil)
        let url = previewURL ?? (document.scratchFile == nil ? (document.worktreeFileURL ?? document.fileIconURL) : nil)
        fileLabel?.toolTip = url?.path ?? document.displayName
        pathLabel?.toolTip = url?.path
        pathLabel?.stringValue = url.map(directoryPrefix(for:)) ?? ""
        updateCaretLabel()
        fitLabels()
        if let previewURL {
            languageIcon?.image = FileIcons.image(for: previewURL, appearance: document.window.effectiveAppearance)
        } else if document.fileIconURL == nil && document.manualSyntaxLanguage == nil {
            languageIcon?.image = NSImage(systemSymbolName: "doc", accessibilityDescription: nil)
        } else {
            languageIcon?.image = FileIcons.image(for: document.fileIconURL, appearance: document.window.effectiveAppearance,
                                                  language: document.manualSyntaxLanguage?.iconIdentifier)
        }
    }

    private func directoryPrefix(for url: URL) -> String {
        if let folder = document.folderURL,
           let relative = FolderFileSearch.relativeDirectory(of: URL(filePath: WorktreeFileOperations.path(url)),
                                                            in: URL(filePath: WorktreeFileOperations.path(folder))) {
            return relative.isEmpty ? "" : relative + "/"
        }
        let directory = (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
        return directory.hasSuffix("/") ? directory : directory + "/"
    }

    func updateCaretPosition() {
        let width = caretLabel?.intrinsicContentSize.width
        updateCaretLabel()
        if caretLabel?.intrinsicContentSize.width != width { fitLabels() }
    }

    private func updateCaretLabel() {
        guard let caretLabel else { return }
        let editor = document.symbolPreview?.editor ?? document.editor
        guard document.symbolPreview != nil || (document.hasTextDocument && !document.isShowingMarkdownPreview),
              let text = editor.textStorage?.mutableString else {
            caretLabel.stringValue = ""
            caretLabel.toolTip = nil
            caretLabel.setAccessibilityLabel(nil)
            return
        }
        let offset = editor.activeEnd(of: editor.selectedRange())
        guard (0...text.length).contains(offset) else { return }
        let line = LineEditing.line(at: offset, in: text)
        let number = editor.lineIndex.number(at: line.start, in: text)
        let prefix = NSRange(location: line.start, length: min(offset, line.contentEnd) - line.start)
        let column = text.substring(with: prefix).count + 1
        let value = ":\(number + 1):\(column)"
        guard caretLabel.stringValue != value else { return }
        caretLabel.stringValue = value
        let description = "Line \(number + 1), Column \(column)"
        caretLabel.toolTip = description
        caretLabel.setAccessibilityLabel(description)
    }

    func recentWorktreesMenu() -> NSMenu {
        let menu = NSMenu(title: "Recent Worktrees")
        let current = document.folderURL?.path
        let icon = NSImage(named: NSImage.folderName)?.copy() as? NSImage
        icon?.size = NSSize(width: 16, height: 16)
        for folder in app.recentFiles.worktrees.prefix(10) {
            let item = openItem(folder.displayPath, at: folder.url, selected: folder.canonicalURL.path == current)
            item.action = #selector(openRecentWorktree(_:))
            item.image = icon
            menu.addItemWithNewWindowAlternate(item)
        }
        return menu
    }

    func siblingFilesMenu(_ files: [URL], current file: URL) -> NSMenu {
        let menu = NSMenu(title: "Files in This Folder")
        for url in files {
            let item = openItem(url.lastPathComponent, at: url, selected: url.path == file.path)
            let language = url.path == file.path ? document.manualSyntaxLanguage : app.syntaxOverrides.language(for: url)
            item.image = FileIcons.image(for: url, appearance: document.window.effectiveAppearance,
                                        language: language?.iconIdentifier)
            menu.addItem(item)
        }
        return menu
    }

    nonisolated static func loadSiblingFiles(of file: URL) async -> [URL] {
        let worker = Task.detached(priority: .userInitiated) { siblingFiles(of: file) }
        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    private nonisolated static func siblingFiles(of file: URL) -> [URL] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
        let directory = file.deletingLastPathComponent()
        guard let urls = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))
        else { return [] }
        var files: [URL] = []
        for url in urls {
            if Task.isCancelled { return [] }
            guard !FolderFileSearch.isExcludedFile(url), let info = try? url.resourceValues(forKeys: keys) else { continue }
            if info.isRegularFile == true || (info.isSymbolicLink == true && FileIdentity.at(url) != nil) {
                files.append(url)
            }
        }
        return files.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    private func openItem(_ title: String, at url: URL, selected: Bool) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(openItem(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = url
        item.state = selected ? .on : .off
        item.preferredImageVisibility = .visible
        return item
    }

    @objc private func openItem(_ sender: NSMenuItem) {
        app.openRecentItem(sender, isWorktree: false, in: document)
    }

    @objc private func openRecentWorktree(_ sender: NSMenuItem) {
        app.openRecentItem(sender, isWorktree: true, in: document, window: .reuse)
    }

    func handleSecondaryClick(at location: NSPoint, in window: NSWindow) -> Bool {
        guard document.window.attachedSheet == nil else { return false }
        if let folderButton, hits(folderButton, at: location, in: window) {
            showFolderMenu(folderButton)
            return true
        }
        guard document.symbolPreview == nil,
              let anchor = [fileLabel as NSView?, languageIcon].compactMap({ $0 }).first(where: { hits($0, at: location, in: window) })
        else { return false }
        let menu: NSMenu?
        if let scratch = document.scratchFile {
            menu = document.sidebar.contextMenu(for: scratch)
        } else if let file = document.worktreeFileURL {
            menu = document.sidebar.contextMenu(for: file)
        } else { return false }
        guard let menu else { return false }
        siblingRequest?.cancel()
        closeFileSettingsPopover()
        app.dismissControlForTitleClick()
        popUp(menu, from: anchor)
        return true
    }

    func handlePrimaryClick(at location: NSPoint, in window: NSWindow) -> Bool {
        if let folderButton, hits(folderButton, at: location, in: window) {
            showFolderMenu(folderButton)
            return true
        }
        if let languageIcon, hits(languageIcon, at: location, in: window) { return languageIcon.press?() == true }
        if let fileLabel, hits(fileLabel, at: location, in: window) { return fileLabel.press?() == true }
        return false
    }

    private func hits(_ view: NSView, at location: NSPoint, in window: NSWindow) -> Bool {
        guard view.window === window, !view.isHiddenOrHasHiddenAncestor else { return false }
        let point = view.convert(location, from: nil)
        return view.bounds.contains(point) && view.visibleRect.contains(point)
    }

    private func showFileSettingsPopover() -> Bool {
        guard document.symbolPreview == nil, document.canChooseIndentation, let languageIcon, languageIcon.window != nil,
              !languageIcon.isHiddenOrHasHiddenAncestor else { return false }
        siblingRequest?.cancel()
        app.dismissControlForTitleClick()
        if fileSettingsPopover == nil {
            fileSettingsPopover = FileSettingsPopover(document: document)
        }
        updateFileSettingsPopover()
        fileSettingsPopover?.toggle(at: languageIcon, testing: app.isAgentCheck)
        return true
    }

    func updateFileSettingsPopover() {
        fileSettingsPopover?.update()
    }

    func closeFileSettingsPopover() { fileSettingsPopover?.close() }

#if EDIT_AGENT_CHECKS
    var fileSettingsPopoverForCheck: NSView? { fileSettingsPopover?.contentForCheck }
#endif

    @objc private func showFolderMenu(_ button: NSButton) {
        guard document.folderURL != nil, document.canReplaceBuffer else { return }
        siblingRequest?.cancel()
        closeFileSettingsPopover()
        app.dismissControlForTitleClick()
        button.highlight(true)
        defer { button.highlight(false) }
        popUp(recentWorktreesMenu(), from: button)
    }

    private var siblingFile: URL? {
        document.symbolPreview == nil && document.scratchFile == nil ? document.worktreeFileURL : nil
    }

    private func showSiblingMenu() -> Bool {
        guard document.canReplaceBuffer, let file = siblingFile, let label = fileLabel else { return false }
        siblingRequest?.cancel()
        closeFileSettingsPopover()
        app.dismissControlForTitleClick()
        let wasKeyWindow = document.window.isKeyWindow
        siblingRequest = Task { [weak self, weak label] in
            let files = await Self.loadSiblingFiles(of: file)
            guard !Task.isCancelled, let self, let label, siblingFile == file,
                  document.canReplaceBuffer, !wasKeyWindow || document.window.isKeyWindow else { return }
            popUp(siblingFilesMenu(files, current: file), from: label)
        }
        return true
    }

    @objc func showLanguagePicker() {
        siblingRequest?.cancel()
        closeFileSettingsPopover()
        app.showLanguageModes(in: document)
    }

    private func popUp(_ menu: NSMenu, from anchor: NSView) {
        guard let first = menu.items.first, anchor.window != nil, !anchor.isHiddenOrHasHiddenAncestor else { return }
        if app.isAgentCheck {
            agentContextMenu = menu
            return
        }
        let top = anchor.isFlipped ? anchor.bounds.minY : anchor.bounds.maxY
        menu.popUp(positioning: first, at: NSPoint(x: anchor.bounds.minX, y: top), in: anchor)
    }
}

@MainActor
private final class ProjectButton: NSButton {
    override var allowsVibrancy: Bool { false }
    override var intrinsicContentSize: NSSize {
        NSSize(width: ceil(super.intrinsicContentSize.width) + 16, height: ModeSelector.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        let opacity = ModeSelector.trackOpacity + (isHighlighted ? 0.12 : 0)
        NSColor.labelColor.withAlphaComponent(opacity).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: ModeSelector.cornerRadius, yRadius: ModeSelector.cornerRadius).fill()
        super.draw(dirtyRect)
    }
}

@MainActor
final class PanelToolbarControls: NSView {
    let toggle: NSButton
    let content: NSView
    private let clip = NSView()
    private let leading: Bool
    // Native toolbar slots leave five points on either side of an icon button.
    private static let buttonInset: CGFloat = 5
    private let pane: () -> NSView?
    private lazy var collapsedWidth = widthAnchor.constraint(equalToConstant: HeaderIconButton.buttonSize.width + 2 * Self.buttonInset)

    init(toggle: NSButton, content: NSView, leading: Bool, pane: @escaping () -> NSView?) {
        self.toggle = toggle
        self.content = content
        self.leading = leading
        self.pane = pane
        super.init(frame: .zero)
        clip.clipsToBounds = true
        addSubview(clip)
        clip.addSubview(content)
        addSubview(toggle)
        let collapsedWidth = HeaderIconButton.buttonSize.width + 2 * Self.buttonInset
        NSLayoutConstraint.activate([widthAnchor.constraint(greaterThanOrEqualToConstant: collapsedWidth),
                                     heightAnchor.constraint(equalToConstant: 28)])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func setExpanded(_ expanded: Bool) {
        clip.isHidden = !expanded
        content.setAccessibilityHidden(!expanded)
        collapsedWidth.isActive = !expanded
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let size = HeaderIconButton.buttonSize
        let buttonX = leading ? bounds.minX + Self.buttonInset : bounds.maxX - size.width - Self.buttonInset
        toggle.frame = NSRect(origin: NSPoint(x: buttonX, y: bounds.midY - size.height / 2), size: size)
        let start = leading ? toggle.frame.maxX : bounds.minX
        let end = leading ? bounds.maxX : toggle.frame.minX - Self.buttonInset
        clip.frame = NSRect(x: start, y: 0, width: max(0, end - start), height: bounds.height)
        guard !clip.isHidden else { return }
        if leading, let pane = pane(), window != nil {
            // Use only the part actually sliding offscreen. During a divider
            // drag the old pane width can outlive a collapse and re-expansion.
            let offset = min(0, pane.convert(pane.bounds, to: nil).minX)
            let width = max(0, clip.bounds.width - Self.buttonInset - offset)
            content.frame = NSRect(x: clip.bounds.maxX - width, y: clip.bounds.midY - 13, width: width, height: 26)
        } else {
            let size = content.fittingSize
            content.frame = NSRect(x: 0, y: clip.bounds.midY - size.height / 2, width: size.width, height: size.height)
        }
    }
}

@MainActor
class HeaderIconButton: NSButton {
    override var allowsVibrancy: Bool { false }
    static let buttonSize = NSSize(width: 26, height: 24)

    init(symbol: String) {
        super.init(frame: .zero)
        title = ""
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        imagePosition = .imageOnly
        bezelStyle = .accessoryBarAction
        isBordered = false
        contentTintColor = DocumentHeaderRow.secondaryTint
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize { Self.buttonSize }
    // The borderless icons use their entire hit area as the toolbar alignment rect.
    override var alignmentRectInsets: NSEdgeInsets { .init(top: 0, left: 0, bottom: 0, right: 0) }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(visibleRect, cursor: .pointingHand)
    }
}

@MainActor
final class TitleBarLabel: NSTextField {
    override var allowsVibrancy: Bool { false }
    var press: (() -> Bool)?
    override var intrinsicContentSize: NSSize {
        let size = super.intrinsicContentSize
        return NSSize(width: ceil(size.width), height: size.height)
    }
    override var mouseDownCanMoveWindow: Bool { press == nil }

    override func accessibilityPerformPress() -> Bool { press?() ?? super.accessibilityPerformPress() }
}

@MainActor
final class TitleBarIcon: NSImageView {
    override var allowsVibrancy: Bool { false }
    var press: (() -> Bool)?
    override var mouseDownCanMoveWindow: Bool { press == nil }
    override func accessibilityPerformPress() -> Bool { press?() ?? super.accessibilityPerformPress() }
}
