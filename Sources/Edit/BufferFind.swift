import AppKit

@MainActor
final class BufferFind: NSObject {
    private enum SearchAction {
        case locate, step(Int), selectAll
    }

    private unowned let document: DocumentWindow
    private let options = FindOptionButtons()
    private lazy var field = FindInput(name: "Find in Current Buffer", options: options.buttons)
    private let bar = BufferFindBar(frame: .zero)
    private let count = NSTextField(labelWithString: "")
    private lazy var previous = button("chevron.up", "Previous Match", #selector(goBackward(_:)))
    private lazy var next = button("chevron.down", "Next Match", #selector(goForward(_:)))
    private lazy var openSidebar = button("sidebar.left", "Open in Sidebar", #selector(showSidebar(_:)))
    private lazy var close = button("xmark", "Close Find", #selector(closeFind(_:)))
    private var worker: Task<FindSearch.Outcome, Never>?
    private var publication: Task<Void, Never>?
    private var retainedHighlightTimeout: Task<Void, Never>?
    private var pendingAction: SearchAction?
    private var results: [NSRange]?
    private var selected: Int?
    private var startPosition = 0
    private var editPending = false
    private var changingQueryOnOpen = false

    var isVisible: Bool { !bar.isHidden }
    var query: FindQuery { FindQuery(text: field.value, options: options.options) }
    private var editor: EditorTextView { document.editor }

    init(document: DocumentWindow) {
        self.document = document
        super.init()
        options.options = document.findSettings.options
        field.load(document.findSettings.query)
        field.onChange = { [weak self] in
            guard let self, !changingQueryOnOpen else { return }
            search(action: .locate)
        }
        options.onChange = { [weak self] _ in self?.search(action: .locate) }
        field.onReturn = { [weak self] in self?.move(by: 1) }
        field.onShiftReturn = { [weak self] in self?.move(by: -1) }
        field.onEscape = { [weak self] in self?.dismiss() }

        count.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        count.textColor = .secondaryLabelColor
        count.lineBreakMode = .byTruncatingTail
        count.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let actions = NSStackView(views: [count, previous, next, openSidebar, close])
        actions.spacing = 1
        actions.alignment = .centerY
        bar.install(field, actions: actions)
        bar.isHidden = true
    }

    deinit {
        worker?.cancel()
        publication?.cancel()
        retainedHighlightTimeout?.cancel()
    }

    func show() {
        let wasVisible = isVisible
        let previousQuery = field.value
        let seed = document.window.firstResponder === editor && document.hasTextDocument ? editorSeed() : nil
        if !wasVisible {
            document.installBufferFindBar(bar)
            bar.isHidden = false
        }
        document.window.makeFirstResponder(field.input)
        if let seed {
            let query = options.options.regularExpression ? NSRegularExpression.escapedPattern(for: seed) : seed
            changingQueryOnOpen = true
            field.input.replaceAllTextUndoably(with: query)
            changingQueryOnOpen = false
        }
        field.input.breakUndoCoalescing()
        field.input.selectAll(nil)
        startPosition = editor.activeEnd(of: editor.selectedRange())
        if !wasVisible || field.value != previousQuery { search() }
    }

    func dismiss() {
        guard isVisible else { return }
        if contains(document.window.firstResponder) { document.focusContent() }
        bar.isHidden = true
        bar.removeFromSuperview()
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
        if retainedHighlightTimeout == nil {
            retainedHighlightTimeout = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
                guard let self else { return }
                retainedHighlightTimeout = nil
                document.resultDecorations.showOverlayMatches(in: "", ranges: [], selected: nil)
                showStatus(field.value.isEmpty ? "" : "Searching…")
            }
        }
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
        (responder as? NSView)?.isDescendant(of: bar) == true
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

    private func search(action: SearchAction? = nil, keepingHighlights: Bool = false) {
        cancelSearch(keepingHighlights: keepingHighlights)
        editPending = false
        pendingAction = action
        results = nil
        selected = nil
        if isVisible && !keepingHighlights {
            document.resultDecorations.showOverlayMatches(in: "", ranges: [], selected: nil)
            showStatus(field.value.isEmpty ? "" : "Searching…")
        }
        document.updateOccurrenceFindSettings()
        let query = query
        guard !query.text.isEmpty, document.hasTextDocument else {
            publish(.matches([]))
            return
        }
        let text = editor.string
        let scope = editor.focusRanges
        let worker = Task.detached(priority: .userInitiated) {
            FindSearch.match(query.text, in: text, options: query.options, ranges: scope)
        }
        self.worker = worker
        publication = Task { [weak self] in
            let outcome = await worker.value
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
            retainedHighlightTimeout?.cancel()
            retainedHighlightTimeout = nil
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
        showStatus(field.value.isEmpty ? "" : matches.isEmpty ? "No results" : detail, hasMatches: !matches.isEmpty)
        document.resultDecorations.showOverlayMatches(in: editor.string, ranges: matches,
                                                      selected: selected.map { matches[$0] })
    }

    private func showStatus(_ text: String, hasMatches: Bool = false) {
        count.stringValue = text
        previous.isEnabled = hasMatches
        next.isEnabled = hasMatches
    }

    private func button(_ symbol: String, _ label: String, _ action: Selector) -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: label)!,
                              target: self, action: action)
        button.bezelStyle = .accessoryBarAction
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

private final class BufferFindBar: NSVisualEffectView {
    private let row = NSStackView()
    private var compactWidths: [NSLayoutConstraint] = []

    func install(_ field: FindInput, actions: NSStackView) {
        material = .popover
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = true
        row.spacing = 4
        row.alignment = .top
        row.orientation = .horizontal
        row.addArrangedSubview(field)
        row.addArrangedSubview(actions)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        compactWidths = [field.widthAnchor.constraint(equalTo: row.widthAnchor),
                         actions.widthAnchor.constraint(equalTo: row.widthAnchor)]
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 5),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
        ])
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard newSize.width > 0 else { return }
        let orientation: NSUserInterfaceLayoutOrientation = newSize.width < 330 ? .vertical : .horizontal
        guard row.orientation != orientation else { return }
        row.orientation = orientation
        if orientation == .horizontal { NSLayoutConstraint.deactivate(compactWidths) }
        row.alignment = orientation == .horizontal ? .top : .leading
        if orientation == .vertical { NSLayoutConstraint.activate(compactWidths) }
    }
}
