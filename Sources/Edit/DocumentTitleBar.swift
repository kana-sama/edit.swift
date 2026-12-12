import AppKit

@MainActor
final class DocumentTitleBar: NSObject, NSToolbarDelegate {
    static let fileItemIdentifier = NSToolbarItem.Identifier("Edit.FileTitle")
    static let languageServerItemIdentifier = NSToolbarItem.Identifier("Edit.LanguageServer")
    static let leftPanelItemIdentifier = NSToolbarItem.Identifier("Edit.Panel.Left")
    static let rightPanelItemIdentifier = NSToolbarItem.Identifier("Edit.Panel.Right")
    static let conflictsItemIdentifier = NSToolbarItem.Identifier("Edit.Conflicts")
    static let diagnosticErrorsItemIdentifier = NSToolbarItem.Identifier("Edit.DiagnosticErrors")
    private static let toolbarItemSpacing: CGFloat = 8
    private static let navigationSpacing: CGFloat = 6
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
    private weak var fileTitle: NSStackView?
    private weak var languageIcon: TitleBarIcon?
    private weak var titleWidthLimit: NSLayoutConstraint?
    private weak var folderWidth: NSLayoutConstraint?
    private weak var fileWidth: NSLayoutConstraint?
    private weak var pathWidth: NSLayoutConstraint?
    private weak var revisionStatus: SourceControlRevisionBanner?
    private(set) var errorNavigation: DiagnosticErrorNavigation?
    private var diagnosticNavigationHidden = false
    private weak var conflictControls: JJConflictPanel?
    private weak var sidebar: DocumentSidebar?
    private var sidebarHeaderVisible = false
    private var terminalDocked = false
    private weak var leftHeader: PanelToolbarControls?
    private weak var rightHeader: PanelToolbarControls?
    private var leftPanelButton: NSButton? { leftHeader?.toggle }
    private var rightPanelButton: NSButton? { rightHeader?.toggle }
    private let dividerContinuation = TitleBarDividers(frame: .zero)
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
        // A right-docked terminal changes this window's items independently of other windows.
        let toolbar = NSToolbar(identifier: .init("Edit.Document.\(UUID().uuidString)"))
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsDisplayModeCustomization = false
        toolbar.autosavesConfiguration = false
        return toolbar
    }

    func installSidebar(_ sidebar: DocumentSidebar) {
        self.sidebar = sidebar
        guard !toolbar.items.contains(where: { $0.itemIdentifier == .sidebarTrackingSeparator }) else { return }
        toolbar.insertItem(withItemIdentifier: .sidebarTrackingSeparator, at: 1)
    }

    func setSidebarHeaderVisible(_ visible: Bool) {
        updatePanelButtons()
        guard sidebarHeaderVisible != visible else { return }
        sidebarHeaderVisible = visible
        updateItems { leftHeader?.setExpanded(visible) }
        fitLabels()
    }

    func setTerminalDocked(_ docked: Bool) {
        guard terminalDocked != docked else { return }
        terminalDocked = docked
        updateItems {
            guard let right = toolbar.items.firstIndex(where: { $0.itemIdentifier == Self.rightPanelItemIdentifier }) else { return }
            if docked {
                toolbar.insertItem(withItemIdentifier: .inspectorTrackingSeparator, at: right)
            } else {
                toolbar.removeItem(identifier: .inspectorTrackingSeparator)
            }
            rightHeader?.setExpanded(docked)
            fitLabels()
        }
    }

    private func changeItem(_ identifier: NSToolbarItem.Identifier, visible: Bool) {
        let item = toolbar.items.first { $0.itemIdentifier == identifier }
        if visible, item == nil {
            let order = toolbarDefaultItemIdentifiers(toolbar)
            guard let position = order.firstIndex(of: identifier) else { return }
            let following = order.suffix(from: position + 1)
            let index = toolbar.items.firstIndex { following.contains($0.itemIdentifier) } ?? toolbar.items.count
            toolbar.insertItem(withItemIdentifier: identifier, at: index)
        } else if !visible, let item {
            item.view?.isHidden = true
            toolbar.removeItem(identifier: identifier)
        }
    }

    // The title row can live in an AppKit companion window in full screen.
    var toolbarWindow: NSWindow? { fileTitle?.window }

    private func updateItems(_ update: () -> Void) {
        PanelLayout.withoutAnimation {
            update()
            let window = document.window
            window.layoutIfNeeded()
            updateDividerContinuation()
            if let host = toolbarWindow, host !== window { host.layoutIfNeeded() }
        }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        let leading: [NSToolbarItem.Identifier] = sidebar == nil ? [] : [.sidebarTrackingSeparator]
        let trailing: [NSToolbarItem.Identifier] = terminalDocked ? [.inspectorTrackingSeparator] : []
        let conflicts = conflictControls == nil ? [] : [Self.conflictsItemIdentifier]
        let errors = errorNavigation == nil || diagnosticNavigationHidden ? [] : [Self.diagnosticErrorsItemIdentifier]
        return [Self.leftPanelItemIdentifier] + leading + [Self.fileItemIdentifier, .flexibleSpace] + errors + conflicts +
            [Self.languageServerItemIdentifier] + trailing + [Self.rightPanelItemIdentifier]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.sidebarTrackingSeparator, Self.fileItemIdentifier, .flexibleSpace, Self.diagnosticErrorsItemIdentifier, Self.conflictsItemIdentifier,
         Self.languageServerItemIdentifier, Self.leftPanelItemIdentifier, .inspectorTrackingSeparator, Self.rightPanelItemIdentifier]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if identifier == Self.leftPanelItemIdentifier || identifier == Self.rightPanelItemIdentifier {
            return makePanelButtonItem(identifier)
        }
        if identifier == Self.conflictsItemIdentifier || identifier == Self.diagnosticErrorsItemIdentifier {
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.label = identifier == Self.conflictsItemIdentifier ? "Change Navigation" : "Error Navigation"
            item.isBordered = false
            item.autovalidates = false
            item.visibilityPriority = .user
            if identifier == Self.conflictsItemIdentifier {
                item.view = conflictControls
            } else if let errorNavigation {
                let group = NSStackView(views: [errorNavigation])
                group.edgeInsets.right = Self.navigationSpacing
                item.view = group
            }
            return item
        }
        if identifier == Self.languageServerItemIdentifier {
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.label = "Language Servers"
            item.isBordered = false
            item.autovalidates = false
            item.visibilityPriority = .high
            item.view = document.languageFeatures.statusButton
            return item
        }
        guard identifier == Self.fileItemIdentifier else { return nil }
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = "Document"
        item.isBordered = false
        item.autovalidates = false
        // Keep the document identity and navigation together ahead of trailing items during overflow.
        item.visibilityPriority = .user

        let button = ProjectButton(title: "", target: self, action: #selector(showFolderMenu(_:)))
        button.isBordered = false
        button.controlSize = .small
        button.font = .systemFont(ofSize: Self.titleFontSize, weight: .light)
        button.contentTintColor = .secondaryLabelColor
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

        let title = FileTitleView()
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
        // Give AppKit a compressible slot while the stack keeps the project button at its fitted width.
        title.widthAnchor.constraint(greaterThanOrEqualToConstant: 1).isActive = true
        let widthLimit = title.widthAnchor.constraint(lessThanOrEqualToConstant: 1)
        widthLimit.isActive = true
        titleWidthLimit = widthLimit
        title.setClippingResistancePriority(.fittingSizeCompression, for: .horizontal)
        title.setVisibilityPriority(.detachOnlyIfNecessary, for: path)
        title.onLayout = { [weak self] in self?.updateDividerContinuation() }
        title.onWindowChange = { [weak self] in
            guard let self, let host = toolbarWindow, host !== document.window,
                  !document.isChangingFullScreen else { return }
            // AppKit may attach the title row after the window delegate callback.
            fullScreenTransitionDidFinish()
        }
        fileTitle = title
        item.view = title
        installRevisionStatus(in: title)

        update()
        return item
    }

    private func makePanelButtonItem(_ identifier: NSToolbarItem.Identifier) -> NSToolbarItem? {
        let left = identifier == Self.leftPanelItemIdentifier
        let name = left ? "Left Sidebar" : "Right Panel"
        let button = HeaderIconButton(symbol: left ? "sidebar.left" : "sidebar.right")
        button.target = self
        button.action = left ? #selector(toggleLeftSidebar) : #selector(toggleRightPanel)
        button.identifier = .init(left ? "Edit.Panel.ToggleLeft" : "Edit.Panel.ToggleRight")
        button.setButtonType(.pushOnPushOff)
        button.setAccessibilityLabel(name)
        let item: NSToolbarItem
        let content: NSView
        if left {
            let menu = document.sidebar.makeSidebarHeader()
            guard let view = menu.view else { return nil }
            item = menu
            content = view
        } else {
            let spaces = NSButton(title: "All spaces", target: document, action: #selector(DocumentWindow.toggleInspectorOverview(_:)))
            spaces.controlSize = .small
            spaces.isBordered = false
            spaces.toolTip = "Toggle Right Panel Space Overview"
            spaces.identifier = .init("Edit.Inspector.Spaces")
            content = spaces
            item = NSToolbarItem(itemIdentifier: identifier)
        }
        let header = PanelToolbarControls(toggle: button, content: content, leading: left) { [weak document] in
            guard let split = document?.window.contentViewController as? NSSplitViewController else { return nil }
            return split.splitViewItems.first { $0.behavior == (left ? .sidebar : .inspector) }?.viewController.view
        }
        if left { leftHeader = header } else { rightHeader = header }
        header.setExpanded(left ? sidebarHeaderVisible : terminalDocked)
        updatePanelButtons()
        item.label = name
        item.isBordered = false
        item.autovalidates = false
        item.visibilityPriority = .user
        item.view = header
        return item
    }

    @objc private func toggleLeftSidebar() { document.sidebar.toggleFromToolbar() }
    @objc private func toggleRightPanel() { document.togglePanel(.right, animated: true) }

    func updatePanelButtons() {
        for (visible, button, name) in [(document.isSidebarVisible, leftPanelButton, "Left Sidebar"),
                                        (document.isTerminalDockedRight, rightPanelButton, "Right Panel")] {
            button?.state = visible ? .on : .off
            button?.contentTintColor = visible ? .controlAccentColor : .secondaryLabelColor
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

    func resize() {
        fitLabels()
        if let host = toolbarWindow, host !== document.window {
            PanelLayout.withoutAnimation {
                updateDividerContinuation()
                host.layoutIfNeeded()
            }
        } else {
            updateDividerContinuation()
        }
    }

    func fullScreenTransitionDidFinish() {
        // AppKit can leave reveal animations on the whole row or on individual
        // item containers when moving the toolbar between windows.
        func finishReveal(_ view: NSView?) {
            view?.layer?.removeAnimation(forKey: #keyPath(CALayer.transform))
            view?.layer?.removeAnimation(forKey: #keyPath(CALayer.opacity))
            view?.needsDisplay = true
        }

        updateItems {
            if !toolbar.isVisible { toolbar.isVisible = true }
            fitLabels()
        }
        for item in toolbar.items where !item.isHidden {
            finishReveal(item.view)
            finishReveal(item.view?.superview)
        }
        if let rightPanelButton {
            finishReveal(fileTitle?.ancestorShared(with: rightPanelButton))
        }
        toolbarWindow?.displayIfNeeded()
    }

    private func updateDividerContinuation() {
        let window = document.window
        // Native tracking separators can only resolve splits in their own window.
        let detached = fileTitle?.window.map { $0 !== window } ?? false
        for item in toolbar.items where item.itemIdentifier == .sidebarTrackingSeparator || item.itemIdentifier == .inspectorTrackingSeparator {
            if item.isHidden != detached { item.isHidden = detached }
        }
        guard let fileTitle, let toolbarWindow = fileTitle.window,
              detached || !window.styleMask.contains(.fullSizeContentView),
              let split = window.contentViewController as? NSSplitViewController else {
            leftHeader?.setDetachedWidth(nil)
            rightHeader?.setDetachedWidth(nil)
            dividerContinuation.removeFromSuperview()
            return
        }

        // AppKit's tracking separators require the toolbar and split view in the same window.
        // A detached toolbar can still continue the visible sidebar edges across its own material.
        let host = toolbar.items.reduce(fileTitle as NSView) { commonAncestor, item in
            guard item.itemIdentifier == Self.leftPanelItemIdentifier || item.itemIdentifier == Self.rightPanelItemIdentifier,
                  let view = item.view, view.window === toolbarWindow, !item.isHidden else { return commonAncestor }
            return commonAncestor.ancestorShared(with: view) ?? commonAncestor
        }
        guard host !== fileTitle else {
            dividerContinuation.removeFromSuperview()
            return
        }
        var leadingMaterial: NSRect?
        var trailingMaterial: NSRect?
        let strokes: [NSRect] = split.splitViewItems.compactMap { item in
            let pane = item.viewController.view
            guard pane.window === window, pane.bounds.width > 0 else { return nil }
            guard item.behavior == .sidebar ? sidebarHeaderVisible : item.behavior == .inspector && terminalDocked else { return nil }
            // The split allocates the visible section before it translates the full-width glass content.
            guard let section = split.splitView.arrangedSubviews.first(where: { $0 === pane || pane.isDescendant(of: $0) }) else { return nil }
            let bounds = section.convert(section.bounds, to: nil)
            let edge: CGFloat
            let pixelOffset: CGFloat
            // Continue the visible glass edge on the sidebar's side of the gutter.
            switch item.behavior {
            case .sidebar: (edge, pixelOffset) = (bounds.maxX, -1)
            case .inspector: (edge, pixelOffset) = (bounds.minX, 0)
            default: return nil
            }
            // AppKit may place its toolbar window before the document reaches its full-screen origin.
            // Preserve each section's inset from its own window edge throughout that handoff.
            let edgeX = item.behavior == .sidebar ? edge : toolbarWindow.frame.width - (window.frame.width - edge)
            let backingEdge = toolbarWindow.convertToBacking(NSRect(x: edgeX, y: 0, width: 0, height: 0)).minX.rounded()
            let pixel = NSRect(x: backingEdge + pixelOffset, y: 0, width: 1, height: 1)
            let toolbarFrame = host.convert(toolbarWindow.convertFromBacking(pixel), from: nil)
            let stroke = NSRect(x: toolbarFrame.minX - host.bounds.minX, y: 0,
                                width: toolbarFrame.width, height: host.bounds.height)
            if toolbarWindow !== window, let header = item.behavior == .sidebar ? leftHeader : rightHeader {
                // Tracking separators cannot connect two windows. Constrain the same header slot
                // to the actual pane edge, in the toolbar window's coordinates, on each split resize.
                let section = header.convert(header.bounds, to: nil)
                let gap: CGFloat = 4
                header.setDetachedWidth(item.behavior == .sidebar ? edgeX - gap - section.minX :
                                            section.maxX - edgeX - gap - split.splitView.dividerThickness)
            }
            if item.behavior == .sidebar {
                leadingMaterial = NSRect(x: 0, y: 0, width: max(0, stroke.minX), height: stroke.height)
            } else {
                trailingMaterial = NSRect(x: stroke.maxX, y: 0, width: max(0, host.bounds.width - stroke.maxX), height: stroke.height)
            }
            return stroke
        }
        guard !strokes.isEmpty else {
            dividerContinuation.removeFromSuperview()
            return
        }
        if dividerContinuation.superview !== host {
            dividerContinuation.removeFromSuperview()
            host.addSubview(dividerContinuation, positioned: .below, relativeTo: nil)
        }
        if dividerContinuation.frame != host.bounds { dividerContinuation.frame = host.bounds }
        dividerContinuation.update(strokes, leading: leadingMaterial, trailing: trailingMaterial, color: split.splitView.dividerColor)
    }

    private func fitLabels() {
        let window = document.window
        let editor = document.editorContentView
        let exposed = editor.window === window ? editor.convert(editor.safeAreaRect, to: nil) : window.contentLayoutRect
        let zoom = window.standardWindowButton(.zoomButton)
        let controls = zoom.map { $0.convert($0.bounds, to: nil).maxX + 8 } ?? 84
        let button = document.languageFeatures.statusButton
        // Each accessory button reserves one native toolbar item gap.
        let buttonSpacing = Self.toolbarItemSpacing
        let serverWidth = ceil(button.intrinsicContentSize.width) + buttonSpacing
        let buttonSlot = Self.panelButtonSlotWidth
        let buttonsWidth = (sidebarHeaderVisible ? 0 : buttonSlot) + (terminalDocked ? 0 : buttonSlot)
        let iconSpacing = document.showsEmptyFolder ? 0 : Self.iconSpacing
        let width = max(0, floor(exposed.maxX - max(exposed.minX, controls) - 40 - iconSpacing - serverWidth - buttonsWidth))
        let fileIdeal = document.showsEmptyFolder ? 0 : fileLabel?.intrinsicContentSize.width ?? 0
        let folderIdeal = document.folderURL == nil ? 0 : min(folderButton?.intrinsicContentSize.width ?? 0, 160)

        var format = JJConflictPanel.Presentation.segments
        var revision = SourceControlRevisionBanner.Presentation.full
        func controlsWidth() -> CGFloat {
            let conflict = conflictControls.map { $0.width(for: format) + 12 } ?? 0
            let status = revisionStatus.map { $0.width(for: revision) + Self.itemSpacing } ?? 0
            let errors = diagnosticNavigationHidden ? 0 : errorNavigation.map {
                $0.intrinsicContentSize.width + Self.navigationSpacing + buttonSpacing
            } ?? 0
            return ceil(conflict + errors + status)
        }
        func titleWidth() -> CGFloat { width - controlsWidth() }
        if conflictControls != nil, folderIdeal + fileIdeal > titleWidth() { format = .menu }
        if revisionStatus != nil, folderIdeal + fileIdeal > titleWidth() { revision = .label }
        if revisionStatus != nil, folderIdeal + fileIdeal > titleWidth() { revision = .icon }
        if conflictControls != nil, titleWidth() < min(fileIdeal, 20) { format = .compactMenu }
        let room = max(0, titleWidth())
        let truncatedFolder = min(folderIdeal, max(0, room - fileIdeal))
        let folder = truncatedFolder >= min(32, folderIdeal) ? truncatedFolder : 0
        let file = min(fileIdeal, room - folder)
        let metadataRoom = room - folder - file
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
        let iconWidth = document.showsEmptyFolder ? 0 : Self.iconWidth + iconSpacing
        let gap = hideFolder || document.showsEmptyFolder ? 0 : Self.itemSpacing
        let revisionWidth = revisionStatus.map { $0.width(for: revision) + Self.itemSpacing } ?? 0
        // AppKit centers the view in a whole-point toolbar slot. Round up to keep its leading edge fixed.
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
            changeItem(Self.conflictsItemIdentifier, visible: conflict != nil)
            if let conflict, let item = toolbar.items.first(where: { $0.itemIdentifier == Self.conflictsItemIdentifier }),
               item.view !== conflict { item.view = conflict }
        }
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
        let visible = errorNavigation != nil && !diagnosticNavigationHidden
        errorNavigation?.isHidden = !visible
        changeItem(Self.diagnosticErrorsItemIdentifier, visible: visible)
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
private final class FileTitleView: NSStackView {
    var onLayout: (() -> Void)?
    var onWindowChange: (() -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        Task { @MainActor [weak self, weak window] in
            guard let self, let window, self.window === window else { return }
            onLayout?()
            onWindowChange?()
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        onLayout?()
    }

    override func layout() {
        super.layout()
        onLayout?()
    }
}

/// The pinned toggle sets the minimum width of each tracking toolbar section.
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
    private lazy var detachedWidth = widthAnchor.constraint(equalToConstant: 0)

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
        if !expanded { detachedWidth.isActive = false }
        collapsedWidth.isActive = !expanded
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    func setDetachedWidth(_ width: CGFloat?) {
        let width = width.map { max(collapsedWidth.constant, $0.rounded()) }
        if let width, !clip.isHidden {
            guard !detachedWidth.isActive || detachedWidth.constant != width else { return }
            detachedWidth.constant = width
            detachedWidth.isActive = true
        } else {
            guard detachedWidth.isActive else { return }
            detachedWidth.isActive = false
        }
        invalidateIntrinsicContentSize()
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
            let left = clip.convert(clip.bounds, to: nil).minX
            let width = max(clip.bounds.width - Self.buttonInset, pane.bounds.width - left - Self.buttonInset - 4)
            content.frame = NSRect(x: clip.bounds.maxX - width, y: clip.bounds.midY - 13, width: width, height: 26)
        } else {
            let size = content.fittingSize
            content.frame = NSRect(x: 0, y: clip.bounds.midY - size.height / 2, width: size.width, height: size.height)
        }
    }
}

@MainActor
class HeaderIconButton: NSButton {
    static let buttonSize = NSSize(width: 26, height: 24)

    init(symbol: String) {
        super.init(frame: .zero)
        title = ""
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        imagePosition = .imageOnly
        bezelStyle = .accessoryBarAction
        isBordered = false
        contentTintColor = .secondaryLabelColor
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
final class TitleBarDividers: NSView {
    private(set) var strokes: [NSRect] = []
    private var color = NSColor.separatorColor
    private let leadingMaterial = NSVisualEffectView()
    private let trailingMaterial = NSVisualEffectView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = .init("Edit.TitleBar.Dividers")
        for surface in [leadingMaterial, trailingMaterial] {
            surface.material = .sidebar
            surface.blendingMode = .behindWindow
            addSubview(surface)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func update(_ strokes: [NSRect], leading: NSRect?, trailing: NSRect?, color: NSColor) {
        for (surface, rect) in [(leadingMaterial, leading), (trailingMaterial, trailing)] {
            surface.isHidden = rect == nil
            if let rect, surface.frame != rect { surface.frame = rect }
        }
        guard self.strokes != strokes || self.color != color else { return }
        self.strokes = strokes
        self.color = color
        needsDisplay = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        for stroke in strokes where stroke.intersects(dirtyRect) {
            stroke.fill()
        }
    }
}

@MainActor
final class TitleBarLabel: NSTextField {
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
    var press: (() -> Bool)?
    override var mouseDownCanMoveWindow: Bool { press == nil }
    override func accessibilityPerformPress() -> Bool { press?() ?? super.accessibilityPerformPress() }
}
