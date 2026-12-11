import AppKit

@MainActor
final class BufferFind: NSObject, NSSearchFieldDelegate {
    private enum SearchAction {
        case locate, step(Int), selectAll
    }

    private unowned let document: DocumentWindow
    private let options = FindOptionButtons()
    private let field = NSSearchField()
    private let input = InputFieldEditor.make()
    private let bar = NSGlassEffectView()
    private var verticalAnchor: NSLayoutConstraint?
    private let count = NSTextField(labelWithString: "")
    private lazy var previous = button("chevron.up", "Previous Match", #selector(goBackward(_:)))
    private lazy var next = button("chevron.down", "Next Match", #selector(goForward(_:)))
    private lazy var openSidebar = button("sidebar.left", "Open in Sidebar", #selector(showSidebar(_:)))
    private lazy var close = button("xmark", "Close Find", #selector(closeFind(_:)))
    private var worker: Task<FindSearch.Outcome, Never>?
    private var publication: Task<Void, Never>?
    private var pendingStatusTimeout: Task<Void, Never>?
    private var pendingAction: SearchAction?
    private var results: [NSRange]?
    private var selected: Int?
    private var startPosition = 0
    private var editPending = false
    private var changingQueryOnOpen = false

    var isVisible: Bool { !bar.isHidden }
    var query: FindQuery { FindQuery(text: field.stringValue, options: options.options) }
    private var editor: EditorTextView { document.editor }

    init(document: DocumentWindow) {
        self.document = document
        super.init()
        options.options = document.findSettings.options
        field.placeholderString = "Find in Current Buffer"
        field.setAccessibilityLabel("Find in Current Buffer")
        field.cell?.allowsUndo = true
        field.usesSingleLineMode = false
        field.cell?.isScrollable = true
        field.sendsSearchStringImmediately = true
        field.stringValue = document.findSettings.query
        field.delegate = self
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        options.onChange = { [weak self] _ in self?.search(action: .locate, keepingHighlights: true) }

        count.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        count.textColor = .secondaryLabelColor
        count.lineBreakMode = .byTruncatingTail
        count.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let actions = NSStackView(views: options.buttons + [previous, next, openSidebar, close])
        actions.distribution = .fill
        actions.alignment = .centerY
        actions.spacing = 3
        actions.translatesAutoresizingMaskIntoConstraints = false
        for option in options.buttons {
            option.bezelStyle = .push
            option.widthAnchor.constraint(equalToConstant: 25).isActive = true
            option.heightAnchor.constraint(equalToConstant: 24).isActive = true
        }
        if let lastOption = options.buttons.last { actions.setCustomSpacing(6, after: lastOption) }
        let content = NSView()
        field.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(field)
        count.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(count)
        content.addSubview(actions)
        bar.cornerRadius = 20
        bar.contentView = content
        bar.translatesAutoresizingMaskIntoConstraints = false
        let preferredWidth = bar.widthAnchor.constraint(equalToConstant: 284)
        preferredWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            preferredWidth,
            field.topAnchor.constraint(equalTo: content.topAnchor, constant: 8),
            field.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 8),
            field.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -10),
            actions.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 4),
            count.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            count.trailingAnchor.constraint(lessThanOrEqualTo: actions.leadingAnchor, constant: -4),
            count.centerYAnchor.constraint(equalTo: actions.centerYAnchor),
            actions.trailingAnchor.constraint(equalTo: field.trailingAnchor),
            actions.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -7),
        ])
        bar.isHidden = true
    }

    deinit {
        worker?.cancel()
        publication?.cancel()
        pendingStatusTimeout?.cancel()
    }

    func fieldEditor(for client: Any?) -> NSTextView? {
        (client as? NSSearchField) === field ? input : nil
    }

    func controlTextDidChange(_ notification: Notification) {
        guard !changingQueryOnOpen else { return }
        search(action: .locate, keepingHighlights: true)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): move(by: 1)
        case #selector(NSResponder.cancelOperation(_:)): dismiss()
        default: return false
        }
        return true
    }

    private func installBar() {
        let editorContentView = document.editorContentView
        let area = editorContentView.safeAreaLayoutGuide
        editorContentView.addSubview(bar, positioned: .above, relativeTo: nil)
        let top = bar.topAnchor.constraint(equalTo: area.topAnchor, constant: 8)
        verticalAnchor = top
        NSLayoutConstraint.activate([
            top,
            bar.trailingAnchor.constraint(equalTo: area.trailingAnchor, constant: -12),
            bar.leadingAnchor.constraint(greaterThanOrEqualTo: area.leadingAnchor, constant: 6),
        ])
    }

    private func exposeMatch(_ range: NSRange) {
        guard let anchor = verticalAnchor, let host = bar.superview else { return }
        document.window.layoutIfNeeded()
        let current = bar.frame
        var segments = editor.highlightRects(for: [range]).map { host.convert($0, from: editor) }
        if segments.isEmpty {
            let rect = editor.firstRect(forCharacterRange: range, actualRange: nil)
            guard rect.height > 0 else { return }
            segments = [host.convert(document.window.convertFromScreen(rect), from: nil).insetBy(dx: -1, dy: 0)]
        }
        func coveredArea(_ frame: NSRect) -> CGFloat {
            segments.reduce(0) { total, segment in
                let overlap = frame.intersection(segment)
                return total + (overlap.isEmpty ? 0 : overlap.width * overlap.height)
            }
        }
        let covered = coveredArea(current)
        guard covered > 0 else { return }
        let moveDown = anchor.firstAttribute == .top
        let scroll = document.scrollView
        let area = host.convert(scroll.safeAreaRect, from: scroll)
        let y = moveDown ? area.minY + 8 : host.safeAreaRect.maxY - 8 - current.height
        guard coveredArea(current.offsetBy(dx: 0, dy: y - current.minY)) < covered else { return }
        anchor.isActive = false
        let next = moveDown ? bar.bottomAnchor.constraint(equalTo: scroll.safeAreaLayoutGuide.bottomAnchor, constant: -8)
                            : bar.topAnchor.constraint(equalTo: host.safeAreaLayoutGuide.topAnchor, constant: 8)
        next.isActive = true
        verticalAnchor = next
        document.window.layoutIfNeeded()
    }

    func show() {
        let wasVisible = isVisible
        let previousQuery = field.stringValue
        let seed = document.window.firstResponder === editor && document.hasTextDocument ? editorSeed() : nil
        if !wasVisible {
            installBar()
            bar.isHidden = false
        }
        document.window.makeFirstResponder(field)
        if let seed {
            let query = options.options.regularExpression ? NSRegularExpression.escapedPattern(for: seed) : seed
            changingQueryOnOpen = true
            input.replaceAllTextUndoably(with: query)
            changingQueryOnOpen = false
        }
        input.breakUndoCoalescing()
        field.selectText(nil)
        startPosition = editor.activeEnd(of: editor.selectedRange())
        if !wasVisible || field.stringValue != previousQuery { search(keepingHighlights: wasVisible) }
    }

    func dismiss() {
        guard isVisible else { return }
        if contains(document.window.firstResponder) { document.focusContent() }
        bar.isHidden = true
        bar.removeFromSuperview()
        verticalAnchor = nil
        cancelSearch()
        editPending = false
        document.resultDecorations.hideOverlayMatches()
        document.updateOccurrenceFindSettings()
    }

    func bufferReplaced() {
        guard isVisible else { results = nil; return }
        startPosition = editor.activeEnd(of: editor.selectedRange())
        search()
    }

    func bufferDidEdit(_ storage: NSTextStorage, edits: [EditorTextEdit]?) {
        guard isVisible else {
            if publication != nil { cancelSearch() }
            results = nil
            return
        }
        cancelSearch(keepingHighlights: true)
        results = nil
        let checksBoundaries = options.options.wholeWord || options.options.regularExpression
        document.resultDecorations.overlaySourceDidEdit(storage, edits: edits, checkingBoundaries: checksBoundaries)
        guard !editPending else { return }
        editPending = true
        schedulePendingStatus()
        // TextKit lays out the rebased ranges after its current edit notification.
        Task { [weak self] in
            guard let self, editPending else { return }
            editPending = false
            startPosition = editor.activeEnd(of: editor.selectedRange())
            search(action: pendingAction, keepingHighlights: true)
        }
    }

    func move(by direction: Int) {
        if let results { step(direction, in: results) }
        else if publication != nil || editPending { pendingAction = .step(direction) }
        else { search(action: .step(direction)) }
    }

    func handleKey(_ event: NSEvent) -> Bool {
        guard isVisible, document.window.attachedSheet == nil,
              let responder = document.window.firstResponder,
              responder === editor || contains(responder),
              (responder as? NSTextView)?.hasMarkedText() != true else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if event.keyCode == 53, modifiers.isEmpty || modifiers == .shift {
            dismiss()
            return true
        }
        if (event.keyCode == 36 || event.keyCode == 76), responder === input {
            if modifiers == .shift { move(by: -1); return true }
            if modifiers == .control {
                input.insertText("\n", replacementRange: input.selectedRange())
                return true
            }
        }
        if (event.keyCode == 36 || event.keyCode == 76) && modifiers == .option {
            if let results { selectAll(in: results) }
            else if publication != nil || editPending { pendingAction = .selectAll }
            return true
        }
        if modifiers == [.command, .option] {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "c": options.toggle(\.caseSensitive)
            case "w": options.toggle(\.wholeWord)
            case "r": options.toggle(\.regularExpression)
            default: return false
            }
            return true
        }
        return false
    }

    private func contains(_ responder: NSResponder?) -> Bool {
        responder === input || (responder as? NSView)?.isDescendant(of: bar) == true
    }

    private func editorSeed() -> String? {
        let source = editor.string as NSString
        let selection = editor.selectedRange()
        if selection.length > 0 {
            guard selection.upperBound <= source.length,
                  selection.upperBound <= LineEditing.line(at: selection.location, in: source).contentEnd else { return nil }
            return source.substring(with: selection)
        }
        guard let word = OccurrenceSearch.word(at: selection.location, in: source, language: editor.syntaxLanguage) else { return nil }
        return source.substring(with: word)
    }

    private func schedulePendingStatus() {
        guard isVisible, pendingStatusTimeout == nil else { return }
        pendingStatusTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            guard let self else { return }
            document.resultDecorations.showOverlayMatches(in: "", ranges: [], selected: nil)
            showStatus("Searching…")
        }
    }

    private func search(action: SearchAction? = nil, keepingHighlights: Bool = false) {
        cancelSearch(keepingHighlights: keepingHighlights)
        editPending = false
        pendingAction = action
        results = nil
        selected = nil
        if isVisible && !keepingHighlights {
            document.resultDecorations.showOverlayMatches(in: "", ranges: [], selected: nil)
            showStatus("")
        }
        document.updateOccurrenceFindSettings()
        let query = query
        guard !query.text.isEmpty, document.hasTextDocument else {
            publish(.matches([]))
            return
        }
        schedulePendingStatus()
        let text = editor.string
        let scope = editor.focusRanges
        let worker = Task.detached(priority: .userInitiated) {
            FindSearch.match(query.text, in: text, options: query.options, ranges: scope)
        }
        self.worker = worker
        publication = Task { [weak self] in
            let outcome = await worker.value
            #if EDIT_AGENT_CHECKS
            if !Task.isCancelled { await self?.document.beforePublishingBufferFindForCheck?() }
            #endif
            guard let self, !Task.isCancelled else { return }
            publish(outcome)
        }
    }

    private func cancelSearch(keepingHighlights: Bool = false) {
        worker?.cancel()
        worker = nil
        publication?.cancel()
        publication = nil
        pendingAction = nil
        if !keepingHighlights {
            pendingStatusTimeout?.cancel()
            pendingStatusTimeout = nil
        }
    }

    private func publish(_ outcome: FindSearch.Outcome) {
        let action = pendingAction
        cancelSearch()
        switch outcome {
        case .invalidExpression:
            results = []
            showStatus("Invalid regex")
            if isVisible { document.resultDecorations.showOverlayMatches(in: "", ranges: [], selected: nil) }
            if case .selectAll = action, isVisible, contains(document.window.firstResponder) { document.focusContent() }
        case .matches(let hits):
            let matches = hits.map(\.range)
            results = matches
            selected = matches.firstIndex(of: editor.selectedRange())
            switch action {
            case .locate where isVisible && (contains(document.window.firstResponder) || document.window.firstResponder === editor):
                if let index = matches.firstIndex(where: { $0.location >= startPosition }) ?? matches.indices.first {
                    select(index, in: matches)
                    return
                }
            case .step(let direction) where !matches.isEmpty:
                step(direction, in: matches)
                return
            case .selectAll where isVisible:
                if contains(document.window.firstResponder) || document.window.firstResponder === editor { selectAll(in: matches) }
            default: break
            }
            refresh(matches)
        }
    }

    private func step(_ direction: Int, in matches: [NSRange]) {
        guard !matches.isEmpty else { return }
        let selection = editor.selectedRange()
        let index: Int
        if let current = matches.firstIndex(of: selection) {
            index = (current + direction + matches.count) % matches.count
        } else if direction > 0 {
            index = matches.firstIndex { $0.location >= selection.upperBound } ?? 0
        } else {
            index = matches.lastIndex { $0.upperBound <= selection.location } ?? matches.count - 1
        }
        select(index, in: matches)
    }

    private func select(_ index: Int, in matches: [NSRange]) {
        let range = matches[index]
        selected = index
        editor.setCaretSelections([range])
        editor.revealRangeWithLayout(range)
        refresh(matches)
    }

    private func selectAll(in matches: [NSRange]) {
        guard document.hasTextDocument else { return }
        if let primary = matches.firstIndex(of: editor.selectedRange()) ?? matches.indices.first {
            selected = primary
            var selections = matches
            let primaryRange = selections.remove(at: primary)
            selections.append(primaryRange)
            editor.setCaretSelections(selections)
            refresh(matches)
        }
        document.focusContent()
    }

    private func refresh(_ matches: [NSRange]) {
        guard isVisible else { return }
        let total = matches.count == 1 ? "1 match" : "\(matches.count) matches"
        let detail = selected.map { "\($0 + 1) of \(matches.count)" } ?? total
        showStatus(field.stringValue.isEmpty ? "" : matches.isEmpty ? "No results" : detail, hasMatches: !matches.isEmpty)
        if let selected { exposeMatch(matches[selected]) }
        document.resultDecorations.showOverlayMatches(in: editor.string, ranges: matches,
                                                      selected: selected.map { matches[$0] })
    }

    private func showStatus(_ text: String, hasMatches: Bool = false) {
        if count.stringValue != text { count.stringValue = text }
        previous.isEnabled = hasMatches
        next.isEnabled = hasMatches
    }

    private func button(_ symbol: String, _ label: String, _ action: Selector) -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: label)!,
                              target: self, action: action)
        button.isBordered = false
        button.controlSize = .small
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.widthAnchor.constraint(equalToConstant: 23).isActive = true
        button.heightAnchor.constraint(equalToConstant: 24).isActive = true
        return button
    }

    @objc private func goBackward(_ sender: Any?) { move(by: -1) }
    @objc private func goForward(_ sender: Any?) { move(by: 1) }
    @objc private func showSidebar(_ sender: Any?) { document.performFind(.findInSidebar) }
    @objc private func closeFind(_ sender: Any?) { dismiss() }
}
