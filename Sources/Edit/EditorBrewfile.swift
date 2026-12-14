import AppKit

@MainActor
final class EditorBrewfile: NSObject {
    typealias Package = Brewfile.Package

    private enum Action {
        case insert([Package])
        case remove(NSRange)
        case change(BrewCommand.Action, [Package])
        case refresh
        case details(String)
        case menu([Choice])
    }

    private struct Choice {
        let title: String
        let action: Action
        let packageName: String?

        init(_ title: String, _ action: Action, name: String? = nil) {
            self.title = title
            self.action = action
            packageName = name
        }

        init(_ operation: BrewCommand.Action, _ package: Package, alias: String? = nil) {
            let name = alias ?? package.name
            self.init("\(operation.rawValue) \(name)…", .change(operation, [package]), name: name)
        }
    }

    private struct Lens {
        var anchor: Int?
        let title: String
        let label: String
        let style: BrewfileButton.Style
        var action: Action?
    }

    private final class Button: BrewfileButton {
        var command: (Int, Action)?
    }

    let file: URL
    private unowned let editor: EditorTextView
    private let state: BrewState
    private var source: String?
    private var model: Brewfile?
    private var parse: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var lenses: [Lens] = []
    private var extras: [Package] = []
    private var restorations: [Package: NSRange] = [:]
    private var bulk: [Choice] = []
    private var buttons: [Button] = []
    private var generation = 0
    private var inventoryRevision = 0
    private(set) var minimumSize: NSSize = .zero
#if EDIT_AGENT_CHECKS
    var confirmForCheck: ((NSAlert) -> Bool)?
#endif

    init(editor: EditorTextView, file: URL, state: BrewState) {
        self.editor = editor
        self.file = file
        self.state = state
        super.init()
        state.observe(self)
    }

    deinit {
        parse?.cancel()
        timeout?.cancel()
    }

    func reset() {
        generation += 1
        parse?.cancel()
        timeout?.cancel()
        removeButtons(from: 0)
        resize(.zero)
    }

    func update() {
        let text = editor.sourceString
        guard source != text else { return }
        generation += 1
        source = text
        parse?.cancel()
        if timeout == nil, model != nil {
            timeout = Task { [weak self] in
                guard (try? await Task.sleep(for: .milliseconds(750))) != nil else { return }
                self?.model = nil
                self?.inventoryChanged()
            }
        }
        let analysis = editor.syntaxAnalysis
        parse = Task { [weak self] in
            let tree = await analysis.tree(in: text, language: .ruby)
            guard !Task.isCancelled else { return }
            let query = Task.detached { text.isEmpty ? Brewfile() : tree?.brewfile() }
            let result = await withTaskCancellationHandler { await query.value } onCancel: { query.cancel() }
            guard !Task.isCancelled, let self else { return }
            timeout?.cancel()
            timeout = nil
            parse = nil
            model = result
            inventoryChanged()
        }
    }

    func documentation(at word: NSRange) -> EditorLanguageHover? {
        guard parse == nil, let text = model?.methods[word] else { return nil }
        return EditorLanguageHover(text: text + "\n\n[Homebrew Bundle](https://docs.brew.sh/Brew-Bundle-and-Brewfile)",
                                   isMarkdown: true, range: word, server: nil, solidityDocumentation: nil)
    }

    func inventoryChanged(revision: Int? = nil) {
        // A completed update check for another manager must not invalidate a confirmation sheet.
        if let revision, inventoryRevision != revision {
            inventoryRevision = revision
            generation += 1
        }
        defer { editor.requestLineRefresh() }
        extras = []
        bulk = []
        restorations = [:]
        guard let model else { lenses = []; return }
        let busy = state.progress != nil || !state.pending.isEmpty
        var included = Set<Package>()
        var missing: [Package] = []
        var outdated: [Package] = []
        lenses = model.rows.map { row in
            let package = row.package
            let inventory = state.inventories[package.kind]
            let installed = inventory?.lookup(package)
            let error = state.errors[package.kind]
            let title = installed?.title ?? (inventory != nil ? "Not installed" : error != nil ? "Unavailable" : "Checking…")
            var choices: [Choice] = []
            if !busy, inventory != nil {
                if let installed {
                    if installed.outdated, !row.hasOtherOptions {
                        choices.append(Choice(.upgrade, package))
                        if included.insert(installed.package).inserted { outdated.append(package) }
                    }
                } else if !row.hasOtherOptions {
                    choices.append(Choice(.install, package))
                    if included.insert(package).inserted { missing.append(package) }
                }
                if row.hasOtherOptions, installed == nil || installed?.outdated == true {
                    choices.append(Choice("Why is installation unavailable?", .details("This entry uses options Edit cannot safely apply. Use brew bundle in a terminal after reviewing the file.")))
                }
            }
            choices.append(Choice("Remove from Brewfile", .remove(row.range)))
            if !busy, let installed {
                choices.append(Choice(.uninstall, installed.package, alias: package.name))
            }
            let style: BrewfileButton.Style
            if let installed {
                let upgrade = installed.outdated && installed.latest != installed.version ? installed.latest : nil
                style = .status(symbol: installed.outdated ? "arrow.up" : "checkmark",
                                color: installed.outdated ? .systemOrange : .systemGreen,
                                value: installed.version ?? title, upgrade: upgrade)
            } else if inventory != nil {
                style = .status(symbol: "arrow.down", color: .systemRed,
                                value: row.hasOtherOptions ? "Not installed" : "Install", upgrade: nil)
            } else {
                style = .action(.secondaryLabelColor)
            }
            return Lens(anchor: row.range.location, title: title, label: error ?? "\(package.name) · \(title)",
                        style: style, action: .menu(choices))
        }
        func notice(_ title: String, _ message: String? = nil, color: NSColor = .secondaryLabelColor) {
            lenses.append(Lens(title: title, label: message ?? title, style: .action(color), action: message.map(Action.details)))
        }
        if let failure = state.failure { notice("Command failed…", failure, color: .systemRed) }
        if busy {
            notice(state.progress ?? "Checking packages…")
            return
        }
        if model.complete {
            let matches = model.commented.compactMap { entry -> (Package, NSRange)? in
                guard let installed = state.inventories[entry.package.kind]?.lookup(entry.package) else { return nil }
                return (installed.package, entry.prefix)
            }
            for (package, entries) in Dictionary(grouping: matches, by: { $0.0 }) where entries.count == 1 {
                restorations[package] = entries[0].1
            }
            var groups: [Choice] = []
            for kind in Brewfile.Kind.allCases {
                guard let items = state.inventories[kind]?.extras(for: model, kind: kind), !items.isEmpty else { continue }
                extras += items
                groups.append(Choice("Add \(items.count) \(kind.label(items.count))", .insert(items)))
            }
            if groups.count > 1 { bulk.append(Choice("Add by Manager", .menu(groups))) }
        } else {
            notice("Partial Brewfile…", "Extra packages are hidden until the file contains only complete, literal declarations. Edit does not evaluate Ruby conditions or expressions.")
        }
        if !missing.isEmpty { bulk.append(Choice("Install \(missing.count) missing…", .change(.install, missing))) }
        if !outdated.isEmpty { bulk.append(Choice("Upgrade \(outdated.count) outdated…", .change(.upgrade, outdated))) }
        bulk.append(Choice("Refresh", .refresh))
        if !extras.isEmpty {
            let noun = extras.count == 1 ? "extra" : "extras"
            bulk.append(Choice("Uninstall \(extras.count) \(noun)…", .change(.uninstall, extras)))
        }
        let warnings = Brewfile.Kind.allCases.compactMap { state.errors[$0] ?? state.inventories[$0]?.warning }
        if !warnings.isEmpty { notice("Check failed…", Set(warnings).sorted().joined(separator: "\n"), color: .systemOrange) }
        if !state.checking.isEmpty { notice("Checking updates…") }
    }

    private func extraMenu(_ package: Package) -> NSMenu {
        let verb = restorations[package] == nil ? "Add" : "Uncomment"
        return menu([Choice("\(verb) \(package.name)", .insert([package]), name: package.name),
                     Choice(.uninstall, package)])
    }

    private func menuItem(_ choice: Choice) -> NSMenuItem {
        let item = NSMenuItem(title: choice.title, action: #selector(activate(_:)), keyEquivalent: "")
        item.target = self
        let title = NSMutableAttributedString(string: choice.title, attributes: [.font: NSFont.menuFont(ofSize: 0)])
        if case .change(.uninstall, _) = choice.action {
            title.addAttribute(.foregroundColor, value: NSColor.systemRed, range: NSRange(location: 0, length: title.length))
        }
        if let name = choice.packageName {
            title.addAttributes([.font: MonospaceFont.medium.at(NSFont.systemFontSize),
                                 .backgroundColor: NSColor.labelColor.withAlphaComponent(0.08)],
                                range: (choice.title as NSString).range(of: name, options: .backwards))
        }
        item.attributedTitle = title
        if case .menu(let choices) = choice.action {
            item.submenu = menu(choices)
        } else {
            item.representedObject = (generation, choice.action)
        }
        return item
    }

    private func menu(_ choices: [Choice]) -> NSMenu {
        let menu = NSMenu()
        for choice in choices {
            if case .change(.uninstall, _) = choice.action { menu.addItem(.separator()) }
            menu.addItem(menuItem(choice))
        }
        return menu
    }

    func menuItems(at offset: Int) -> [NSMenuItem] {
        guard parse == nil, editor.isEditable, !editor.hasMarkedText(), editor.conflictEdits.isEmpty,
              let text = editor.textStorage?.mutableString, (0...text.length).contains(offset) else { return [] }
        let line = LineEditing.line(at: offset, in: text)
        var choices: [Choice] = []
        for lens in lenses {
            guard let action = lens.action else { continue }
            if let anchor = lens.anchor {
                if NSLocationInRange(anchor, line.contentRange), case .menu(let items) = action { choices += items }
            } else if line.end == text.length {
                choices.append(Choice(lens.title, action))
            }
        }
        if line.end == text.length {
            if !extras.isEmpty { choices.append(Choice("Add all", .insert(extras))) }
            choices += bulk
        }
        return choices.map(menuItem)
    }

    private func current(_ token: Int) -> Bool {
        token == generation && parse == nil && editor.brewfile === self && editor.isEditable &&
            editor.conflictEdits.isEmpty && !editor.hasMarkedText() && editor.sourceString == source
    }

    @objc private func activate(_ sender: Any) {
        guard let (token, action) = (sender as? Button)?.command ?? (sender as? NSMenuItem)?.representedObject as? (Int, Action),
              current(token), let text = editor.textStorage?.mutableString, let window = editor.window,
              window.attachedSheet == nil else { return }
        switch action {
        case .menu(let choices):
            guard let button = sender as? Button else { return }
            menu(choices).popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY), in: button)
        case .refresh:
            state.refresh()
        case .details(let message):
            let alert = NSAlert()
            alert.messageText = "Brewfile"
            alert.informativeText = message
            alert.beginSheetModal(for: window)
        case .insert(let items):
            let prefixes = items.compactMap { restorations[$0] }.sorted { $0.location < $1.location }
            var edits = prefixes.map { EditorTextEdit(range: $0, text: "") }
            var caret = prefixes.first?.location ?? 0
            let additions = items.filter { restorations[$0] == nil }
            if !additions.isEmpty {
                let end = text.length
                let separator = editor.preferredLineEnding
                let prefix = LineEditing.line(at: end, in: text).start == end ? "" : separator
                let value = prefix + additions.map(\.declaration).joined(separator: separator) + separator
                edits.append(EditorTextEdit(range: NSRange(location: end, length: 0), text: value))
                caret = end + value.utf16.count - prefixes.reduce(0) { $0 + $1.length }
            }
            _ = editor.replaceFoundText(edits, caret: caret)
        case .remove(let range):
            let first = LineEditing.line(at: range.location, in: text)
            let last = LineEditing.line(at: range.upperBound - 1, in: text)
            let prefix = text.substring(with: NSRange(first.start..<range.location))
            let suffix = text.substring(with: NSRange(range.upperBound..<last.contentEnd))
            let entire = (prefix + suffix).trimmingCharacters(in: .whitespaces).isEmpty
            let removal = entire ? NSRange(first.start..<last.end) : range
            _ = editor.replaceFoundText([EditorTextEdit(range: removal, text: "")], caret: removal.location)
        case .change(let operation, let items):
            let alert = NSAlert()
            let target = items.count == 1 ? "this package" : "\(items.count) packages"
            alert.messageText = "\(operation.rawValue) \(target)?"
            alert.informativeText = "This changes packages on this Mac. The Brewfile stays unchanged."
            let list = NSTextView.scrollableTextView()
            let view = list.documentView as? NSTextView
            view?.isEditable = false
            view?.font = EditorTextView.defaultFont
            view?.string = items.map(\.declaration).joined(separator: "\n")
            list.frame.size = NSSize(width: 400, height: min(240, 32 + CGFloat(items.count) * 22))
            alert.accessoryView = list
            let button = alert.addButton(withTitle: operation.rawValue)
            button.keyEquivalent = ""
            button.hasDestructiveAction = operation == .uninstall
            alert.addButton(withTitle: "Cancel").keyEquivalent = "\r"
            let confirmed = { [weak self] in
                guard let self, current(token) else { return }
                state.perform(operation, packages: items)
            }
#if EDIT_AGENT_CHECKS
            if let confirmForCheck {
                if confirmForCheck(alert) { confirmed() }
                return
            }
#endif
            alert.beginSheetModal(for: window) { response in
                if response == .alertFirstButtonReturn { confirmed() }
            }
        }
    }

    func layout() {
        guard !lenses.isEmpty || !bulk.isEmpty, !editor.hasMarkedText(), editor.conflictEdits.isEmpty,
              let manager = editor.textLayoutManager, let text = editor.textStorage?.mutableString else {
            removeButtons(from: 0)
            resize(.zero)
            return
        }
        let visible = manager.textViewportLayoutController.viewportRange.map { editor.charRange($0, in: manager) }
        let font = editor.sourceFaces.regular
        let pointSize = max(10, font.pointSize - 1)
        let label = NSFont.systemFont(ofSize: pointSize, weight: .medium)
        let mono = MonospaceFont.medium.at(pointSize)
        let cell = editor.sourceFaces.columnWidth
        let height = editor.defaultParagraphStyle?.minimumLineHeight ?? 20
        let baseline = height - editor.textBaselineOffset + font.descender.rounded()
        let start = editor.textContainerOrigin.x + (editor.textContainer?.lineFragmentPadding ?? 0)
        let right = min(editor.bounds.width, editor.enclosingScrollView?.contentSize.width ?? editor.bounds.width) - start
        let width = max(1, right - start)
        let column = min(42 * cell, max(0, width - min(17 * cell, width * 0.4)))
        var count = 0
        var size = editor.wrapsWords ? NSSize.zero : NSSize(width: minimumSize.width, height: 0)

        func place(_ lens: Lens, _ frame: NSRect, at offset: CGFloat, extra: Package? = nil) {
            guard frame.intersects(editor.visibleRect) else { return }
            let button: Button
            if count < buttons.count {
                button = buttons[count]
            } else {
                button = Button(frame: .zero)
                button.isBordered = false
                button.refusesFirstResponder = true
                button.target = self
                button.action = #selector(activate(_:))
                button.identifier = .init("Edit.Brewfile.Lens")
                editor.addSubview(button, positioned: .above, relativeTo: nil)
                buttons.append(button)
            }
            if button.title != lens.title { button.title = lens.title }
            if button.toolTip != lens.label {
                button.toolTip = lens.label
                button.setAccessibilityLabel(lens.label)
            }
            if button.font != font { button.font = font }
            button.style = lens.style
            button.baseline = offset
            button.command = lens.action.map { (generation, $0) }
            button.isEnabled = lens.action != nil && parse == nil
            button.more = nil
            if let extra {
                button.more = { [weak self, generation] in
                    guard let self, current(generation) else { return nil }
                    return extraMenu(extra)
                }
            }
            if button.frame != frame { button.frame = frame }
            count += 1
        }

        func textWidth(_ text: String, _ face: NSFont) -> CGFloat {
            ceil((text as NSString).size(withAttributes: [.font: face]).width)
        }
        var lastEdge: [CGFloat: CGFloat] = [:]
        for lens in lenses {
            guard let anchor = lens.anchor, anchor < text.length, visible.map({ NSLocationInRange(anchor, $0) }) == true,
                  let metrics = editor.laidOutLineMetrics(at: anchor) else { continue }
            let row = metrics.bounds
            let length: CGFloat
            if case .status(let icon, _, let value, let upgrade) = lens.style {
                let versions = value + (upgrade.map { " → " + $0 } ?? "")
                length = textWidth(versions, icon == "arrow.down" ? label : mono) + ceil(pointSize * 1.65) + 22
            } else {
                length = textWidth(lens.title, label) + 10
            }
            let preferred = min(start + column, right - length)
            let x = max(preferred, max(row.maxX, lastEdge[row.minY] ?? 0) + 12)
            let frame = NSRect(x: x, y: row.minY, width: length, height: row.height)
            guard !editor.wrapsWords || frame.maxX + 8 <= editor.bounds.maxX else { continue }
            lastEdge[row.minY] = frame.maxX
            if !editor.wrapsWords { size.width = max(size.width, frame.maxX + 8) }
            place(lens, frame, at: metrics.baseline - row.minY)
        }

        // Include the final insertion row even when the file is empty or ends in a newline.
        let last = text.length > 0 ? editor.laidOutLineBounds(at: text.length - 1) : nil
        let emptyLine = LineEditing.line(at: text.length, in: text).start == text.length
        var y = last?.maxY ?? (editor.textContainerOrigin.y + manager.usageBoundsForTextContainer.maxY)
        if text.length == 0 { y = editor.textContainerOrigin.y + height }
        else if emptyLine, last != nil { y += height }
        y += ceil(height / 2)
        for lens in lenses where lens.anchor == nil {
            place(lens, NSRect(x: start - 5, y: y, width: min(width, textWidth(lens.title, label) + 10), height: height), at: baseline)
            y += height
        }
        if !extras.isEmpty {
            let addWidth = textWidth("Add all", label) + 10
            let reserved = addWidth + 42
            let heading = "Installed outside Brewfile  \(extras.count)"
            let title = textWidth(heading, label) + reserved < width ? heading : "Unlisted  \(extras.count)"
            let bar = NSRect(x: start, y: y, width: width, height: height + 14)
            place(Lens(title: title, label: heading, style: .heading(reserved: reserved)), bar, at: baseline + 7)
            let add = Lens(title: "Add all", label: "Add all to Brewfile", style: .action(.systemBlue), action: .insert(extras))
            place(add, NSRect(x: right - 34 - addWidth, y: y + 7, width: addWidth, height: height), at: baseline)
            y += 7
        } else if !bulk.isEmpty {
            let refresh = Lens(title: "Refresh", label: "Refresh Packages", style: .action(.secondaryLabelColor), action: .refresh)
            place(refresh, NSRect(x: start - 5, y: y, width: textWidth(refresh.title, label) + 10, height: height), at: baseline)
        }
        if bulk.count > 1 {
            let more = Lens(title: "•••", label: "Package Actions", style: .action(.secondaryLabelColor), action: .menu(bulk))
            let x = extras.isEmpty ? start + textWidth("Refresh", label) + 12 : right - 28
            place(more, NSRect(x: x, y: y, width: 28, height: height), at: baseline)
        }
        y += extras.isEmpty ? height : height + 9
        let wrap = max(6, Int((column - 8) / cell))
        for package in extras {
            let method = package.kind.rawValue
            let lines = (method.count + package.name.count + 3 + wrap - 1) / wrap
            let frame = NSRect(x: start, y: y, width: width, height: height * CGFloat(lines))
            y = frame.maxY
            guard frame.intersects(editor.visibleRect) else { continue }
            let restore = restorations[package] != nil
            let verb = restore ? "Uncomment" : "Add to Brewfile"
            let version = state.inventories[package.kind]?.lookup(package)?.version
            let style = BrewfileButton.Style.suggestion(method: method, name: package.name, version: version,
                                                       restore: restore, column: column, wrap: wrap)
            let lens = Lens(title: package.declaration, label: "\(verb) · \(package.declaration)", style: style, action: .insert([package]))
            place(lens, frame, at: baseline, extra: package)
        }
        size.height = y + editor.textContainerInset.height
        removeButtons(from: count)
        resize(size)
    }

    private func removeButtons(from count: Int) {
        for button in buttons[count...] { button.removeFromSuperview() }
        buttons.removeLast(buttons.count - count)
    }

    private func resize(_ size: NSSize) {
        let old = minimumSize
        guard size != old else { return }
        minimumSize = size
        var frame = editor.frame.size
        if !editor.wrapsWords, frame.width <= ceil(old.width), size.width < old.width,
           let scroll = editor.enclosingScrollView, let manager = editor.textLayoutManager {
            let textWidth = ceil(manager.usageBoundsForTextContainer.maxX + 2 * editor.textContainerOrigin.x)
            frame.width = max(scroll.contentSize.width, textWidth, size.width)
        }
        if frame.height <= ceil(old.height), size.height < old.height, let manager = editor.textLayoutManager {
            frame.height = max(size.height, manager.usageBoundsForTextContainer.maxY + 2 * editor.textContainerInset.height)
        }
        editor.setFrameSize(frame)
    }
}
