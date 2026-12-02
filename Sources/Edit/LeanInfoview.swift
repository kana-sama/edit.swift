import AppKit

enum LeanInfoviewState: Equatable {
    case idle
    case status(String)
    case result(location: String, goals: [String]?, expectedType: String?, messages: [LeanMessage], line: Int)
}

/// All frames in one window follow the same editor and share one request for its proof state.
@MainActor
final class LeanInfoviewModel {
    var onVisibilityChange: (() -> Void)?
    var onRevealMessage: ((LeanMessage) -> Void)?
    private var views: [TerminalDock: [LeanInfoviewView]] = [:]
    private(set) var state: LeanInfoviewState = .idle
    private(set) var context = 0
    private(set) var locationsCurrent = false
    var isPresented: Bool { views.values.contains { !$0.isEmpty } }

    func present(_ newViews: [LeanInfoviewView], in dock: TerminalDock) {
        let wasPresented = isPresented
        let previous = views[dock] ?? []
        views[dock] = newViews
        for view in newViews where !previous.contains(view) { view.refresh() }
        if wasPresented != isPresented { onVisibilityChange?() }
    }

    func setLocationsCurrent(_ current: Bool) { locationsCurrent = current }

    func display(_ state: LeanInfoviewState) {
        if case .result = state { locationsCurrent = true } else { locationsCurrent = false }
        guard state != self.state else { return }
        self.state = state
        for group in views.values { for view in group { view.refresh() } }
    }

    func reset() {
        context += 1
        state = .idle
        locationsCurrent = false
        for group in views.values { for view in group { view.refresh() } }
    }
}

@MainActor
final class LeanInfoviewView: NSScrollView, NSTextViewDelegate {
    private let text = NSTextView()
    private weak var model: LeanInfoviewModel?
    private var displayed: LeanInfoviewState?
    private var context: Int?
    private var showsAllMessages = false
    private(set) var isPaused = false
    private(set) var revision = 0
    var previewLines: [String] { PanelSpacePreview.recentLines(in: text.string) }

    init(model: LeanInfoviewModel) {
        self.model = model
        super.init(frame: .zero)
        identifier = .init("Edit.Lean.Infoview")
        borderType = .noBorder
        hasVerticalScroller = true
        autohidesScrollers = true
        drawsBackground = false
        automaticallyAdjustsContentInsets = false
        text.identifier = .init("Edit.Lean.Infoview.Text")
        text.isEditable = false
        text.isSelectable = true
        text.drawsBackground = false
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.textContainer?.widthTracksTextView = true
        text.autoresizingMask = [.width]
        text.textContainerInset = NSSize(width: 7, height: 9)
        text.displaysLinkToolTips = false
        text.delegate = self
        text.setAccessibilityLabel("Lean Infoview")
        documentView = text
        refresh()
    }

    required init?(coder: NSCoder) { nil }

    func focus() { window?.makeFirstResponder(text) }

    var canPause: Bool {
        if case .result = displayed { return true }
        return false
    }

    @objc func togglePause() {
        guard canPause else { return }
        isPaused.toggle()
        if isPaused { render() }
        else {
            displayed = nil
            refresh()
        }
    }

    func refresh() {
        guard let model else { return }
        if context != model.context {
            context = model.context
            isPaused = false
            displayed = nil
        }
        guard !isPaused, displayed != model.state else { return }
        displayed = model.state
        render()
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard let url = link as? URL, url.scheme == "edit-lean",
              case let .result(_, _, _, messages, _) = displayed else { return true }
        if url.host == "messages" {
            showsAllMessages.toggle()
            render()
        } else if url.host == "message", let index = Int(url.lastPathComponent), messages.indices.contains(index),
                  let model, model.locationsCurrent, context == model.context, model.state == displayed {
            model.onRevealMessage?(messages[index])
        }
        return true
    }

    private func render() {
        guard let displayed else { return }
        let report = NSMutableAttributedString()
        let caption = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        let heading = NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        let code = NSFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        func append(_ string: String, _ font: NSFont, _ color: NSColor = .labelColor, link: URL? = nil) {
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            if let link { attributes[.link] = link }
            report.append(NSAttributedString(string: string, attributes: attributes))
        }
        func section(_ title: String) { append("\n\n" + title, heading) }
        switch displayed {
        case .idle:
            append("Open a Lean file to see its proof state.", caption, .secondaryLabelColor)
        case let .status(message):
            append(message, caption, .secondaryLabelColor)
        case let .result(location, goals, expectedType, messages, line):
            append(isPaused ? location + " (paused)" : location, caption, .secondaryLabelColor)
            if let goals {
                section("Tactic state")
                append("\n" + (goals.isEmpty ? "No goals" : goals.joined(separator: "\n\n")), code)
            }
            if let expectedType, !expectedType.isEmpty {
                section("Expected type")
                append("\n" + expectedType, code)
            }
            func appendMessage(at index: Int) {
                let message = messages[index]
                let position = message.range.start
                let severity = switch message.severity {
                case 1: "Error"
                case 2: "Warning"
                case 4: "Hint"
                default: "Info"
                }
                let label = "\(severity) · \(position.line + 1):\(position.character + 1)"
                append("\n" + label, caption, .linkColor, link: URL(string: "edit-lean://message/\(index)"))
                append("\n" + message.message, code)
            }
            let local = messages.indices.filter { messages[$0].covers(line: line) }
            if !local.isEmpty {
                section("Messages")
                for index in local { appendMessage(at: index) }
            } else if goals == nil && expectedType == nil {
                append("\n\nNo information at this position.", caption, .secondaryLabelColor)
            }
            append("\n\n", caption)
            let all = messages.indices.filter { !messages[$0].isSilent }
            let disclosure = showsAllMessages ? "▾ " : "▸ "
            append(disclosure + "All Messages (\(all.count))", heading, .linkColor, link: URL(string: "edit-lean://messages"))
            if showsAllMessages { for index in all { appendMessage(at: index) } }
        }
        text.textStorage?.setAttributedString(report)
        revision += 1
    }
}
