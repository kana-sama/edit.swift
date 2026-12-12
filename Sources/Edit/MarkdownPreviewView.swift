import AppKit
import WebKit

@MainActor
final class MarkdownPreviewZoom {
    private static let key = "MarkdownPreviewZoomPercent"
    private let defaults: UserDefaults?
    private let pages = NSHashTable<WKWebView>.weakObjects()
    let range = 50...300
    private(set) var percent: Int

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        let saved = defaults?.integer(forKey: Self.key) ?? 0
        percent = range.contains(saved) ? saved : 100
    }

    func apply(to page: WKWebView) {
        pages.add(page)
        page.pageZoom = CGFloat(percent) / 100
    }

    func setPercent(_ value: Int) {
        let next = min(range.upperBound, max(range.lowerBound, value))
        guard next != percent else { return }
        percent = next
        defaults?.set(next, forKey: Self.key)
        for page in pages.allObjects { page.pageZoom = CGFloat(next) / 100 }
    }
}

@MainActor
final class MarkdownPreviewView: NSView, WKNavigationDelegate, NSSearchFieldDelegate, NSMenuItemValidation {
    private static let codeFontsCSS = [
        (MonospaceFont.regular, 400, "normal"),
        (.bold, 700, "normal"),
        (.italic, 400, "italic"),
        (.boldItalic, 700, "italic"),
    ].compactMap { face, weight, style -> String? in
        guard let url = face.fileURL, let data = try? Data(contentsOf: url) else { return nil }
        return """
            @font-face { font-family: "Monaspace Neon"; font-weight: \(weight); font-style: \(style);
                src: url("data:font/otf;base64,\(data.base64EncodedString())") format("opentype"); }
            """
    }.joined(separator: "\n")

    private final class Bridge: NSObject, WKScriptMessageHandler {
        weak var view: MarkdownPreviewView?
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            view?.receive(message)
        }
    }

    private let webView: WKWebView
    private let zoom: MarkdownPreviewZoom
    private let searchField = NSSearchField()
    private let searchEditor = InputFieldEditor.make()
    private var searchOpening = 0
    private let bridge = Bridge()
    private var isReady = false
    private var pending: (() -> Void)?
    private var revision = 0
    private var hasMath = false
    private var hasDiagrams = false
    private var presentationFailed = false
    private(set) var hasCurrentDocument = false
    private(set) var presentedReading: MarkdownViewState.Reading?
    private(set) var presentedFragment: (target: String, found: Bool)?

    private(set) var isScrolled = false
    var onScrollEdge: ((Bool) -> Void)?
    var onState: ((MarkdownViewState.Reading) -> Void)?
    var onLink: ((String) -> Void)?
    var onTask: ((Int, Bool) -> Void)?
    var onImage: ((Int, Bool) -> Void)?
    var onFragment: ((String, Bool) -> Void)?

    var responder: NSView { webView }

    init(zoom: MarkdownPreviewZoom) {
        self.zoom = zoom
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.add(bridge, name: "markdown")
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init(frame: .zero)
        bridge.view = self
        webView.navigationDelegate = self
        zoom.apply(to: webView)
        webView.setAccessibilityLabel("Markdown preview")
        webView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(webView)

        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.placeholderString = "Find in Preview"
        searchField.cell?.allowsUndo = true
        searchField.sendsSearchStringImmediately = true
        searchField.delegate = self
        searchField.isHidden = true
        addSubview(searchField)

        NSLayoutConstraint.activate([
            // Let the page scroll beneath the header.
            webView.topAnchor.constraint(equalTo: topAnchor),
            webView.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor),
            searchField.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 8),
            searchField.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -12),
            searchField.widthAnchor.constraint(equalToConstant: 220),
        ])
        let css = SyntaxColor.allCases.map { token in
            let (dark, light) = token.appearanceRGB
            return ".syntax-\(token) { color: light-dark(\(String(format: "#%06x", light)), \(String(format: "#%06x", dark))); }"
        }.joined(separator: "\n")
        let html = (try? MarkdownAssets.text("preview.html")
            .replacingOccurrences(of: "/* Code fonts */", with: Self.codeFontsCSS)
            .replacingOccurrences(of: "/* Code colors */", with: css))
            ?? "<p>Markdown Preview is unavailable.</p>"
        webView.loadHTMLString(html, baseURL: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        // WebKit cannot infer the overlap from a transparent window frame.
        let top = safeAreaInsets.top
        if webView.obscuredContentInsets.top != top { webView.obscuredContentInsets.top = top }
    }

    @objc func increaseTextSize(_ sender: Any?) { zoom.setPercent(zoom.percent + 10) }
    @objc func decreaseTextSize(_ sender: Any?) { zoom.setPercent(zoom.percent - 10) }
    @objc func resetTextSize(_ sender: Any?) { zoom.setPercent(100) }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(increaseTextSize(_:)): zoom.percent < zoom.range.upperBound
        case #selector(decreaseTextSize(_:)): zoom.percent > zoom.range.lowerBound
        case #selector(resetTextSize(_:)): zoom.percent != 100
        default: true
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if containsResponder(window?.firstResponder), event.charactersIgnoringModifiers == "+",
           TerminalShortcuts.zoom(event) == .increase {
            increaseTextSize(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    func containsResponder(_ responder: NSResponder?) -> Bool {
        if responder === searchField.currentEditor() && responder != nil { return true }
        guard let view = responder as? NSView else { return false }
        return view === self || view.isDescendant(of: self)
    }

    func dismissFind() -> Bool {
        guard !searchField.isHidden else { return false }
        searchOpening += 1
        searchField.isHidden = true
        window?.makeFirstResponder(webView)
        return true
    }

    var isFinding: Bool { !searchField.isHidden && searchField.currentEditor() != nil }

    func fieldEditor(for client: Any?) -> NSTextView? {
        (client as? NSSearchField) === searchField ? searchEditor : nil
    }

    func showFind() {
        let seedsQuery = containsResponder(window?.firstResponder) && !isFinding
        searchOpening += 1
        let opening = searchOpening
        if seedsQuery {
            let revision = revision
            webView.evaluateJavaScript("window.getSelection()?.toString() ?? ''") { [weak self] value, error in
                guard let self, error == nil, opening == searchOpening, revision == self.revision, isFinding,
                      let selected = value as? String, !selected.isEmpty else { return }
                let query = selected.components(separatedBy: .newlines).joined(separator: " ")
                searchEditor.replaceAllTextUndoably(with: query)
                searchEditor.selectAll(nil)
            }
        }
        searchField.isHidden = false
        window?.makeFirstResponder(searchField)
        searchEditor.breakUndoCoalescing()
        searchField.selectText(nil)
    }

    func find(backward: Bool = false) {
        guard !searchField.stringValue.isEmpty else { return }
        let configuration = WKFindConfiguration()
        configuration.backwards = backward
        configuration.wraps = true
        webView.find(searchField.stringValue, configuration: configuration) { _ in }
    }

    func controlTextDidChange(_ notification: Notification) {
        searchOpening += 1
        find()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.cancelOperation(_:)): return dismissFind()
        case #selector(NSResponder.insertNewline(_:)): find(); return true
        default: return false
        }
    }

    func show(html: String, highlighted: [String], reading: MarkdownViewState.Reading, writable: Bool,
              fragment: String?, staged: Bool = false) {
        revision += 1
        hasCurrentDocument = false
        presentedReading = nil
        presentedFragment = nil
        let token = revision
        let arguments: [String: Any] = ["html": html, "highlighted": highlighted, "state": reading.arguments,
                                        "writable": writable, "token": token, "fragment": fragment ?? "", "staged": staged]
        let show = { [weak self] in
            guard let self else { return }
            Task {
                if html.contains("data-math"), !hasMath {
                    hasMath = await install("math.js")
                    if hasMath, let css = try? MarkdownAssets.text("math.css") {
                        _ = try? await webView.callAsyncJavaScript(
                            "const style = document.createElement('style'); style.textContent = css; document.head.append(style);",
                            arguments: ["css": css], in: nil, contentWorld: .page
                        )
                    }
                }
                guard revision == token else { return }
                if html.contains("data-mermaid"), !hasDiagrams { hasDiagrams = await install("diagrams.js") }
                guard revision == token else { return }
                let shown = try? await webView.callAsyncJavaScript("return await EditPreview.show(payload)", arguments: ["payload": arguments],
                                                                  in: nil, contentWorld: .page)
                guard revision == token else { return }
                if let result = shown as? [String: Any], let reading = decodeReading(result["state"]) {
                    presentedReading = reading
                    hasCurrentDocument = true
                    if let fragment, let found = result["fragmentFound"] as? Bool { presentedFragment = (fragment, found) }
                } else {
                    presentationFailed = true
                }
            }
        }
        if isReady { show() } else { pending = show }
    }

    func waitForPreparedFrame(while isCurrent: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !hasCurrentDocument {
            guard isCurrent(), !Task.isCancelled else { throw CancellationError() }
            guard !presentationFailed, ContinuousClock.now < deadline else { throw CocoaError(.fileReadCorruptFile) }
            try await Task.sleep(for: .milliseconds(16))
        }
        // A DOM update can complete before WebKit has drawn the new document.
        let configuration = WKSnapshotConfiguration()
        configuration.afterScreenUpdates = true
        _ = try await webView.takeSnapshot(configuration: configuration)
        guard isCurrent(), !Task.isCancelled else { throw CancellationError() }
    }

    func activatePreparedFrame() {
        webView.evaluateJavaScript("EditPreview.activate()", completionHandler: nil)
    }

    private func install(_ asset: String) async -> Bool {
        guard let source = try? MarkdownAssets.text(asset) else { return false }
        do { _ = try await webView.evaluateJavaScript(source); return true }
        catch { return false }
    }

    func jump(to fragment: String) async -> Bool {
        let result = try? await webView.callAsyncJavaScript("return EditPreview.jump(fragment)",
            arguments: ["fragment": fragment], in: nil, contentWorld: .page)
        guard let reading = decodeReading(result) else { return false }
        onState?(reading)
        return true
    }

    func restore(_ reading: MarkdownViewState.Reading) {
        webView.callAsyncJavaScript("EditPreview.restore(state)", arguments: ["state": reading.arguments],
                                    in: nil, in: .page, completionHandler: nil)
    }

    func showImage(_ index: Int, url: String?, remote: Bool) {
        webView.callAsyncJavaScript("EditPreview.image(index, url, remote)",
            arguments: ["index": index, "url": url ?? "", "remote": remote], in: nil, in: .page, completionHandler: nil)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isReady = true
        pending?()
        pending = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        presentationFailed = true
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        presentationFailed = true
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        navigationAction.request.url?.absoluteString == "about:blank" && !isReady ? .allow : .cancel
    }

    private func receive(_ message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let values = message.body as? [String: Any],
              values["revision"] as? Int == revision, let kind = values["kind"] as? String else { return }
        switch kind {
        case "edge":
            isScrolled = values["scrolled"] as? Bool ?? false
            onScrollEdge?(isScrolled)
        case "state":
            if let reading = decodeReading(values["state"]) { onState?(reading) }
        case "link":
            if let target = values["target"] as? String { onLink?(target) }
        case "task":
            if let offset = values["offset"] as? Int, let checked = values["checked"] as? Bool { onTask?(offset, checked) }
        case "image":
            if let index = values["index"] as? Int { onImage?(index, values["activate"] as? Bool ?? false) }
        case "fragment":
            if let target = values["target"] as? String, let found = values["found"] as? Bool { onFragment?(target, found) }
        default: break
        }
    }

    private func decodeReading(_ value: Any?) -> MarkdownViewState.Reading? {
        guard let value = value as? [String: Any], let bytes = try? JSONSerialization.data(withJSONObject: value) else { return nil }
        return try? JSONDecoder().decode(MarkdownViewState.Reading.self, from: bytes)
    }

    #if EDIT_AGENT_CHECKS
    var topContentInsetForCheck: CGFloat { webView.obscuredContentInsets.top }

    func evaluateForCheck(_ script: String) async throws -> Any? { try await webView.evaluateJavaScript(script) }

    func captureForCheck(to destination: String) async throws {
        let image = try await webView.takeSnapshot(configuration: nil)
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: URL(fileURLWithPath: destination))
    }
    #endif
}
