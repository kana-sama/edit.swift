import AppKit

@MainActor
final class EditorLanguageInteraction: NSObject {
    struct Hit {
        let offset: Int
        let word: NSRange
    }

    private struct LeanInputHint: Equatable {
        let range: NSRange
        let inputs: [String]
    }

    private enum HoverTarget: Equatable {
        case symbol(NSRange)
        case diagnostic(EditorDiagnosticHover, LeanInputHint?)
    }

    private static let hoverDelay: Duration = .milliseconds(300)
    private static let replacementDelay: Duration = .milliseconds(50)
    private static let symbolPreparation: Duration = .milliseconds(50)

    private weak var editor: EditorTextView?
    private var eventMonitor: Any?
    private var probeWord: NSRange?
    private var probeTask: Task<Void, Never>?
    private var hoverTarget: HoverTarget?
    private var hoverTask: Task<Void, Never>?
    private var diagnosticHoverX: CGFloat?
    private var popover: EditorHoverPopover?
    private var popoverTarget: HoverTarget?
    private var dismissTask: Task<Void, Never>?
    private var feedbackTask: Task<Void, Never>?

    private(set) var linkRange: NSRange?
    var hoverWindow: NSWindow? { popover?.window }
#if EDIT_AGENT_CHECKS
    var hoverPointerScreenXForCheck: CGFloat? { popover?.pointerScreenXForCheck }
#endif

    init(editor: EditorTextView) { self.editor = editor }

    func setEnabled(_ enabled: Bool) {
        if enabled, eventMonitor == nil {
            eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .leftMouseDown,
                                                                       .rightMouseDown, .otherMouseDown,
                                                                       .mouseMoved, .scrollWheel]) { [weak self] event in
                guard let self else { return event }
                return handle(event)
            }
            NotificationCenter.default.addObserver(self, selector: #selector(deactivate),
                                                   name: NSApplication.didResignActiveNotification, object: NSApp)
        } else if !enabled {
            stopMonitoring()
            invalidate()
        }
    }

    isolated deinit {
        stopMonitoring()
        popover?.close(restoreFocus: false)
        probeTask?.cancel()
        hoverTask?.cancel()
        dismissTask?.cancel()
        feedbackTask?.cancel()
    }

    private func stopMonitoring() {
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        eventMonitor = nil
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func deactivate() { invalidate(restoreFocus: false) }

    func invalidate(afterTextEdit: Bool = false, restoreFocus: Bool = true) {
        cancelProbe()
        setLink(nil, afterTextEdit: afterTextEdit)
        cancelHoverRequest()
        closePopover(restoreFocus: restoreFocus)
    }

    func keyWindowChanged() {
        Task { [weak self] in
            guard let self, editor?.window?.isKeyWindow != true, popover?.window.isKeyWindow != true else { return }
            invalidate(restoreFocus: false)
        }
    }

    // Tracking events can still reach a covered text view. A hit test inside the
    // document alone cannot tell which window owns the pointer.
    private func hoverWindows(in owner: NSWindow) -> (key: NSWindow?, underPointer: NSWindow?) {
#if EDIT_AGENT_CHECKS
        if !owner.isVisible { return editor?.hoverWindowsForCheck ?? (key: owner, underPointer: owner) }
#endif
        let number = NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0)
        return (NSApp.keyWindow, NSApp.window(withWindowNumber: number))
    }

    private func validateHoverPointer(allowPopover: Bool = false) -> Bool {
        guard let owner = editor?.window else { return false }
        let (key, front) = hoverWindows(in: owner)
        if let key, key === owner || key === popover?.window {
            if front === owner { return true }
            if let popover, front === popover.window {
                if !allowPopover { pointerEnteredPopover() }
                return allowPopover
            }
        }
        invalidate(restoreFocus: false)
        return false
    }

    func track(at location: NSPoint, modifiers: NSEvent.ModifierFlags) {
        guard let editor, editor.hasPointerHovers, !editor.isRenamingSymbol, validateHoverPointer() else { return }
        let target = hit(at: location)
        let input = leanInput(for: target)
        let commandLink = editor.languageInteractionEnabled && Self.isCommandLink(modifiers)
        if commandLink {
            updateProbe(for: target)
            updateHover(for: target, input: input)
            return
        }
        cancelProbe()
        setLink(nil)
        if editor.hasDiagnosticDecorations, let point = editorPoint(at: location), let diagnostic = editor.diagnosticHover(at: point) {
            updateDiagnosticHover(diagnostic, pointerX: point.x, input: input)
        } else {
            updateHover(for: target, input: input)
        }
    }

    func diagnosticsDidChange() {
        if case .diagnostic = hoverTarget { cancelHoverRequest() }
        if case .diagnostic = popoverTarget { closePopover(restoreFocus: true) }
    }
    func pointerExited() {
        cancelProbe()
        setLink(nil)
        if hoverTarget != popoverTarget { cancelHoverRequest() }
        scheduleDeparture()
    }

    func linkContains(_ point: NSPoint) -> Bool {
        guard let editor, let range = linkRange else { return false }
        return editor.highlightRects(for: [range]).contains { $0.contains(point) }
    }

    func followClick(_ down: NSEvent) -> Bool {
        guard let editor, editor.languageInteractionEnabled, let owner = editor.window,
              let follow = editor.languageFollowLink, down.clickCount == 1,
              Self.isCommandLink(down.modifierFlags), linkContains(editor.convert(down.locationInWindow, from: nil)),
              let pressed = hit(at: down.locationInWindow) else { return false }

        var release: NSEvent?
        owner.trackEvents(matching: [.leftMouseUp, .leftMouseDragged], timeout: .greatestFiniteMagnitude,
                          mode: .eventTracking) { event, stop in
            release = event
            stop.pointee = true
        }
        if let release, release.type == .leftMouseDragged {
            // AppKit receives the original mouse-down and this first dragged event for native selection.
            NSApp.postEvent(release, atStart: true)
            return false
        }
        guard let release, Self.isCommandLink(release.modifierFlags),
              let released = hit(at: release.locationInWindow), pressed.word == released.word else { return true }
        cancelHoverRequest()
        closePopover(restoreFocus: true)
        follow(pressed.offset, pressed.word)
        return true
    }

    func dismissHover() -> Bool {
        guard popover != nil || hoverTask != nil else { return false }
        cancelHoverRequest()
        closePopover(restoreFocus: true)
        return true
    }

    func showFeedback(_ message: String, at range: NSRange, duration: Duration) {
        cancelHoverRequest()
        closePopover(restoreFocus: true)
        let presentation = EditorHoverPresentation(text: message, isMarkdown: false)
        show(presentation, at: range, fallback: range)
        feedbackTask = Task { [weak self] in
            do { try await Task.sleep(for: duration) } catch { return }
            self?.closePopover(restoreFocus: true)
        }
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        guard let editor, editor.hasPointerHovers, let owner = editor.window else { return event }
        let inPanel = popover != nil && event.window === popover?.window
        guard inPanel || event.window === owner else {
            if popover != nil && [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type) {
                invalidate(restoreFocus: false)
            }
            return event
        }
        switch event.type {
        case .flagsChanged:
            if inPanel { pointerEnteredPopover() }
            else { track(at: owner.mouseLocationOutsideOfEventStream, modifiers: event.modifierFlags) }
        case .mouseMoved where inPanel:
            pointerEnteredPopover()
        case .keyDown:
            if event.keyCode == 53, dismissHover() { return nil }
            if !inPanel { invalidate() }
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            if !inPanel {
                cancelHoverRequest()
                closePopover(restoreFocus: false)
            }
        case .scrollWheel where !inPanel:
            invalidate()
        default:
            break
        }
        return event
    }

    private static func isCommandLink(_ modifiers: NSEvent.ModifierFlags) -> Bool {
        modifiers.intersection([.command, .control, .option, .shift]) == .command
    }

    private func editorPoint(at location: NSPoint) -> NSPoint? {
        guard let editor, let window = editor.window, !editor.hasMarkedText(), !editor.isHiddenOrHasHiddenAncestor,
              window.attachedSheet == nil, window.contentLayoutRect.contains(location) else { return nil }
        let point = editor.convert(location, from: nil)
        guard editor.visibleRect.contains(point), let content = window.contentView,
              let foreground = content.hitTest(content.superview?.convert(location, from: nil) ?? location),
              foreground === editor || foreground.isDescendant(of: editor) else { return nil }
        return point
    }

    func hit(at location: NSPoint) -> Hit? {
        guard let editor, let point = editorPoint(at: location), let source = editor.textStorage?.mutableString,
              source.length > 0 else { return nil }
        let offset = editor.characterIndexForInsertion(at: point)
        guard offset <= source.length else { return nil }
        let line = LineEditing.line(at: offset, in: source)
        let lower = max(line.start, offset - 512)
        let upper = min(line.contentEnd, offset + 512)
        guard lower < upper else { return nil }
        let target: Hit?
        if editor.syntaxLanguage == .lean {
            target = leanHit(at: point, near: offset, source: source, bounds: lower..<upper, editor: editor)
        } else {
            let slice = source.substring(with: NSRange(location: lower, length: upper - lower))
            var symbol: Hit?
            OccurrenceSearch.zigIdentifierPattern.enumerateMatches(in: slice, range: NSRange(location: 0, length: upper - lower)) { match, _, stop in
                guard let match else { return }
                let range = NSRange(location: lower + match.range.location, length: match.range.length)
                if range.location > offset { stop.pointee = true; return }
                if offset <= NSMaxRange(range), editor.highlightRects(for: [range]).contains(where: { $0.contains(point) }) {
                    let character = source.rangeOfComposedCharacterSequence(at: min(offset, NSMaxRange(range) - 1))
                    symbol = Hit(offset: character.location, word: range)
                    stop.pointee = true
                }
            }
            target = symbol
        }
        if let target, let focus = editor.focusRanges,
           !focus.contains(where: { NSIntersectionRange($0, target.word) == target.word }) { return nil }
        return target
    }

    private func leanHit(at point: NSPoint, near offset: Int, source: NSString, bounds: Range<Int>, editor: EditorTextView) -> Hit? {
        // An insertion index identifies the gap between glyphs. Check both sides
        // so the right half of an operator resolves to the same glyph as its left half.
        let character = [offset, offset - 1].lazy.filter { bounds.contains($0) }.map {
            source.rangeOfComposedCharacterSequence(at: $0)
        }.first { range in
            editor.highlightRects(for: [range]).contains { $0.contains(point) }
        }
        guard let character else { return nil }
        let glyph = source.substring(with: character)
        guard let first = glyph.first, !first.isWhitespace else { return nil }
        if let word = OccurrenceSearch.leanWord(at: character.location, in: source), NSLocationInRange(character.location, word),
           LeanIdentifier.identifier(in: source.substring(with: word)) != nil {
            return Hit(offset: character.location, word: word)
        }
        if !glyph.unicodeScalars.allSatisfy(LeanIdentifier.isContinuation) {
            return Hit(offset: character.location, word: character)
        }
        // VS Code-style word selection can group an identifier and adjacent notation.
        // Use the actual identifier run for the probe so moving from R to ⋆ probes again.
        var start = character.location
        var end = character.upperBound
        while start > bounds.lowerBound {
            let previous = source.rangeOfComposedCharacterSequence(at: start - 1)
            guard source.substring(with: previous).unicodeScalars.allSatisfy(LeanIdentifier.isContinuation) else { break }
            start = previous.location
        }
        while end < bounds.upperBound {
            let next = source.rangeOfComposedCharacterSequence(at: end)
            guard source.substring(with: next).unicodeScalars.allSatisfy(LeanIdentifier.isContinuation) else { break }
            end = next.upperBound
        }
        return Hit(offset: character.location, word: NSRange(location: start, length: end - start))
    }

    private func updateProbe(for target: Hit?) {
        guard let target, let probe = editor?.languageProbe else {
            cancelProbe()
            setLink(nil)
            return
        }
        guard probeWord != target.word else { return }
        cancelProbe()
        setLink(nil)
        probeWord = target.word
        probeTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let range = await probe(target.offset, target.word)
            guard !Task.isCancelled, let self, probeWord == target.word, validateHoverPointer() else { return }
            probeTask = nil
            if let range, let size = editor?.textStorage?.length, range.location <= size,
               range.length > 0, range.length <= size - range.location, NSLocationInRange(target.offset, range) {
                setLink(range)
            }
        }
    }

    private func cancelProbe() {
        probeTask?.cancel()
        probeTask = nil
        probeWord = nil
    }

    private func setLink(_ range: NSRange?, afterTextEdit: Bool = false) {
        guard range != linkRange, let editor else { return }
        linkRange = range
        if afterTextEdit {
            // Do not begin an attribute transaction from TextStorage's editing callback.
            Task { [weak editor] in
                editor?.syntaxHighlighting?.refreshColors()
                editor?.refreshTextForeground(redraw: true)
            }
        } else {
            editor.syntaxHighlighting?.refreshColors()
            editor.refreshTextForeground(redraw: true)
        }
        if let window = editor.window { (NSApp as? EditApplication)?.updatePointerCursor(in: window) }
    }

    private func leanInput(for target: Hit?) -> LeanInputHint? {
        guard let target, editor?.syntaxLanguage == .lean, let source = editor?.textStorage?.mutableString else { return nil }
        let range = source.rangeOfComposedCharacterSequence(at: target.offset)
        let glyph = source.substring(with: range)
        guard glyph.unicodeScalars.contains(where: { !$0.isASCII }), let inputs = LeanAbbreviations.inputsBySymbol[glyph] else { return nil }
        return LeanInputHint(range: range, inputs: inputs)
    }

    private func updateHover(for target: Hit?, input: LeanInputHint?) {
        let request = editor?.languageInteractionEnabled == true ? editor?.languageHover : nil
        let local = target.flatMap { editor?.brewfile?.documentation(at: $0.word) }
        guard let target, request != nil || input != nil || local != nil else {
            cancelHoverRequest()
            scheduleDeparture()
            return
        }
        let anchor = input?.range ?? target.word
        let key = HoverTarget.symbol(anchor)
        guard beginHover(key) else { return }
        // Request the replacement while the previous card still has its original departure deadline.
        let requestDelay = popoverTarget == nil ? Self.hoverDelay : Self.replacementDelay
        let presentAfter = ContinuousClock.now + requestDelay + Self.symbolPreparation
        hoverTask = Task { [weak self] in
            do { try await Task.sleep(for: requestDelay) } catch { return }
            guard self?.validateHoverPointer() == true else { return }
            let reply = await request?(target.offset, target.word) { [weak self] primary in
                await self?.displaySymbolHover(primary, input: input, key: key, anchor: anchor, word: target.word)
            }
            do { try await ContinuousClock().sleep(until: presentAfter) } catch { return }
            guard !Task.isCancelled, let self, hoverTarget == key else { return }
            await displaySymbolHover(local ?? reply, input: input, key: key, anchor: anchor, word: target.word)
            guard !Task.isCancelled, hoverTarget == key else { return }
            hoverTask = nil
        }
    }

    private func displaySymbolHover(_ reply: EditorLanguageHover?, input: LeanInputHint?, key: HoverTarget,
                                    anchor: NSRange, word: NSRange) async {
        guard !Task.isCancelled, hoverTarget == key else { return }
        let response = reply.flatMap { $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        guard input != nil || response != nil else { return }
        let parse = Task.detached(priority: .userInitiated) { () -> EditorHoverPresentation? in
            if let input {
                let documentation = response.map { EditorHoverContent(text: $0.text, isMarkdown: $0.isMarkdown) }
                return .structured(EditorHoverContent.leanHoverSections(inputs: input.inputs, documentation: documentation))
            }
            return response?.presentation
        }
        let content = await withTaskCancellationHandler { await parse.value } onCancel: { parse.cancel() }
        guard !Task.isCancelled, hoverTarget == key, let content else { return }

        if popoverTarget == key, let popover {
            while popover.isSelecting {
                do { try await Task.sleep(for: .milliseconds(30)) } catch { return }
                guard hoverTarget == key, self.popover === popover else { return }
            }
            guard validateHoverPointer(allowPopover: true) else { return }
            popover.update(content)
            return
        }
        guard validateHoverPointer() else { return }
        show(content, at: input?.range ?? response?.range ?? word, fallback: anchor)
    }

    private func updateDiagnosticHover(_ diagnostic: EditorDiagnosticHover, pointerX: CGFloat, input: LeanInputHint?) {
        let key = HoverTarget.diagnostic(diagnostic, input)
        if hoverTarget == key, hoverTask != nil {
            diagnosticHoverX = pointerX
            return
        }
        guard beginHover(key) else { return }
        diagnosticHoverX = pointerX
        let delay = popoverTarget == nil ? Self.hoverDelay : Self.replacementDelay
        hoverTask = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, hoverTarget == key, let x = diagnosticHoverX, validateHoverPointer() else { return }
            hoverTask = nil
            diagnosticHoverX = nil
            let hint = input.map { EditorHoverContent(leanInputs: $0.inputs) }
            show(.diagnostics(diagnostic.entries, leanInput: hint),
                 at: diagnostic.anchor, pointerX: x)
        }
    }

    private func beginHover(_ target: HoverTarget) -> Bool {
        if popoverTarget == target {
            if hoverTarget != target { cancelHoverRequest() }
            dismissTask?.cancel()
            dismissTask = nil
            return false
        }
        guard hoverTarget != target else { return false }
        cancelHoverRequest()
        scheduleDeparture()
        hoverTarget = target
        return true
    }

    private func cancelHoverRequest() {
        hoverTask?.cancel()
        hoverTask = nil
        hoverTarget = nil
        diagnosticHoverX = nil
    }

    private func closePopover(restoreFocus: Bool) {
        dismissTask?.cancel()
        dismissTask = nil
        feedbackTask?.cancel()
        feedbackTask = nil
        let previous = popover
        popover = nil
        popoverTarget = nil
        if let previous {
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: previous.window)
            previous.close(restoreFocus: restoreFocus)
        }
    }

    private func pointerEnteredPopover() {
        cancelProbe()
        setLink(nil)
        if hoverTarget != popoverTarget { cancelHoverRequest() }
        dismissTask?.cancel()
        dismissTask = nil
    }

    private func scheduleDeparture() {
        guard let popover, dismissTask == nil else { return }
        dismissTask = Task { [weak self] in
            do { try await Task.sleep(for: Self.hoverDelay) } catch { return }
            guard let self, self.popover === popover else { return }
            dismissTask = nil
            guard validateHoverPointer(), !popover.isSelecting else { return }
            // A server range can cover more than one token. A different target still expires the old card.
            if hoverTarget == nil || hoverTarget == popoverTarget {
                let point = NSEvent.mouseLocation
                guard !popover.anchor.contains(point), !popover.frame.contains(point) else { return }
                cancelHoverRequest()
            }
            closePopover(restoreFocus: true)
        }
    }

    private func show(_ presentation: EditorHoverPresentation, at range: NSRange, fallback: NSRange) {
        guard let editor else { return }
        let original = editor.highlightRects(for: [fallback]).first
        let preferred = editor.highlightRects(for: [range]).first { rect in
            original.map { $0.intersects(rect) } ?? true
        }
        guard let rect = preferred ?? original else { return }
        show(presentation, at: rect, symbol: fallback)
    }

    private func show(_ presentation: EditorHoverPresentation, at rect: NSRect, symbol: NSRange? = nil,
                      pointerX: CGFloat? = nil) {
        guard let editor, let window = editor.window else { return }
        let windowRect = editor.convert(rect.intersection(editor.visibleRect), to: nil)
        let anchor = window.convertToScreen(windowRect.intersection(window.contentLayoutRect))
        let screenX = pointerX.map { x in
            window.convertPoint(toScreen: editor.convert(NSPoint(x: x, y: rect.midY), to: nil)).x
        }
        guard let next = EditorHoverPopover(
            owner: window, appearance: editor.effectiveAppearance, anchor: anchor, presentation: presentation, pointerX: screenX,
            replacing: popover,
            onNavigate: { [weak self] location in
                guard let self, let symbol, popoverTarget == .symbol(symbol),
                      let follow = self.editor?.languageFollowHoverLink else { return }
                _ = dismissHover()
                follow(location, symbol)
            },
            onEnter: { [weak self] in self?.pointerEnteredPopover() },
            onExit: { [weak self] in self?.scheduleDeparture() }
        ) else { return }
        if popover == nil {
            NotificationCenter.default.addObserver(self, selector: #selector(popoverResignedKey),
                                                   name: NSWindow.didResignKeyNotification, object: next.window)
        }
        dismissTask?.cancel()
        dismissTask = nil
        feedbackTask?.cancel()
        feedbackTask = nil
        popover = next
        popoverTarget = hoverTarget
    }

    @objc private func popoverResignedKey() { keyWindowChanged() }
}
