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
        init(_ title: String, _ action: Action) { self.title = title; self.action = action }
    }

    private struct Lens {
        var anchor: Int?
        let title: String
        let label: String
        var tint: NSColor = .secondaryLabelColor
        var action: Action?
    }

    private final class Button: EditorCodeLensButton {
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
                        choices.append(Choice("Upgrade \(package.name)…", .change(.upgrade, [package])))
                        if included.insert(installed.package).inserted { outdated.append(package) }
                    }
                    choices.append(Choice("Uninstall \(package.name)…", .change(.uninstall, [installed.package])))
                } else if !row.hasOtherOptions {
                    choices.append(Choice("Install \(package.name)…", .change(.install, [package])))
                    if included.insert(package).inserted { missing.append(package) }
                }
                if row.hasOtherOptions, installed == nil || installed?.outdated == true {
                    choices.append(Choice("Why is installation unavailable?", .details("This entry uses options Edit cannot safely apply. Use brew bundle in a terminal after reviewing the file.")))
                }
            }
            choices.append(Choice("Remove from Brewfile", .remove(row.range)))
            if !busy { choices.append(Choice("Refresh Packages", .refresh)) }
            let color: NSColor = installed?.outdated == true ? .systemOrange : installed == nil && inventory != nil ? .systemRed : .secondaryLabelColor
            return Lens(anchor: row.range.location, title: title + " ▾", label: error ?? "\(package.name) · \(title)",
                        tint: color, action: .menu(choices))
        }
        func footer(_ title: String, _ action: Action? = nil, label: String? = nil, color: NSColor = .secondaryLabelColor) {
            lenses.append(Lens(title: title, label: label ?? title, tint: color, action: action))
        }
        if let failure = state.failure {
            footer("Command failed…", .details(failure), label: failure, color: .systemRed)
        }
        if busy {
            footer(state.progress ?? "Checking packages…")
            return
        }
        var extras: [Package] = []
        if model.complete {
            for kind in Brewfile.Kind.allCases {
                guard let items = state.inventories[kind]?.extras(for: model, kind: kind), !items.isEmpty else { continue }
                extras += items
                let label = "\(items.count) \(kind.label(items.count))"
                var choices = items.map { Choice("Insert \($0.name)", .insert([$0])) }
                if items.count > 1 { choices.insert(Choice("Insert all \(label)", .insert(items)), at: 0) }
                footer("+ \(label) ▾", .menu(choices), label: "Insert \(label) missing from this Brewfile")
            }
            if extras.count > 1 { footer("Insert all", .insert(extras)) }
        } else {
            let message = "Extra packages are hidden until the file contains only complete, literal declarations. Edit does not evaluate Ruby conditions or expressions."
            footer("Partial Brewfile…", .details(message), label: message)
        }
        if !missing.isEmpty { footer("Install \(missing.count)…", .change(.install, missing)) }
        if !outdated.isEmpty { footer("Upgrade \(outdated.count)…", .change(.upgrade, outdated)) }
        if !extras.isEmpty {
            var choices = extras.map { Choice("Uninstall \($0.kind.rawValue) “\($0.name)”…", .change(.uninstall, [$0])) }
            if extras.count > 1 { choices.append(Choice("Uninstall all \(extras.count) extras…", .change(.uninstall, extras))) }
            footer("Uninstall extras ▾", .menu(choices))
        }
        let warnings = Brewfile.Kind.allCases.compactMap { state.errors[$0] ?? state.inventories[$0]?.warning }
        if !warnings.isEmpty {
            let message = Set(warnings).sorted().joined(separator: "\n")
            footer("Check failed…", .details(message), label: message, color: .systemOrange)
        }
        if !state.checking.isEmpty { footer("Checking updates…") }
        footer("Refresh", .refresh)
    }

    private func menuItem(_ choice: Choice) -> NSMenuItem {
        let item = NSMenuItem(title: choice.title, action: #selector(activate(_:)), keyEquivalent: "")
        item.target = self
        if case .menu(let choices) = choice.action {
            item.submenu = menu(choices)
        } else {
            item.representedObject = (generation, choice.action)
        }
        return item
    }

    private func menu(_ choices: [Choice]) -> NSMenu {
        let menu = NSMenu()
        for choice in choices { menu.addItem(menuItem(choice)) }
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
            let end = text.length
            let separator = editor.preferredLineEnding
            let prefix = LineEditing.line(at: end, in: text).start == end ? "" : separator
            let value = prefix + items.map(\.declaration).joined(separator: separator) + separator
            let edit = EditorTextEdit(range: NSRange(location: end, length: 0), text: value)
            _ = editor.replaceFoundText([edit], caret: end + value.utf16.count)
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
            let target = items.count == 1 ? "“\(items[0].name)”" : "\(items.count) packages"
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
        guard !lenses.isEmpty, !editor.hasMarkedText(), editor.conflictEdits.isEmpty,
              let manager = editor.textLayoutManager, let text = editor.textStorage?.mutableString else {
            removeButtons(from: 0)
            resize(.zero)
            return
        }
        let visible = manager.textViewportLayoutController.viewportRange.map { editor.charRange($0, in: manager) }
        let font = NSFont.systemFont(ofSize: max(10, (editor.font ?? EditorTextView.defaultFont).pointSize - 1))
        let start = editor.textContainerOrigin.x + (editor.textContainer?.lineFragmentPadding ?? 0)
        var footerX = start
        var footerY: CGFloat?
        var count = 0
        var size = editor.wrapsWords ? NSSize.zero : NSSize(width: minimumSize.width, height: 0)
        var lastEdge: [CGFloat: CGFloat] = [:]
        for lens in lenses {
            if let anchor = lens.anchor, visible.map({ NSLocationInRange(anchor, $0) }) != true { continue }
            let width = ceil((lens.title as NSString).size(withAttributes: [.font: font]).width) + 8
            let frame: NSRect
            let baseline: CGFloat
            if let anchor = lens.anchor {
                guard anchor < text.length, let metrics = editor.laidOutLineMetrics(at: anchor),
                      metrics.bounds.maxY > editor.visibleRect.minY, metrics.bounds.minY < editor.visibleRect.maxY else { continue }
                let row = metrics.bounds
                let x = max(row.maxX, lastEdge[row.minY] ?? 0) + 12
                frame = NSRect(x: x, y: row.minY, width: width, height: row.height)
                guard !editor.wrapsWords || frame.maxX + 8 <= editor.bounds.maxX else { continue }
                lastEdge[row.minY] = frame.maxX
                baseline = metrics.baseline - row.minY
                if !editor.wrapsWords { size.width = max(size.width, frame.maxX + 8) }
            } else {
                let height = editor.defaultParagraphStyle?.minimumLineHeight ?? 20
                if footerY == nil {
                    if text.length == 0 { footerY = editor.textContainerOrigin.y }
                    else if let last = editor.laidOutLineBounds(at: text.length - 1) { footerY = last.maxY }
                    else { break }
                }
                guard var y = footerY else { break }
                if footerX > start, footerX + width + 8 > editor.bounds.width {
                    footerX = start
                    y += height
                    footerY = y
                }
                frame = NSRect(x: footerX, y: y, width: width, height: height)
                footerX = frame.maxX + 10
                baseline = height - editor.textBaselineOffset + (editor.font?.descender ?? -3).rounded()
                size.height = frame.maxY + editor.textContainerInset.height
            }
            let button: Button
            if count < buttons.count { button = buttons[count] }
            else {
                button = Button(frame: .zero)
                button.isBordered = false
                button.refusesFirstResponder = true
                button.target = self
                button.action = #selector(activate(_:))
                button.identifier = .init("Edit.Brewfile.Lens")
                editor.addSubview(button, positioned: .above, relativeTo: nil)
                buttons.append(button)
            }
            button.configure(title: lens.title, label: lens.label, font: font, baseline: baseline)
            button.tint = lens.tint
            button.command = lens.action.map { (generation, $0) }
            button.isEnabled = lens.action != nil && parse == nil
            if button.frame != frame { button.frame = frame }
            count += 1
        }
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
