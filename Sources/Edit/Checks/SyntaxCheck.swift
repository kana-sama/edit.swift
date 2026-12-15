import AppKit

@MainActor
enum SyntaxCheck {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func run(in app: Edit, capture: ((NSView, String) throws -> Void)? = nil) async throws {
        // These pixel checks exercise Tree-sitter even when a server handles loose Swift files.
        let wasEnabled = app.workspaceHighlighting.isEnabled(.lsp, in: nil)
        app.workspaceHighlighting.setEnabled(false, for: .lsp, in: nil)
        defer { app.workspaceHighlighting.setEnabled(wasEnabled, for: .lsp, in: nil) }

        try checkKeywordGeometry(in: app)
        try checkKeywordUpdates(in: app)
        try await checkTyping(in: app, expiresForegroundParse: false, capture: capture)
        try await checkTyping(in: app, expiresForegroundParse: true)
        try await checkUnclosedRubyString(in: app)
        try await checkParagraphRelayoutAfterNavigation(in: app)
        try await checkFirstDraw(in: app, appearance: .aqua)
        try await checkFirstDraw(in: app, appearance: .darkAqua)
        try await checkSwiftDrawing(in: app, requiresFirstFrame: true)
        try await checkSwiftDrawing(in: app, requiresFirstFrame: false)
        try await checkModeRepaint(in: app)
        try await checkSharedAnalysis()
        try checkLeanDelimiters(in: app)
        try await Task.detached { try checkGrammars() }.value
        let document = app.makeDocument()
        defer { document.window.close() }
        let editor = document.editor
        let input = "fn main() { let café = \"🦜\"; }"
        editor.string = input
        editor.setSelectedRange(NSRange(location: 4, length: 2))
        editor.didChangeText()
        document.setSyntaxLanguage(.rust)
        guard document.manualSyntaxLanguage == .rust,
              document.sessionDocument().syntaxLanguage == SyntaxLanguage.rust.rawValue,
              editor.string == input, editor.selectedRange() == NSRange(location: 4, length: 2),
              let manager = editor.textLayoutManager else {
            throw Failure("Changing syntax mode modified the document or selection.")
        }
        let token = (input as NSString).range(of: "main")
        try await waitForColor(at: token, in: manager)
        try checkKeywordWeight(in: editor, manager: manager, keyword: "fn", identifier: "main", bold: true)
        try await checkScrolling(document: document, manager: manager, language: .rust)
        try await checkScrolling(document: document, manager: manager, language: .zig)
        try await checkScrolling(document: document, manager: manager, language: .markdown)
        editor.string = input
        document.setSyntaxLanguage(.plainText)
        try checkKeywordWeight(in: editor, manager: manager, keyword: "fn", identifier: "main", bold: false)
        var coloredAfterReset = false
        manager.enumerateRenderingAttributes(from: manager.documentRange.location, reverse: false) { _, attributes, _ in
            coloredAfterReset = coloredAfterReset || attributes[.foregroundColor] is NSColor
            return true
        }
        guard !coloredAfterReset else { throw Failure("Plain Text left syntax attributes on the document.") }
        let record = document.sessionDocument()
        document.setSyntaxLanguage(nil)
        document.restoreDraft(record, text: input)
        guard document.resolvedSyntaxLanguage == .plainText, document.manualSyntaxLanguage == .plainText else {
            throw Failure("Session restoration lost the manual Plain Text mode.")
        }
    }

    private static func checkKeywordWeight(in editor: EditorTextView, manager: NSTextLayoutManager,
                                           keyword: String, identifier: String, bold: Bool) throws {
        manager.ensureLayout(for: manager.documentRange)
        let start = manager.documentRange.location
        guard let fragment = manager.textLayoutFragment(for: start), let line = fragment.textLineFragments.first else {
            throw Failure("Could not lay out the keyword fixture.")
        }
        let text = line.attributedString
        let keywordOffset = (text.string as NSString).range(of: keyword).location
        let identifierOffset = (text.string as NSString).range(of: identifier).location
        guard keywordOffset != NSNotFound, identifierOffset != NSNotFound,
              (text.attribute(.font, at: keywordOffset, effectiveRange: nil) as? NSFont)?.fontName ==
                  (bold ? "MonaspaceNeon-Bold" : "MonaspaceNeon-Regular"),
              (text.attribute(.font, at: identifierOffset, effectiveRange: nil) as? NSFont)?.fontName == "MonaspaceNeon-Regular",
              (editor.textStorage?.attribute(.font, at: keywordOffset, effectiveRange: nil) as? NSFont)?.fontName ==
                  "MonaspaceNeon-Regular" else {
            throw Failure("Expected the keyword weight to change in the layout while the identifier and backing text stay regular.")
        }
    }

    private static func checkKeywordGeometry(in app: Edit) throws {
        let document = app.makeDocument()
        defer { document.window.close() }
        let editor = document.editor
        document.window.setContentSize(NSSize(width: 320, height: 300))
        document.window.layoutIfNeeded()
        let source = "\tstruct данные := cafe\u{301} a\u{20e3} 漢字 🙂 -> return\n"
        editor.string = source
        document.setSyntaxLanguage(.odin)
        guard let highlighting = editor.syntaxHighlighting, let manager = editor.textLayoutManager else {
            throw Failure("Set up the native keyword geometry fixture.")
        }
        let length = source.utf16.count
        let allBold = SyntaxSpan(start: 0, end: length, color: .keyword, isKeyword: true)
        let firstKeyword = (source as NSString).range(of: "struct")
        let secondKeyword = (source as NSString).range(of: "return")
        let mixed = [firstKeyword, secondKeyword].map {
            SyntaxSpan(start: $0.location, end: $0.upperBound, color: .keyword, isKeyword: true)
        }
        let fallback = (source as NSString).range(of: "a\u{20e3}")
        for wraps in [false, true] {
            editor.setWordWrap(wraps)
            func apply(_ spans: [SyntaxSpan]) throws -> [NSTextLineFragment] {
                highlighting.install(.init(language: .odin, analysis: .init(spans: spans, brackets: .empty),
                                           coversDocument: true))
                manager.ensureLayout(for: manager.documentRange)
                guard let lines = manager.textLayoutFragment(for: manager.documentRange.location)?.textLineFragments,
                      !lines.isEmpty else { throw Failure("Lay out the keyword geometry fixture.") }
                return lines
            }
            let regular = try apply([])
            if wraps && regular.filter({ $0.characterRange.length > 0 }).count < 2 {
                throw Failure("Exercise an actual wrap boundary in the keyword geometry fixture.")
            }
            let regularRightEdge = manager.usageBoundsForTextContainer.maxX
            for spans in [mixed, [allBold]] {
                let styled = try apply(spans)
                guard styled.count == regular.count,
                      abs(manager.usageBoundsForTextContainer.maxX - regularRightEdge) < 0.01,
                      let first = styled.first,
                      (first.attributedString.attribute(.font, at: firstKeyword.location, effectiveRange: nil) as? NSFont)?.fontName
                          == editor.sourceFaces.bold.fontName else {
                    throw Failure("Keep the document width and the wrapped rows while applying the bold face.")
                }
                for (before, after) in zip(regular, styled) {
                    let a = before.typographicBounds, b = after.typographicBounds
                    guard before.characterRange == after.characterRange,
                          abs(a.minX - b.minX) < 0.01, abs(a.width - b.width) < 0.01,
                          abs(a.minY - b.minY) < 0.01, abs(a.height - b.height) < 0.01 else {
                        throw Failure("Keep each native line in the same column and row when its weight changes.")
                    }
                    for offset in before.characterRange.location..<before.characterRange.upperBound {
                        let a = before.locationForCharacter(at: offset)
                        let b = after.locationForCharacter(at: offset)
                        guard abs(a.x - b.x) < 0.01, abs(a.y - b.y) < 0.01 else {
                            throw Failure("Keep the native caret geometry at source offset \(offset) when its weight changes.")
                        }
                    }
                }
                let fallbackFont = styled.first { NSLocationInRange(fallback.location, $0.characterRange) }?
                    .attributedString.attribute(.font, at: fallback.location, effectiveRange: nil) as? NSFont
                guard fallbackFont?.fontName == editor.sourceFaces.regular.fontName else {
                    throw Failure("Keep the original font for a composed character that needs fallback.")
                }
            }
        }
    }

    private static func checkKeywordUpdates(in app: Edit) throws {
        let document = app.makeDocument()
        defer { document.window.close() }
        let editor = document.editor
        let source = "struct Before {}\nordinary context\nstruct After {}\n"
        editor.string = source
        document.setSyntaxLanguage(.odin)
        guard let highlighting = editor.syntaxHighlighting, let manager = editor.textLayoutManager else {
            throw Failure("Set up native layout for keyword updates.")
        }
        let text = source as NSString
        let keywords = [text.range(of: "struct"), text.range(of: "struct", options: .backwards)].map {
            SyntaxSpan(start: $0.location, end: $0.upperBound, color: .keyword, isKeyword: true)
        }
        func fragment(at offset: Int) throws -> NSTextLayoutFragment {
            guard let location = manager.location(manager.documentRange.location, offsetBy: offset),
                  let fragment = manager.textLayoutFragment(for: location) else {
                throw Failure("Find the native paragraph at offset \(offset).")
            }
            return fragment
        }
        highlighting.install(.init(language: .odin, analysis: .empty, coversDocument: true))
        manager.ensureLayout(for: manager.documentRange)
        let context = try fragment(at: text.range(of: "ordinary").location)
        highlighting.install(.init(language: .odin, analysis: .init(spans: keywords, brackets: .empty), coversDocument: true))
        manager.ensureLayout(for: manager.documentRange)
        guard try fragment(at: text.range(of: "ordinary").location) === context else {
            throw Failure("Reuse the unchanged paragraph between distant keyword weight changes.")
        }

        let later = text.lineRange(for: keywords[1].range)
        highlighting.install(.init(language: .odin, analysis: .init(spans: [keywords[1]], brackets: .empty),
                                   coversDocument: false, coveredRange: later))
        highlighting.displaySemanticForCheck([])
        manager.ensureLayout(for: manager.documentRange)
        try checkKeywordWeight(in: editor, manager: manager, keyword: "struct", identifier: "Before", bold: true)
    }

    private static func checkTyping(in app: Edit, expiresForegroundParse: Bool,
                                    capture: ((NSView, String) throws -> Void)? = nil) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        struct Fixture {
            let filename: String
            let language: SyntaxLanguage
            let prefix: String
            let initial: String
            let suffix: String
            let typed: [String]
            let color: SyntaxColor
            let comment: (marker: String, beforeToken: Int)?
            var colorsOpeningDelimiter = false
            var backspaceColor: SyntaxColor? = nil
            var typingOffset: Int? = nil
            var nearbyToken: (spelling: String, color: SyntaxColor)? = nil
            var appendCode: String? = nil
            var bold = false
            var outdent: String? = nil
        }
        var fixtures = [
            Fixture(filename: "Count.json", language: .json, prefix: "{\n  \"count\": ", initial: "42",
                    suffix: "\n}\n", typed: ["3"], color: .number, comment: nil),
            Fixture(filename: "Function.c", language: .c, prefix: "    int ", initial: "read",
                    suffix: "(void) { return 42; }\n", typed: ["V", "2"], color: .function, comment: ("// ", 4),
                    outdent: "    "),
            Fixture(filename: "Class.cpp", language: .cpp, prefix: "namespace shapes { class ", initial: "Circle",
                    suffix: " {}; }\n", typed: ["3", "D"], color: .type, comment: nil),
            Fixture(filename: "Keys.clj", language: .clojure, prefix: "{", initial: ":item",
                    suffix: " 42}\n", typed: ["-", "s"], color: .keyword, comment: ("; ", 1)),
            Fixture(filename: "Style.css", language: .css, prefix: ".card { ", initial: "border",
                    suffix: ": none; }\n", typed: ["-", "x"], color: .property, comment: nil),
            Fixture(filename: "Function.erl", language: .erlang, prefix: "", initial: "greet",
                    suffix: "() -> ok.\n", typed: ["_", "x"], color: .function, comment: ("% ", 0)),
            Fixture(filename: "Function.go", language: .go, prefix: "package shapes\nfunc ", initial: "area",
                    suffix: "() int { return 1 }\n", typed: ["2", "D"], color: .function, comment: ("// ", 5)),
            Fixture(filename: "Script.html", language: .html, prefix: "<script>\nfunction ", initial: "render",
                    suffix: "() {}\n</script>\n", typed: ["$", "x"], color: .function, comment: ("// ", 9)),
            Fixture(filename: "Style.html", language: .html, prefix: "<style>\n.card { ", initial: "border",
                    suffix: ": none; }\n</style>\n", typed: ["-", "x"], color: .property, comment: nil),
            Fixture(filename: "Attribute.html", language: .html, prefix: "<section ", initial: "data",
                    suffix: "=\"item\"></section>\n", typed: ["-", "x"], color: .attribute, comment: nil),
            Fixture(filename: "Function.js", language: .javascript, prefix: "function ", initial: "$render",
                    suffix: "() {}\n", typed: ["V", "2"], color: .function, comment: ("// ", 9)),
            Fixture(filename: "Component.jsx", language: .javascriptJSX, prefix: "const element = <", initial: "section",
                    suffix: " />;\n", typed: ["-", "x"], color: .markup, comment: ("// ", 17)),
            Fixture(filename: "Key.jsonc", language: .json, prefix: "{\n  \"", initial: "café",
                    suffix: "\": 42\n}\n", typed: ["s", "2"], color: .property, comment: ("// ", 1)),
            Fixture(filename: "Proof.LEAN", language: .lean, prefix: "theorem ", initial: "café",
                    suffix: " : True := by trivial\n", typed: ["_", "2"], color: .function, comment: ("-- ", 8)),
            Fixture(filename: "Nested.lean", language: .lean, prefix: "/- outer /- inner -/\n", initial: "café",
                    suffix: " -/\n#check Nat\n", typed: ["s", "!"], color: .comment, comment: nil),
            Fixture(filename: "InlineCode.lean", language: .lean, prefix: "-- See `", initial: "café",
                    suffix: "` here\n", typed: ["s", "!"], color: .string, comment: nil, nearbyToken: ("here", .comment)),
            Fixture(filename: "Interpolation.lean", language: .lean, prefix: "def message (n : Nat) := s!\"", initial: "café",
                    suffix: " {n + 3}\"\n", typed: ["s", "!"], color: .string, comment: nil, nearbyToken: ("3", .number)),
            Fixture(filename: "Notation.lean", language: .lean, prefix: "notation:20 \"⋆⊩[\" ℳ \"", initial: "]",
                    suffix: " \" A:21 => valid ℳ A\n-- Proof\ntheorem soundness : True := by trivial\n",
                    typed: ["!"], color: .string, comment: nil, nearbyToken: ("soundness", .function)),
            Fixture(filename: "Function.lua", language: .lua, prefix: "local function ", initial: "greet",
                    suffix: "() return 1 end\n", typed: ["_", "x"], color: .function, comment: ("-- ", 15)),
            Fixture(filename: "Fence.md", language: .markdown, prefix: "# Demo\n\n```rs\nfn ", initial: "greet",
                    suffix: "() {}\n```\n", typed: ["_", "x"], color: .function, comment: ("// ", 3)),
            Fixture(filename: "StyleFence.md", language: .markdown, prefix: "```css\n.card { ", initial: "border",
                    suffix: ": none; }\n```\n", typed: ["-", "x"], color: .property, comment: nil),
            Fixture(filename: "Heading.md", language: .markdown, prefix: "## ", initial: "café",
                    suffix: "\n\nBody\n", typed: ["s", "!"], color: .markup, comment: nil),
            Fixture(filename: "Selector.m", language: .objectiveC, prefix: "@interface Widget\n- (void)", initial: "update",
                    suffix: ":(id)value;\n@end\n", typed: ["V", "2"], color: .function, comment: ("// ", 8)),
            Fixture(filename: "Message.mm", language: .objectiveCPP, prefix: "namespace ui { int run() { return [Widget ",
                    initial: "count", suffix: "]; } }\n", typed: ["V", "2"], color: .function, comment: nil),
            Fixture(filename: "Definition.py", language: .python, prefix: "def ", initial: "café",
                    suffix: "():\n    return 1\n", typed: ["_", "e\u{301}"], color: .function, comment: ("# ", 4)),
            Fixture(filename: "Comment.py", language: .python, prefix: "# 🦜\n# ", initial: "café",
                    suffix: "\n", typed: ["s", "!"], color: .comment, comment: nil, appendCode: "\nnextValue"),
            Fixture(filename: "NumberPrefix.py", language: .python, prefix: "count = ", initial: "42",
                    suffix: " + 5\n", typed: ["1", "2"], color: .number, comment: nil, typingOffset: 0),
            Fixture(filename: "Function.rs", language: .rust, prefix: "fn ", initial: "café",
                    suffix: "() {}\n", typed: ["_", "2"], color: .function, comment: ("// ", 3)),
            Fixture(filename: "Key.toml", language: .toml, prefix: "", initial: "item",
                    suffix: " = 42\n", typed: ["-", "x"], color: .property, comment: ("# ", 0)),
            Fixture(filename: "Alias.ts", language: .typescript, prefix: "type ", initial: "Shape",
                    suffix: " = { radius: number };\n", typed: ["2", "D"], color: .type, comment: ("// ", 5)),
            Fixture(filename: "Element.tsx", language: .tsx, prefix: "const element = <", initial: "section",
                    suffix: " />;\n", typed: ["-", "x"], color: .markup, comment: ("// ", 17)),
            Fixture(filename: "Mapping.yaml", language: .yaml, prefix: "config:\n  ", initial: "café",
                    suffix: ": 42\n", typed: ["-", "x"], color: .property, comment: ("# ", 0)),
            Fixture(filename: "Makefile", language: .makefile, prefix: ".PHONY: all\n", initial: "café",
                    suffix: ": input\n\t@echo $@\n", typed: ["-", "o"], color: .function, comment: ("# ", 0)),
            Fixture(filename: "recipe.mk", language: .makefile, prefix: "all:\n\t@",
                    initial: "prin", suffix: " 'café' $@\n", typed: ["t", "f"], color: .function, comment: nil),
            Fixture(filename: "vars.mak", language: .makefile, prefix: "all:\n\t@echo $(",
                    initial: "OUT", suffix: ")\n", typed: ["P", "U", "T"], color: .property, comment: nil),
            Fixture(filename: "Brewfile", language: .ruby, prefix: "brew \"café\"\n\n", initial: "b",
                    suffix: "\n", typed: ["r", "e", "w"], color: .function, comment: ("# ", 0)),
            Fixture(filename: "Method.rb", language: .ruby, prefix: "def ", initial: "ready?",
                    suffix: "\nend\n", typed: [], color: .function, comment: nil),
            Fixture(filename: "example.bash", language: .shell, prefix: "# café\n", initial: "p",
                    suffix: "\n", typed: ["r", "i", "n", "t", "f"], color: .function, comment: ("# ", 0)),
            Fixture(filename: "heredoc.bash", language: .shell, prefix: "cat <<'EOF'\nfirst\n", initial: "café",
                    suffix: "\nlast\nEOF\n", typed: ["s"], color: .string, comment: nil),
            Fixture(filename: "Example.swift", language: .swift, prefix: "// café\n    func ", initial: "café",
                    suffix: "() {}\n", typed: ["N", "o", "w"], color: .function, comment: ("// ", 5), outdent: "    "),
            Fixture(filename: "Empty.rb", language: .ruby, prefix: "", initial: "",
                    suffix: "", typed: ["b", "r"], color: .function, comment: nil),
            Fixture(filename: "Example.ODIN", language: .odin, prefix: "package example\n\n\t",
                    initial: "caféNow", suffix: " :: proc() {}\n", typed: ["_", "2"], color: .function,
                    comment: ("// ", 0), typingOffset: 2, outdent: "\t"),
            Fixture(filename: "LocalName.odin", language: .odin, prefix: "package example\n\nmain :: proc() {\n    ",
                    initial: "child_loc", suffix: " := 213\n}\n", typed: ["_", "x"], color: .plain,
                    comment: nil, typingOffset: 4, nearbyToken: ("213", .number)),
            Fixture(filename: "Numbers.odin", language: .odin, prefix: "package example\n\nvalue :: ", initial: "0xA",
                    suffix: "\n", typed: ["b", "2"], color: .number, comment: nil),
            Fixture(filename: "RawString.odin", language: .odin, prefix: "package example\n\nmessage :: `first\n",
                    initial: "café", suffix: "`\n", typed: ["!", "?"], color: .string, comment: nil),
            Fixture(filename: "CallingConvention.odin", language: .odin, prefix: "package example\n\nf :: proc ",
                    initial: "", suffix: "\n", typed: ["\"", "unknown", "\""], color: .control, comment: nil,
                    colorsOpeningDelimiter: true, bold: true),
            Fixture(filename: "Quote.odin", language: .odin, prefix: "package example\n\nmessage ",
                    initial: "", suffix: "\n", typed: ["\"", "é", "\""], color: .string, comment: nil,
                    colorsOpeningDelimiter: true),
            Fixture(filename: "Rune.odin", language: .odin, prefix: "package example\n\nletter :: ",
                    initial: "", suffix: "\n", typed: ["'", "é", "'"], color: .string, comment: nil,
                    colorsOpeningDelimiter: true),
            Fixture(filename: "ImportPath.odin", language: .odin, prefix: "package example\n\nimport \"core:text/",
                    initial: "scann", suffix: "\"\n", typed: ["e", "r"], color: .type, comment: nil,
                    nearbyToken: ("core:text/", .string)),
            Fixture(filename: "OpenImportPath.odin", language: .odin, prefix: "package example\n\nimport \"core:text/",
                    initial: "scann", suffix: "\n", typed: ["e", "r"], color: .type, comment: nil,
                    nearbyToken: ("core:text/", .string)),
            Fixture(filename: "AliasedImportPath.odin", language: .odin, prefix: "package example\n\nimport custom \"core:text/",
                    initial: "scanner", suffix: "\"\n", typed: ["2"], color: .string, comment: nil,
                    nearbyToken: ("custom", .type)),
            Fixture(filename: "LineComment.sol", language: .solidity,
                    prefix: "contract Counter {\n    function read() public {\n        // - доля\n        // - ",
                    initial: "debtToRepay", suffix: "\n        // - collateralToWithdraw\n    }\n}\n",
                    typed: ["a", "s", "d"], color: .comment, comment: nil, appendCode: "\n        nextValue;"),
            Fixture(filename: "NatSpec.sol", language: .solidity, prefix: "contract Counter {\n    /// @notice ",
                    initial: "café", suffix: "\n    function read() public {}\n}\n", typed: ["s", "!"],
                    color: .comment, comment: nil),
            Fixture(filename: "BlockComment.sol", language: .solidity,
                    prefix: "contract Counter {\n    function read() public {\n        /* comment\n           ",
                    initial: "café", suffix: " */\n    }\n}\n", typed: ["s", "!"], color: .comment, comment: nil),
            Fixture(filename: "YulComment.sol", language: .solidity,
                    prefix: "contract Counter {\n    function read() public {\n        assembly {\n            // ",
                    initial: "café", suffix: "\n        }\n    }\n}\n", typed: ["s", "!"], color: .comment, comment: nil),
            Fixture(filename: "Function.sol", language: .solidity, prefix: "contract Counter {\n    function ",
                    initial: "read", suffix: "() public {}\n}\n", typed: ["V", "2"],
                    color: .function, comment: ("// ", "function ".utf16.count)),
            Fixture(filename: "String.sol", language: .solidity, prefix: "contract Counter {\n    string text = ",
                    initial: "", suffix: " \n    uint next = 42;\n}\n", typed: ["\"", "a", "\\", "\"", "b", "\""],
                    color: .string, comment: nil, nearbyToken: ("uint", .type)),
            Fixture(filename: "ContinuedString.sol", language: .solidity,
                    prefix: "contract Counter {\n    string text = \"first\\\n        ",
                    initial: "second", suffix: "\";\n}\n", typed: ["s", "!"], color: .string, comment: nil),
            Fixture(filename: "ClosedString.sol", language: .solidity,
                    prefix: "contract Counter {\n    function read() public {\n        string memory text = ",
                    initial: "\"hello\"", suffix: ";\n    }\n}\n", typed: ["s"], color: .string, comment: nil,
                    typingOffset: 6, appendCode: ";\n        nextValue"),
            Fixture(filename: "Unicode.sol", language: .solidity, prefix: "contract Counter {\n    string text = unicode",
                    initial: "", suffix: ";\n}\n", typed: ["'", "é", "s", "'"], color: .string, comment: nil,
                    colorsOpeningDelimiter: true),
            Fixture(filename: "HexString.sol", language: .solidity, prefix: "contract Counter {\n    bytes data = hex",
                    initial: "", suffix: "\n}\n", typed: ["\"", "a", "b", "\""], color: .string, comment: nil),
            Fixture(filename: "YulString.sol", language: .solidity,
                    prefix: "contract Counter {\n    function read() public {\n        assembly {\n            let data := ",
                    initial: "", suffix: "\n        }\n    }\n}\n", typed: ["'", "a", "b", "'"],
                    color: .string, comment: nil),
            Fixture(filename: "Number.sol", language: .solidity,
                    prefix: "contract Counter {\n    uint value = ", initial: "0", suffix: ";\n}\n",
                    typed: ["x", "a", "b"], color: .number, comment: nil),
            Fixture(filename: "Separator.sol", language: .solidity,
                    prefix: "contract Counter {\n    function read() public {\n        uint value = ", initial: "42",
                    suffix: ";\n    }\n}\n", typed: ["3"], color: .number, comment: nil,
                    appendCode: ";\n        nextValue"),
            Fixture(filename: "NumberPrefix.sol", language: .solidity,
                    prefix: "contract Counter {\n    uint value = ", initial: "42", suffix: " * 3;\n}\n",
                    typed: ["1", "2"], color: .number, comment: nil, typingOffset: 0, nearbyToken: ("*", .keyword)),
            Fixture(filename: "Type.sol", language: .solidity, prefix: "contract Counter {\n    struct ",
                    initial: "Reserve", suffix: " { uint value; }\n}\n", typed: ["V", "2"], color: .type, comment: nil),
            Fixture(filename: "Operator.sol", language: .solidity,
                    prefix: "contract Counter {\n    function inc(uint value) public {\n        value", initial: "+",
                    suffix: ";\n    }\n}\n", typed: ["+"], color: .keyword, comment: nil, typingOffset: 0),
            Fixture(filename: "Return.sol", language: .solidity,
                    prefix: "contract Counter {\n    function read() public returns (uint) {\n        ", initial: "return",
                    suffix: " 42;\n    }\n}\n", typed: [], color: .keyword, comment: nil, backspaceColor: .plain),
            Fixture(filename: "Boolean.sol", language: .solidity, prefix: "contract Counter {\n    bool ready = ",
                    initial: "true", suffix: ";\n}\n", typed: [], color: .keyword, comment: nil, backspaceColor: .plain),
            Fixture(filename: "OpenBlockComment.sol", language: .solidity,
                    prefix: "contract Counter {\n    ", initial: "/*body", suffix: "\n    uint value = 42;\n}\n",
                    typed: ["s", "!"], color: .comment, comment: nil, nearbyToken: ("uint", .comment)),
            Fixture(filename: "String.zig", language: .zig, prefix: "const value = ", initial: "",
                    suffix: ";\nconst next = 1;\n", typed: ["\"", "h", "e", "l", "l", "o", "\""],
                    color: .string, comment: nil),
            Fixture(filename: "Number.zig", language: .zig, prefix: "    const value = ", initial: "123",
                    suffix: ";\n", typed: ["4", "5"], color: .number, comment: ("// ", "const value = ".utf16.count),
                    outdent: "    "),
            Fixture(filename: "Comment.zig", language: .zig, prefix: "// ", initial: "café",
                    suffix: "\nconst value = 1;\n", typed: ["s"], color: .comment, comment: nil),
            Fixture(filename: "Multiline.zig", language: .zig, prefix: "const value =\n\\\\first\n\\\\", initial: "second",
                    suffix: "\n;\n", typed: ["s"], color: .string, comment: nil),
            Fixture(filename: "build.zig.zon", language: .zig, prefix: ".{ .value = ", initial: "0x1",
                    suffix: " }\n", typed: ["2", "a"], color: .number, comment: nil),
        ]
        let missing = Set(SyntaxLanguage.allCases).subtracting([.plainText]).subtracting(fixtures.map(\.language))
        guard missing.isEmpty else {
            throw Failure("Missing native flicker checks for " + missing.map(\.displayName).sorted().joined(separator: ", "))
        }
        if expiresForegroundParse {
            fixtures.append(Fixture(filename: "Large.swift", language: .swift, prefix: "func ", initial: "café",
                                    suffix: "() {}\n" + String(repeating: "// padding\n", count: 25_000), typed: ["N", "o"],
                                    color: .function, comment: ("// ", 5)))
            fixtures.append(Fixture(filename: "Large.zig", language: .zig, prefix: "const value = ", initial: "123",
                                    suffix: ";\n" + String(repeating: "// padding\n", count: 25_000), typed: ["4", "5"],
                                    color: .number, comment: nil))
            fixtures.append(Fixture(filename: "Large.sol", language: .solidity, prefix: "contract Counter {\n    uint value = ",
                                    initial: "42", suffix: ";\n}\n" + String(repeating: "// padding\n", count: 25_000),
                                    typed: ["1", "2"], color: .number, comment: nil, typingOffset: 0))
        }

        // Standalone fixtures use their containing directory as the workspace.
        // Keep server work and decorations out of the Tree-sitter frame samples.
        for server in LanguageServer.defaultServers {
            app.workspaceLanguageServers.setStopped(true, for: server, in: directory)
        }
        defer {
            for server in LanguageServer.defaultServers {
                app.workspaceLanguageServers.setStopped(false, for: server, in: directory)
            }
        }
        for fixture in fixtures {
            let file = directory.appendingPathComponent(fixture.filename)
            let source = fixture.prefix + fixture.initial + fixture.suffix
            try source.write(to: file, atomically: true, encoding: .utf8)
            let document = app.makeDocument()
            let window = document.window
            defer { window.close() }
            window.appearance = NSAppearance(named: .darkAqua)
            let opened = try await app.openFile(file, in: document)
            guard opened === document, window.alphaValue == 0, !window.isVisible,
                  let highlighting = document.editor.syntaxHighlighting,
                  document.editor.syntaxLanguage == fixture.language else {
                throw Failure("Opening \(fixture.filename): same window \(opened === document), " +
                    "alpha \(window.alphaValue), visible \(window.isVisible), text \(document.hasTextDocument), " +
                    "syntax \(document.editor.syntaxLanguage.displayName), expected \(fixture.language.displayName).")
            }
            window.layoutIfNeeded()
            let editor = document.editor
            highlighting.expireForegroundParseForCheck = expiresForegroundParse
            var hold = false
            var waiting = false
            highlighting.beforeInstallTreeTokensForCheck = {
                waiting = true
                defer { waiting = false }
                while hold && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(3)) }
            }
            defer {
                hold = false
                highlighting.beforeInstallTreeTokensForCheck = nil
            }

            let start = fixture.prefix.utf16.count
            var token = NSRange(location: start, length: fixture.initial.utf16.count)
            var caret = start + (fixture.typingOffset ?? token.length)
            var additionalTokens: [(NSRange, SyntaxColor)] = []
            var captureEdit = fixture.filename == "Count.json" ? capture : nil
            func expect(_ color: SyntaxColor, _ phase: String) throws {
                editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
                do {
                    try requireGlyphColors(in: token, document: document, expected: color)
                    if fixture.bold { try requireBoldGlyphs(in: token, editor: editor) }
                    if let nearby = fixture.nearbyToken {
                        let range = (editor.string as NSString).range(of: nearby.spelling, options: .backwards)
                        try requireGlyphColors(in: range, document: document, expected: nearby.color)
                    }
                    for (range, color) in additionalTokens {
                        try requireGlyphColors(in: range, document: document, expected: color)
                    }
                } catch {
                    throw Failure("\(fixture.filename) \(phase), expired parse \(expiresForegroundParse), token \(token): \(error.localizedDescription)")
                }
            }
            func checkEdit(_ color: SyntaxColor, pending: SyntaxColor? = nil, _ edit: () throws -> Void) async throws {
                hold = true
                try edit()
                try captureEdit?(document.scrollView.contentView, "typing")
                try expect(pending ?? color, "first edited frame")
                try await waitForFrame("background result pending for \(fixture.filename)") { waiting }
                try expect(pending ?? color, "pending frame")
                hold = false
                try await waitForFrame("background result applied for \(fixture.filename)") { !waiting }
                try expect(color, "first updated frame")
                try captureEdit?(document.scrollView.contentView, "settled")
                captureEdit = nil
            }

            if token.length > 0 { try expect(fixture.color, "opening frame") }
            try captureEdit?(document.scrollView.contentView, "starting")
            if expiresForegroundParse, let outdent = fixture.outdent {
                try await checkEdit(fixture.color) {
                    let original = source as NSString
                    let indent = original.range(of: outdent, options: .backwards, range: NSRange(location: 0, length: start))
                    guard indent.location != NSNotFound else { throw Failure("Missing the indent in \(fixture.filename).") }
                    editor.setIndentation(.standard)
                    window.makeFirstResponder(editor)
                    editor.setCaretSelections([NSRange(location: caret, length: 0)], record: false)
                    editor.insertBacktab(nil)
                    caret -= indent.length
                    token.location -= indent.length
                    guard editor.string == original.replacingCharacters(in: indent, with: ""),
                          editor.selectedRange() == NSRange(location: caret, length: 0) else {
                        throw Failure("Shift-Tab in \(fixture.filename) left \(editor.string.debugDescription) " +
                                      "with selection \(editor.selectedRange()), expected caret \(caret).")
                    }
                    try expect(fixture.color, "Shift-Tab first edited frame")
                }
            }
            func type(_ character: String) {
                editor.setSelectedRange(NSRange(location: caret, length: 0))
                editor.insertText(character, replacementRange: NSRange(location: NSNotFound, length: 0))
                caret += character.utf16.count
                token.length += character.utf16.count
            }
            if expiresForegroundParse, token.length > 0, fixture.typed.count > 1 {
                // Inspect successive edits before the background parser can publish any of them.
                try await checkEdit(fixture.color) {
                    for character in fixture.typed {
                        type(character)
                        try expect(fixture.color, "typing burst")
                    }
                }
            } else {
                for character in fixture.typed {
                    let pending: SyntaxColor? = expiresForegroundParse && token.length == 0
                        && fixture.language != .zig && !fixture.colorsOpeningDelimiter ? .plain : nil
                    try await checkEdit(fixture.color, pending: pending) { type(character) }
                }
            }
            try await checkEdit(fixture.backspaceColor ?? fixture.color, pending: expiresForegroundParse ? fixture.color : nil) {
                editor.setSelectedRange(NSRange(location: caret, length: 0))
                let deleted = (editor.string as NSString).rangeOfComposedCharacterSequence(at: caret - 1)
                editor.deleteBackward(nil)
                token.length -= deleted.length
            }
            if let comment = fixture.comment {
                try await checkEdit(.comment, pending: expiresForegroundParse ? fixture.color : nil) {
                    editor.setSelectedRange(NSRange(location: token.location - comment.beforeToken, length: 0))
                    editor.insertText(comment.marker, replacementRange: NSRange(location: NSNotFound, length: 0))
                    token.location += comment.marker.utf16.count
                }
            }
            if let code = fixture.appendCode {
                try await checkEdit(fixture.color) {
                    editor.setSelectedRange(NSRange(location: token.upperBound, length: 0))
                    editor.insertText(code, replacementRange: NSRange(location: NSNotFound, length: 0))
                    additionalTokens = [((editor.string as NSString).range(of: "nextValue"), .plain)]
                }
            }
            if fixture.filename == "Count.json", expiresForegroundParse {
                // Replacing both selections in one batch shifts the second capture as well as resizing it.
                try await checkEdit(.number) {
                    let key = (editor.string as NSString).range(of: "count")
                    editor.setCaretSelections([NSRange(location: key.upperBound - 1, length: 1),
                                               NSRange(location: token.upperBound - 1, length: 1)], record: false)
                    editor.insertText("88", replacementRange: NSRange(location: NSNotFound, length: 0))
                    let changed = editor.string as NSString
                    guard changed as String == "{\n  \"coun88\": 488\n}\n", editor.caretSelections.count == 2 else {
                        throw Failure("The JSON fixture did not replace both selections in one edit.")
                    }
                    token = changed.range(of: "488")
                    additionalTokens = [(changed.range(of: "\"coun88\""), .property), (changed.range(of: ":"), .plain)]
                }
            }
            guard !highlighting.usesLSPForCheck else { throw Failure("Typing fixture used LSP colors.") }
        }
    }

    private static func waitForFrame(_ detail: String, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw Failure("Timed out waiting for \(detail).") }
            try await Task.sleep(for: .milliseconds(4))
        }
    }

    private static func requireBoldGlyphs(in range: NSRange, editor: EditorTextView) throws {
        guard let manager = editor.textLayoutManager, let target = editor.textRange(range, in: manager),
              let fragment = manager.textLayoutFragment(for: target.location) else {
            throw Failure("Show the token before checking its rendered weight.")
        }
        let offset = manager.offset(from: fragment.rangeInElement.location, to: target.location)
        guard let line = fragment.textLineFragments.first(where: { NSLocationInRange(offset, $0.characterRange) }) else {
            throw Failure("Find the laid-out line containing the token.")
        }
        let start = offset - line.characterRange.location
        let text = line.attributedString
        guard start >= 0, start + range.length <= text.length,
              (start..<(start + range.length)).allSatisfy({
                  (text.attribute(.font, at: $0, effectiveRange: nil) as? NSFont)?.fontName == "MonaspaceNeon-Bold"
              }) else { throw Failure("Keep the whole calling convention bold.") }
    }

    private static func checkUnclosedRubyString(in app: Edit) async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Ruby-string-\(UUID()).rb")
        let source = "\"hello\ndef fn\nend"
        try source.write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let document = app.makeDocument()
        defer { document.window.close() }
        document.window.appearance = NSAppearance(named: .darkAqua)
        guard try await app.openFile(file, in: document) === document, !document.window.isVisible,
              document.window.alphaValue == 0, let highlighting = document.editor.syntaxHighlighting else {
            throw Failure("Could not prepare the hidden Ruby string fixture.")
        }
        document.window.layoutIfNeeded()
        let editor = document.editor
        let closingQuote = NSRange(location: "\"hello".utf16.count, length: 0)
        func expect(_ nextLine: SyntaxColor, method: SyntaxColor) throws {
            editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
            let text = editor.string as NSString
            try requireGlyphColors(in: text.range(of: "\"hello"), document: document, expected: .string)
            try requireGlyphColors(in: text.range(of: "def"), document: document, expected: nextLine)
            try requireGlyphColors(in: text.range(of: "fn"), document: document, expected: method)
        }

        try expect(.string, method: .string)
        var hold = true
        var pending = false
        highlighting.expireForegroundParseForCheck = true
        highlighting.beforeInstallTreeTokensForCheck = {
            pending = true
            defer { pending = false }
            while hold && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(3)) }
        }
        defer {
            hold = false
            highlighting.beforeInstallTreeTokensForCheck = nil
        }
        editor.setSelectedRange(closingQuote)
        editor.insertText("\"", replacementRange: NSRange(location: NSNotFound, length: 0))
        try expect(.string, method: .string)
        try await waitForFrame("hold the Ruby parse after closing the quote") { pending }
        try expect(.string, method: .string)
        hold = false
        try await waitForFrame("apply the Ruby parse after closing the quote") { !pending }
        try expect(.keyword, method: .function)

        editor.deleteBackward(nil)
        try await waitForFrame("restore string color when Backspace reopens the Ruby string") {
            highlighting.treeSpansForCheck.contains { $0.start == 0 && $0.end == source.utf16.count && $0.color == .string }
        }
        try expect(.string, method: .string)
    }

    static func requireGlyphColors(in range: NSRange, document: DocumentWindow, expected: SyntaxColor) throws {
        // In Dark Aqua the tag and keyword paints match, as do attributes and properties.
        let expected = expected == .markup ? SyntaxColor.keyword : (expected == .attribute ? .property : expected)
        let window = document.window
        let editor = document.editor
        let clip = document.scrollView.contentView
        guard let manager = editor.textLayoutManager, let visible = manager.textViewportLayoutController.viewportRange,
              NSIntersectionRange(editor.charRange(visible, in: manager), range) == range else {
            throw Failure("show the entire edited token in the frame being sampled")
        }
        let text = editor.string as NSString
        var offsets = [range.location]
        var offset = range.location
        while offset < range.upperBound {
            offset = min(text.rangeOfComposedCharacterSequence(at: offset).upperBound, range.upperBound)
            offsets.append(offset)
        }
        let columns = offsets.map { offset in
            let position = NSRange(location: offset, length: 0)
            return editor.convert(window.convertFromScreen(editor.firstRect(forCharacterRange: position, actualRange: nil)), from: nil)
        }
        let bounds = clip.bounds
        guard let bitmap = clip.bitmapImageRepForCachingDisplay(in: bounds) else { throw Failure("capture typed glyphs") }
        clip.cacheDisplay(in: bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / bounds.width
        for (index, (left, right)) in zip(columns, columns.dropFirst()).enumerated() {
            let cell = NSRect(x: left.minX, y: left.minY, width: right.minX - left.minX, height: left.height)
            let rect = clip.convert(cell, from: editor)
            let columns = Int(((rect.minX - bounds.minX) * scale).rounded())..<Int(((rect.maxX - bounds.minX) * scale).rounded())
            let left = clip.convert(left, from: editor)
            // Descenders on the previous line can touch the top edge of this cell.
            let top = Int(((left.minY - bounds.minY + 0.5) * scale).rounded(.up))
            let bottom = Int(((left.maxY - bounds.minY) * scale).rounded())
            let y = top..<bottom
            var colors = Set<SyntaxColor>()
            for row in y where (0..<bitmap.pixelsHigh).contains(row) {
                for column in columns where (0..<bitmap.pixelsWide).contains(column) {
                    guard let pixel = bitmap.colorAt(x: column, y: row)?.usingColorSpace(.sRGB) else { continue }
                    let (red, green, blue) = (pixel.redComponent, pixel.greenComponent, pixel.blueComponent)
                    if blue > red + 0.2 && blue > green + 0.1 {
                        colors.insert(green - red > 1.55 * (blue - green) ? .property : .keyword)
                    }
                    if expected == .proofPlaceholder, red > green + 0.3 && red > blue + 0.3 && abs(green - blue) < 0.05 {
                        colors.insert(.proofPlaceholder)
                    }
                    if expected == .control, red > green + 0.12 && blue > green + 0.12 { colors.insert(.control) }
                    if green > red + 0.2 && green > blue + 0.03 { colors.insert(.type) }
                    if expected == .function, (red - green).magnitude < 0.05 && green > blue + 0.12 { colors.insert(.function) }
                    if expected == .comment, green > red + 0.08 && green > blue + 0.11 { colors.insert(.comment) }
                    if expected == .string, red > green + 0.11 && green > blue + 0.04 { colors.insert(.string) }
                    if expected == .number, green > red + 0.06 && red > blue + 0.03 { colors.insert(.number) }
                    if min(red, green, blue) > 0.7 { colors.insert(.plain) }
                }
            }
            // The typing fixtures can have a white caret sharing a cell with a colored glyph.
            if [.control, .proofPlaceholder, .function, .comment, .string, .number, .property].contains(expected) { colors.remove(.plain) }
            guard colors == [expected] else {
                throw Failure("Glyph \(index + 1) of \(columns.count - 1) expected \(expected) paint, found \(colors).")
            }
        }
    }

    private static func checkSharedAnalysis() async throws {
        let source = "# Example\n\n```rs\nfn main() { let text = \"(\"; }\n```\n"
        let cache = EditorSyntaxAnalysis()
        let brackets = cache.request(in: source, language: .markdown)
        guard let tree = await cache.tree(in: source, language: .markdown),
              let context = await brackets.value,
              cache.request(in: source, language: .markdown) == brackets,
              await cache.tree(in: source, language: .markdown) === tree else {
            throw Failure("Syntax highlighting and bracket navigation did not share one parse.")
        }
        let function = (source as NSString).range(of: "main")
        let ignored = (source as NSString).range(of: "\"(\"")
        guard let colors = tree.highlights(in: NSRange(location: function.location + 1, length: 1)),
              colors.contains(where: { $0.color == .function && $0.range == function }),
              context.embeddedLanguages.contains(where: { $0.language == .rust && NSLocationInRange(ignored.location, $0.range) }),
              context.ignoredRanges.contains(where: { NSIntersectionRange($0, ignored).length == ignored.length }) else {
            throw Failure("Embedded colors or bracket context were missing from the current parse.")
        }
        let edited = (source as NSString).replacingCharacters(in: function, with: "main2")
        let inserted = NSRange(location: function.upperBound, length: 1)
        cache.recordEdit(inserted, delta: 1, length: edited.utf16.count)
        let nextJob = cache.request(in: edited, language: .markdown)
        guard nextJob != brackets, await nextJob.value != nil,
              let nextTree = await cache.tree(in: edited, language: .markdown),
              cache.treeReusesForCheck == 1, let nextColors = nextTree.highlights(in: inserted),
              nextColors.contains(where: { $0.color == .function && $0.start == function.location && $0.end == inserted.upperBound }) else {
            throw Failure("Editing fenced Rust did not reuse the Markdown tree and recolor the whole name.")
        }
        // Recover an unfinished comment, then close it in a new revision of the same tree.
        let markdown = "# Overview\n\n`<!--`\n\n# Tail\n"
        let tail = (markdown as NSString).range(of: "# Tail")
        let opener = "<!--\n"
        let open = (markdown as NSString).replacingCharacters(in: NSRange(location: tail.location, length: 0), with: opener)
        let openTail = NSRange(location: tail.location + opener.utf16.count, length: tail.length)
        let closed = (open as NSString).replacingCharacters(in: NSRange(location: openTail.location, length: 0), with: "-->\n")
        let closedTail = NSRange(location: openTail.location + 4, length: tail.length)
        guard let original = SyntaxEngine.Tree(source: markdown, language: .markdown, previous: nil),
              let opening = original.projected(on: open, prefix: tail.location, suffix: markdown.utf16.count - tail.location,
                                               deadline: .now + .seconds(1)),
              opening.highlights(in: openTail)?.contains(where: { $0.color == .comment && $0.range.upperBound == open.utf16.count }) == true,
              let parsed = opening.reparsed(deadline: nil),
              parsed.highlights(in: openTail)?.contains(where: { $0.color == .comment }) == true,
              let closing = SyntaxEngine.Tree(source: closed, language: .markdown, previous: parsed, prefix: openTail.location,
                                              suffix: open.utf16.count - openTail.location),
              closing.highlights(in: closedTail)?.contains(where: { $0.color == .markup }) == true else {
            throw Failure("Markdown did not update its comment boundary after opening and closing a comment above a heading.")
        }
        let odin = "f :: proc \"(\n"
        let quote = (odin as NSString).range(of: "\"(")
        guard let analysis = SyntaxEngine.analysis(in: odin, language: .odin),
              analysis.brackets.ignoredRanges.contains(where: { NSIntersectionRange($0, quote) == quote }) else {
            throw Failure("An unfinished Odin calling convention exposed its contents to bracket matching.")
        }
    }

    private static func checkLeanDelimiters(in app: Edit) throws {
        let source = "def f := s!\"literal ⟨⟩ {⟨1, 2⟩}\""
        let text = source as NSString
        let literal = text.range(of: "⟨⟩")
        let inner = text.range(of: "⟨1, 2⟩")
        guard let context = SyntaxEngine.bracketContext(in: source, language: .lean, deadline: .now + .seconds(2)) else {
            throw Failure("Missing Lean bracket context.")
        }
        let index = BracketMatching(text: source, language: .lean, ignoredRanges: context.ignoredRanges)
        guard index.pair(at: literal.location) == nil,
              index.jump(from: inner.location) == inner.upperBound - 1 else {
            throw Failure("Match Lean's Unicode brackets inside the interpolation and exclude its literal text.")
        }

        let document = app.makeDocument()
        defer { document.window.close() }
        document.setSyntaxLanguage(.lean)
        let editor = document.editor
        editor.string = "Nat"
        editor.didChangeText()
        editor.setSelectedRange(NSRange(location: 0, length: 3))
        guard let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                         timestamp: 0, windowNumber: document.window.windowNumber, context: nil,
                                         characters: "⟨", charactersIgnoringModifiers: "⟨", isARepeat: false, keyCode: 0)
        else { throw Failure("Create the Lean delimiter input.") }
        editor.keyDown(with: key)
        guard editor.string == "⟨Nat⟩", editor.selectedRange() == NSRange(location: 1, length: 3) else {
            throw Failure("Surround the native Lean selection with matching Unicode delimiters.")
        }
        editor.string = "⟩"
        editor.didChangeText()
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        editor.keyDown(with: key)
        guard editor.string == "⟨⟩", editor.selectedRange().location == 1 else {
            throw Failure("Reuse an existing Lean closer.")
        }
    }

    private static func checkParagraphRelayoutAfterNavigation(in app: Edit) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Syntax navigation \(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let document = app.makeDocument()
        let window = document.window
        defer {
            window.close()
            try? FileManager.default.removeItem(at: root)
        }
        window.appearance = NSAppearance(named: .darkAqua)
        window.setFrame(NSRect(x: -12_000, y: -12_000, width: 1470, height: 923), display: false)
        guard window.alphaValue == 0, window.ignoresMouseEvents, !NSApp.isActive else { throw Failure("isolate the navigation frame check") }
        window.orderBack(nil)
        document.performFind(.toggleSidebar)

        let caller = root.appending(path: "Caller.odin")
        let destination = root.appending(path: "Destination.odin")
        let oldText = "package caller\n" + (1...290).map { "source_\($0) :: proc() { return }\n" }.joined()
        try oldText.write(to: caller, atomically: true, encoding: .utf8)
        let middle = 536
        let rows = (1...1050).map { line in
            if line == middle { return "Context :: struct { field: int }" }
            if abs(line - middle) < 35 { return "value_\(line) :: struct { field: int }" }
            if line / 30 % 3 == 1 { return "// " + String(repeating: "comment ", count: 6 + line % 3) }
            return line % 5 == 0 ? "type_\(line) :: enum { Value }" : ""
        }
        let newText = (["package destination"] + rows).joined(separator: "\n") + "\n"
        try newText.write(to: destination, atomically: true, encoding: .utf8)
        _ = try await app.openFile(caller, in: document)
        let editor = document.editor
        document.navigate(to: NSRange(location: (oldText as NSString).range(of: "source_270").location, length: 0), from: nil)
        let title = window.title
        let (pending, release) = AsyncStream<Void>.makeStream()
        let (tokensPending, releaseTokens) = AsyncStream<Void>.makeStream()
        defer {
            release.finish()
            releaseTokens.finish()
        }
        editor.syntaxHighlighting?.beforeInstallTreeTokensForCheck = {
            for await _ in tokensPending { break }
        }
        var staged = false
        document.beforeInstallFileForCheck = { _ in
            staged = true
            for await _ in pending { break }
        }
        let location = LSPPosition(line: middle, character: 0)
        let opening = Task {
            try await app.openFile(destination, in: document, focusEditor: false,
                                   filePosition: .symbol(LSPRange(start: location, end: location), from: nil))
        }
        defer { opening.cancel() }
        let clip = document.scrollView.contentView
        try await waitForFrame("prepare the destination while the caller is visible") { staged }
        guard window.title == title, editor.string == oldText else { throw Failure("keep the caller and title together while pending") }
        release.finish()
        _ = try await opening.value
        guard window.title == destination.lastPathComponent, editor.string == newText else {
            throw Failure("present the destination and its title together")
        }

        let expected = (newText as NSString).range(of: "Context :: struct")
        let above = (newText as NSString).range(of: "value_\(middle - 15)")
        let below = (newText as NSString).range(of: "value_\(middle + 15)")
        let tokens = [above, expected, below]
        guard let manager = editor.textLayoutManager else { throw Failure("lay out the destination with TextKit") }
        let origin = clip.bounds.origin
        let layout = tokens.compactMap { editor.laidOutLineBounds(at: $0.location)?.minY }
        func checkFrame(_ phase: String) throws {
            guard layout.count == tokens.count, clip.bounds.origin == origin,
                  let visible = manager.textViewportLayoutController.viewportRange,
                  tokens.allSatisfy({ editor.charRange(visible, in: manager).contains($0.location) }) else {
                throw Failure("keep the rows above and below the destination laid out during paragraph invalidation (\(phase))")
            }
            let frame = try EditorCheck.liveViewportBitmap(in: clip)
            for (token, top) in zip(tokens, layout) {
                guard let row = editor.laidOutLineBounds(at: token.location), abs(row.minY - top) < 1 else {
                    throw Failure("keep the painted row in place (\(phase), offset \(token.location))")
                }
                let rect = clip.convert(row, from: editor).offsetBy(dx: -clip.bounds.minX, dy: -clip.bounds.minY)
                let painted = (Int(rect.minY)..<Int(rect.maxY)).contains { y in
                    guard y >= 0, y < frame.pixelsHigh else { return false }
                    return (max(0, Int(rect.minX))..<min(frame.pixelsWide, Int(rect.minX) + 120)).contains { x in
                        guard let pixel = frame.colorAt(x: x, y: y) else { return false }
                        return pixel.greenComponent > pixel.redComponent + 0.14 && pixel.greenComponent > 0.35
                    }
                }
                guard painted else { throw Failure("keep the colored source rows drawn around the destination (\(phase), offset \(token.location))") }
            }
        }
        try await Task.sleep(for: .milliseconds(24))
        try checkFrame("first destination frame")
        // Replace the opening snapshot with colors for the current viewport. This
        // retires keyword styles above the viewport and regenerates those paragraphs.
        guard let highlighting = editor.syntaxHighlighting else { throw Failure("open the destination with syntax") }
        let viewportStart = above.location - 900
        let viewportEnd = below.upperBound + 900
        let colors = highlighting.treeSpansForCheck.filter { $0.start >= viewportStart && $0.end <= viewportEnd }
        highlighting.install(.init(language: .odin, analysis: .init(spans: colors, brackets: .empty), coversDocument: false))
        try await Task.sleep(for: .milliseconds(24))
        try checkFrame("after paragraph invalidation")
        releaseTokens.finish()
        try await waitForFrame("finish the destination's viewport syntax") {
            editor.syntaxHighlighting?.syntaxCoveredRangeForCheck.map { NSLocationInRange(expected.location, $0) } == true
        }
        try await Task.sleep(for: .milliseconds(24))
        try checkFrame("after installing syntax")
    }

    private static func checkFirstDraw(in app: Edit, appearance: NSAppearance.Name) async throws {
        let document = app.makeDocument()
        defer { document.window.close() }
        guard !document.window.isVisible, document.window.alphaValue == 0 else {
            throw Failure("The Rust drawing fixture must start hidden and transparent (alpha: \(document.window.alphaValue)).")
        }
        let scrollView = document.scrollView
        let clip = scrollView.contentView
        document.window.appearance = NSAppearance(named: appearance)
        let source = String(repeating: "let marker = \"sample\";\n", count: 85)
            + String(repeating: "// comment in a different viewport\n", count: 150)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Syntax display-\(UUID()).rs")
        try Data(source.utf8).write(to: url)
        let start = ContinuousClock.now
        guard try await app.openFile(url, in: document) === document else {
            throw Failure("Could not open the small syntax drawing fixture.")
        }
        document.window.layoutIfNeeded()

        // Inspect the actual first frame. Polling layout or the attribute map can hide a missed draw.
        try expectDrawnColor(in: clip, primaryChannel: 0, after: "opening the small Rust file")
        let opened = start.duration(to: .now)
        let scrollStart = ContinuousClock.now
        clip.scroll(to: NSPoint(x: 0, y: clip.documentRect.maxY - clip.bounds.height))
        scrollView.reflectScrolledClipView(clip)
        try expectDrawnColor(in: clip, primaryChannel: 1, after: "scrolling to comment lines")
        let scrolled = scrollStart.duration(to: .now)
        clip.scroll(to: .zero)
        scrollView.reflectScrolledClipView(clip)
        try expectDrawnColor(in: clip, primaryChannel: 0, after: "scrolling back to string literals")
        document.editor.selectAll(nil)
        try expectDrawnColor(in: clip, primaryChannel: 0, after: "selecting the Rust source")
        guard !document.window.isVisible else { throw Failure("Drawing the Rust fixture ordered its window onscreen.") }
        print("Syntax in the first frame of a \(source.utf8.count)-byte file: open \(opened), scroll \(scrolled).")
    }

    private static func checkSwiftDrawing(in app: Edit, requiresFirstFrame: Bool) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let warmup = directory.appending(path: "Warmup.swift")
        let target = directory.appending(path: "Target.swift")
        let source = (0..<720).map {
            "func sample\($0)(value: Int) -> Int {\n    let doubled = value * 2\n    return doubled\n}\n"
        }.joined() + String(repeating: "// comment in a different viewport\n", count: 250)
        try Data(String(repeating: "// warm up Swift\n", count: 35).utf8).write(to: warmup)
        try Data(source.utf8).write(to: target)
        let anchor = (source as NSString).range(of: "func sample300").location
        if !requiresFirstFrame {
            app.recentFiles.rememberPosition(
                EditorPosition(selections: [NSRange(location: anchor, length: 0)], horizontalOffset: 0,
                               verticalOffset: 300 * 4 * 18, topLine: .init(textOffset: anchor, offsetIntoLine: 0)),
                for: target, identity: FileIdentity.at(target)
            )
        }

        let document = app.makeDocument()
        let window = document.window
        let scroll = document.scrollView
        let clip = scroll.contentView
        window.appearance = NSAppearance(named: .darkAqua)
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
        window.orderBack(nil)
        defer { window.close() }
        guard window.isVisible, !NSApp.isActive else { throw Failure("Could not prepare a quiet Swift editor window.") }
        guard try await app.openFile(warmup, in: document) === document else {
            throw Failure("Could not open the Swift warmup fixture.")
        }

        let start = ContinuousClock.now
        for pass in 0..<(requiresFirstFrame ? 1 : 2) {
            if pass > 0 {
                guard try await app.openFile(warmup, in: document) === document else {
                    throw Failure("Could not switch away from the Swift fixture.")
                }
            }
            guard try await app.openFile(target, in: document) === document else {
                throw Failure("Could not open the Swift drawing fixture.")
            }
            let editor = document.editor
            let selection = editor.selectedRange()
            if requiresFirstFrame {
                window.layoutIfNeeded()
                try expectDrawnColor(in: clip, primaryChannel: 2, after: "opening a Swift file with a prepared viewport")
                try await waitForPaint(in: clip, language: .swift)
            } else {
                // Do not scroll, force layout, or sample the layer while the async update settles.
                try await Task.sleep(for: .milliseconds(200))
                guard try paintMatches(in: clip, language: .swift),
                      editor.capturePosition().topLine?.textOffset == anchor else {
                    throw Failure("Deferred Swift highlighting did not repaint the stationary viewport.")
                }
            }
            guard editor.string == source, editor.selectedRange() == selection,
                  !window.isDocumentEdited, editor.undoManager?.canUndo == false else {
                throw Failure("Highlighting changed the text, selection, dirty state, or undo history.")
            }
        }
        if !requiresFirstFrame {
            let editor = document.editor
            let edit = (source as NSString).range(of: "    let doubled = value * 2", range: NSRange(location: anchor, length: 100))
            let caret = NSRange(location: edit.upperBound, length: 0)
            editor.setSelectedRange(caret)
            let bounds = clip.bounds
            clip.postsBoundsChangedNotifications = true
            var moved = false
            let movement = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification,
                                                                    object: clip, queue: nil) { _ in
                MainActor.assumeIsolated { moved = moved || clip.bounds != bounds }
            }
            defer { NotificationCenter.default.removeObserver(movement) }
            editor.doCommand(by: #selector(NSTextView.insertNewline(_:)))
            try await Task.sleep(for: .milliseconds(100))
            // The first Backspace removes the generated indentation as one step.
            for _ in 0..<2 {
                editor.doCommand(by: #selector(NSTextView.deleteBackward(_:)))
                try await Task.sleep(for: .milliseconds(30))
            }
            guard !moved, clip.bounds == bounds, editor.string == source, editor.selectedRange() == caret else {
                throw Failure("Return and Backspace displaced the highlighted Swift viewport.")
            }
        }
        print("Checked color in a \(source.utf8.count)-byte Swift file at \(start.duration(to: .now)).")
        let scrollStart = ContinuousClock.now
        let comment = (source as NSString).range(of: "// comment in a different viewport", options: .backwards)
        guard let manager = document.editor.textLayoutManager else { throw Failure("Missing Swift text layout manager.") }
        document.editor.scrollRangeToVisible(comment)
        try await waitForColor(at: comment, in: manager, expected: .comment)
        document.editor.scrollRangeToVisible(comment)
        try expectDrawnColor(in: clip, primaryChannel: 1, after: "scrolling to newly visible Swift comments")
        print("Scroll to colored Swift comments: \(scrollStart.duration(to: .now)).")
    }

    private static func checkModeRepaint(in app: Edit) async throws {
        let document = app.makeDocument()
        let window = document.window
        let scroll = document.scrollView
        let clip = scroll.contentView
        window.appearance = NSAppearance(named: .darkAqua)
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
        let source = String(repeating: "// comment only in Rust\n\n# Title only in Markdown\n\n", count: 750)
        // An ordered but invisible test window gives AppKit a live backing layer.
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        guard window.isVisible, !NSApp.isActive else { throw Failure("Could not prepare the quiet syntax repaint fixture.") }
        document.editor.string = source
        window.layoutIfNeeded()

        try await waitForPaint(in: clip, language: .plainText)
        scroll.scrollToVisibleContentOrigin(NSPoint(x: 0, y: 16_000))
        try await waitForPaint(in: clip, language: .plainText)
        let origin = scroll.visibleContentOrigin
        let bounds = clip.bounds
        let frame = document.editor.frame
        clip.postsBoundsChangedNotifications = true
        let center = NotificationCenter.default
        var moved = false
        let movement = center.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: nil) { _ in
            MainActor.assumeIsolated { moved = moved || clip.bounds != bounds }
        }
        var storageChanged = false
        let storageEdit = center.addObserver(forName: NSTextStorage.didProcessEditingNotification,
                                             object: document.editor.textStorage, queue: nil) { _ in
            MainActor.assumeIsolated { storageChanged = true }
        }
        defer {
            center.removeObserver(movement)
            center.removeObserver(storageEdit)
        }

        document.setSyntaxLanguage(.rust)
        try await waitForPaint(in: clip, language: .rust)
        for enabled in [false, true] {
            document.toggleHighlighting(.treeSitter)
            try await waitForPaint(in: clip, language: enabled ? .rust : .plainText)
        }
        document.setSyntaxLanguage(.markdown)
        try await waitForPaint(in: clip, language: .markdown)
        document.setSyntaxLanguage(.rust)
        document.setSyntaxLanguage(.plainText)
        try await waitForPaint(in: clip, language: .plainText)
        try await Task.sleep(for: .milliseconds(100))
        guard try paintMatches(in: clip, language: .plainText),
              scroll.visibleContentOrigin == origin, document.editor.frame == frame,
              document.editor.string == source, !moved, !storageChanged else {
            throw Failure("Changing syntax colors edited the text storage or moved the live viewport.")
        }
    }

    private static func waitForPaint(in clip: NSClipView, language: SyntaxLanguage) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        repeat {
            if try paintMatches(in: clip, language: language) { return }
            try await Task.sleep(for: .milliseconds(16))
        } while ContinuousClock.now < deadline
        throw Failure("Switching to \(language.displayName) did not repaint the visible glyphs.")
    }

    private static func paintMatches(in clip: NSClipView, language: SyntaxLanguage) throws -> Bool {
        let bounds = clip.bounds
        guard let layer = clip.layer?.presentation() ?? clip.layer else { return false }
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(bounds.width), pixelsHigh: Int(bounds.height),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { throw Failure("Could not inspect the editor's live backing layer.") }
        bitmap.size = bounds.size
        guard let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else {
            throw Failure("Could not create the live syntax graphics context.")
        }
        let context = graphics.cgContext
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1, y: -1)
        context.translateBy(x: -layer.bounds.minX, y: -layer.bounds.minY)
        // Rendering the presentation layer samples the current pixels without requesting display.
        layer.render(in: context)

        var hasText = false
        var hasGreen = false
        var hasBlue = false
        for y in stride(from: 48, to: min(220, bitmap.pixelsHigh), by: 3) {
            for x in stride(from: 8, to: min(240, bitmap.pixelsWide), by: 3) {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if color.greenComponent - max(color.redComponent, color.blueComponent) > 0.1 { hasGreen = true }
                if color.blueComponent - max(color.redComponent, color.greenComponent) > 0.1 { hasBlue = true }
                if min(color.redComponent, color.greenComponent, color.blueComponent) > 0.64 { hasText = true }
            }
        }
        switch language {
        case .rust: return hasGreen
        case .markdown, .swift: return hasBlue && !hasGreen
        default: return hasText && !hasGreen && !hasBlue
        }
    }

    private static func expectDrawnColor(in clip: NSClipView, primaryChannel: Int, after action: String) throws {
        let bounds = clip.bounds
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(bounds.width), pixelsHigh: Int(bounds.height),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { throw Failure("Could not capture the editor viewport.") }
        bitmap.size = bounds.size
        clip.cacheDisplay(in: bounds, to: bitmap)
        guard let pixels = bitmap.bitmapData else { throw Failure("No viewport pixels were drawn.") }
        let otherChannel = (primaryChannel + 1) % 3
        let thirdChannel = (primaryChannel + 2) % 3
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<min(300, bitmap.pixelsWide) {
                let offset = y * bitmap.bytesPerRow + x * 4
                let color = Int(pixels[offset + primaryChannel])
                if color - Int(pixels[offset + otherChannel]) > 32,
                   color - Int(pixels[offset + thirdChannel]) > 32 { return }
            }
        }
        throw Failure("Missing syntax color in the first frame after \(action).")
    }

    private static func checkScrolling(document: DocumentWindow, manager: NSTextLayoutManager,
                                       language: SyntaxLanguage) async throws {
        let editor = document.editor
        document.window.appearance = NSAppearance(named: .darkAqua)
        guard let highlighting = editor.syntaxHighlighting else { throw Failure("Missing scroll syntax highlighting.") }
        let usesZig = language == .zig || language == .markdown
        let count = usesZig ? 8_000 : 2_400
        let declaration = usesZig ? "test \"scroll\" {\n" : "fn main() {\n"
        let binding = usesZig ? "const" : "let"
        let lines = (0..<count).map { "    \(binding) token_\($0) = \"sample\"; // comment \($0)\n" }
        let block = declaration + lines.joined() + "}\n"
        let input = language == .markdown ? "```zig\n" + block + "```\n" : block
        let text = input as NSString
        // Use a different mode first so the full-buffer installation requests an immediate result.
        document.setSyntaxLanguage(.plainText)
        editor.string = input
        editor.didChangeText()
        func token(on line: Int) -> NSRange {
            let marker = text.range(of: "token_\(line) = ")
            return NSRange(location: marker.upperBound, length: 8)
        }
        let openingToken = token(on: 0)
        editor.scrollRangeToVisible(openingToken)
        manager.textViewportLayoutController.layoutViewport()
        let start = ContinuousClock.now
        document.setSyntaxLanguage(language)
        try await waitForColor(at: openingToken, in: manager, expected: .string)
        let initial = start.duration(to: .now)
        print("Syntax first visible color in \(text.length) UTF-16 units: \(initial).")

        // Check each jump before the run loop can start a new background viewport query.
        let destination = count / 3
        for line in [count / 2, count - 30, 40, count / 2, destination] {
            let range = token(on: line)
            editor.scrollRangeToVisible(range)
            manager.textViewportLayoutController.layoutViewport()
            guard let viewport = manager.textViewportLayoutController.viewportRange,
                  NSLocationInRange(range.location, editor.charRange(viewport, in: manager)) else {
                throw Failure("The test scroll did not reach source line \(line).")
            }
            do {
                try requireGlyphColors(in: range, document: document, expected: .string)
            } catch {
                throw Failure("First \(language.displayName) scroll frame at line \(line): \(error.localizedDescription)")
            }
            guard highlighting.isInCommentOrString(at: range.location) else {
                throw Failure("Language assistance could not recognize the string painted on line \(line).")
            }
        }

        let scrolled = token(on: destination)
        guard let middle = editor.textRange(NSRange(location: scrolled.location + 2, length: 2), in: manager) else {
            throw Failure("Missing the middle of the scrolled string.")
        }
        manager.removeRenderingAttribute(.foregroundColor, for: middle)
        manager.textViewportLayoutController.layoutViewport()
        try requireGlyphColors(in: scrolled, document: document, expected: .string)
        highlighting.displaySemanticForCheck([SyntaxSpan(start: scrolled.location, end: scrolled.upperBound, color: .number)])
        manager.textViewportLayoutController.layoutViewport()
        try requireGlyphColors(in: scrolled, document: document, expected: .number)
        highlighting.displaySemanticForCheck([])
        manager.textViewportLayoutController.layoutViewport()
        try requireGlyphColors(in: scrolled, document: document, expected: .string)

        // Edit the newly exposed viewport before the deferred update can publish its colors.
        highlighting.expireForegroundParseForCheck = true
        defer { highlighting.expireForegroundParseForCheck = false }
        var editedToken = token(on: destination)
        let caret = NSRange(location: editedToken.location - 1, length: 0)
        editor.setSelectedRange(caret)
        editor.insertText(" ", replacementRange: caret)
        guard editor.string == text.replacingCharacters(in: caret, with: " ") else {
            throw Failure("The fast scroll fixture did not insert the space.")
        }
        editedToken.location += 1
        manager.textViewportLayoutController.layoutViewport()
        try requireGlyphColors(in: editedToken, document: document, expected: .string)
        try await waitForFrame("install the tree query after scrolling and editing \(language.displayName)") {
            highlighting.syntaxCoveredRangeForCheck.map { NSIntersectionRange($0, editedToken) } == editedToken
        }

        var hold = true
        var waiting = false
        highlighting.beforeInstallTreeTokensForCheck = {
            waiting = true
            defer { waiting = false }
            while hold && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(3)) }
        }
        defer {
            hold = false
            highlighting.beforeInstallTreeTokensForCheck = nil
        }
        editor.scrollRangeToVisible(token(on: 40))
        manager.textViewportLayoutController.layoutViewport()
        try await waitForFrame("hold a query for a different scroll position") { waiting }
        editor.scrollRangeToVisible(editedToken)
        manager.textViewportLayoutController.layoutViewport()
        hold = false
        try await waitForFrame("complete the superseded scroll query") { !waiting }
        try requireGlyphColors(in: editedToken, document: document, expected: .string)
    }

    static func renderingForeground(at offset: Int, in manager: NSTextLayoutManager) -> NSColor? {
        guard offset != NSNotFound, let location = manager.location(manager.documentRange.location, offsetBy: offset) else { return nil }
        var foreground: NSColor?
        manager.enumerateRenderingAttributes(from: location, reverse: false) { _, attributes, range in
            if range.contains(location) { foreground = attributes[.foregroundColor] as? NSColor }
            return false
        }
        return foreground
    }

    static func waitForColor(at token: NSRange, in manager: NSTextLayoutManager,
                             expected: SyntaxColor? = nil) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        repeat {
            manager.textViewportLayoutController.layoutViewport()
            if let foreground = renderingForeground(at: token.location, in: manager),
               foreground == expected?.nativeColor || (expected == nil && foreground != .textColor) { return }
            try await Task.sleep(for: .milliseconds(10))
        } while ContinuousClock.now < deadline
        throw Failure("TextKit did not render syntax at offset \(token.location).")
    }

    private nonisolated static func checkGrammars() throws {
        // A distant heading still fits the foreground query budget once the Markdown tree is ready.
        let line = String(repeating: "source text ", count: 144) + "\n"
        let large = "# Initial\n\n```\n" + String(repeating: line, count: 4_500) + "```\n\n# Tail\n"
        let tail = (large as NSString).range(of: "# Tail", options: .backwards)
        guard let tree = SyntaxEngine.Tree(source: large, language: .markdown, previous: nil),
              tree.highlights(in: NSRange(location: 0, length: 9)) != nil,
              (0..<3).contains(where: { _ in
                  tree.highlights(in: tail, deadline: .now + .milliseconds(4))?.contains(where: { $0.color == .markup }) == true
              }) else {
            throw Failure("The ready Markdown tree could not paint a distant heading within the scroll query budget.")
        }
        let leanComment = "-- `n ⊩ [ℳ] A` means `A` is true at timestamp `n`"
        let fixtures: [(SyntaxLanguage, String, String, SyntaxColor)] = [
            (.c, "int main(void) { return 0; }", "return", .keyword),
            (.cpp, "namespace shapes { class Circle {}; }", "Circle", .type),
            (.cpp, "#include <stdint.h>\n", "<stdint.h>", .string),
            (.cpp, "typedef void (*FixtureCallback)(uint32_t value);", "typedef", .keyword),
            (.clojure, "{:deps {:lib \"1.2\"} :count 2}", ":deps", .keyword),
            (.css, ".card { color: red; }", "color", .property),
            (.erlang, "greet() -> \"hello\".", "greet", .function),
            (.go, "package shapes\nfunc area() int { return 1 }", "area", .function),
            (.html, "<section class=\"card\">Hi</section>", "section", .markup),
            (.javascript, "const name = \"Edit\";", "\"Edit\"", .string),
            (.javascriptJSX, "const card = <section />;", "section", .markup),
            (.json, "{ /* comment */ \"name\": \"Edit\" }", "\"name\"", .property),
            (.lean, "theorem café : True := by trivial", "café", .function),
            (.lean, "def lemma (n : Nat) := n", "lemma", .function),
            (.lean, "def qualified.name! : Nat := 0x2A", "qualified.name!", .function),
            (.lean, "def ask? : Bool := true", "ask?", .function),
            (.lean, "def «name with spaces» := 1", "«name with spaces»", .function),
            (.lean, "abbrev Alias := Nat", "Alias", .function),
            (.lean, "axiom assume : Prop", "assume", .function),
            (.lean, "opaque hidden : Nat := 44", "hidden", .function),
            (.lean, "instance mine : Inhabited Nat where default := 0", "mine", .function),
            (.lean, "structure Box where value : Nat", "Box", .type),
            (.lean, "@[simp] theorem yes : True := trivial", "simp", .keyword),
            (.lean, "attribute [simp] yes", "simp", .keyword),
            (.lean, ###"def literal := r##"a " quote"##"###, ###"r##"a " quote"##"###, .string),
            (.lean, #"def text := s!"{ { value := 42 } } tail""#, "tail", .string),
            (.lean, "def text := 'λ'", "'λ'", .string),
            (.lean, "def text := \"open\\\"still", "still", .string),
            (.lean, "/- outer /- done -/ sorry", "sorry", .comment),
            (.lean, "a ⋆⊩[ℳ] b\n#check 1.2e-3", "1.2e-3", .number),
            (.lean, "example : True := sorry", "sorry", .proofPlaceholder),
            (.lean, "example : True := by sorry", "sorry", .proofPlaceholder),
            (.lean, "example : True := by admit", "admit", .proofPlaceholder),
            (.lean, "def «admit» (n : Nat) := n", "«admit»", .function),
            (.markdown, "```lean\nexample : True := by admit\n```", "admit", .proofPlaceholder),
            (.lean, "def sorryCount (n : Nat) := n", "sorryCount", .function),
            (.lean, "def text := \"sorry admit\"", "sorry admit", .string),
            (.lean, "-- sorry admit", "sorry admit", .comment),
            (.lean, leanComment, "`n ⊩ [ℳ] A`", .string),
            (.lean, leanComment, " means ", .comment),
            (.lean, leanComment, "`A`", .string),
            (.lean, leanComment, "`n`", .string),
            (.lean, "/-- See ``a ` b``. -/", "``a ` b``", .string),
            (.lean, "/-! `open\nclose` -/", "open\nclose", .comment),
            (.lean, #"-- \`literal\` and `unfinished"#, "literal", .comment),
            (.markdown, "```lean\n/- See `𝕡` -/\n```", "`𝕡`", .string),
            (.lean, "def identity (α : Type) := α", "identity", .function),
            (.lean, "def text := \"∃ café 🦜\"", "\"∃ café 🦜\"", .string),
            (.lean, "def n := 0x2A", "0x2A", .number),
            (.lean, "/- a /- b -/ still a comment -/\n#check Nat", "still a comment", .comment),
            (.markdown, "```lean4\ntheorem café : True := by trivial\n```", "café", .function),
            (.lua, "local function greet() return 1 end", "greet", .function),
            (.makefile, ".PHONY: all\n", ".PHONY", .function),
            (.makefile, "%.o: %.c | build\n", "%.c", .string),
            (.makefile, "SRC := $(wildcard src/*.c)\n", "SRC", .property),
            (.makefile, "SRC := $(wildcard src/*.c)\n", "wildcard", .function),
            (.makefile, "SRC := abc\\#def # café\n", "# café", .comment),
            (.makefile, "SRC := abc\\#def # café\n", "abc\\#def", .string),
            (.makefile, "-include deps.mk\n", "-include", .control),
            (.makefile, "ifdef DEBUG\nall:\nendif\n", "ifdef", .control),
            (.makefile, "all:\n\t@$(CC) -c $< -o $@\n", "$(CC)", .property),
            (.makefile, "all:\n\t@$(CC) -c $< -o $@\n", "$@", .property),
            (.makefile, "all: | build\n\t@echo $|\n", "$|", .property),
            (.makefile, "all: ; @printf '%s' \\\n\t'café'\n", "'café'", .string),
            (.makefile, "all:\n\t@echo \"$$HOME\"\n", "HOME", .property),
            (.makefile, "all:\n\t@echo $$(date) \"$@ $$HOME\"\n", "date", .function),
            (.makefile, "all:\n\t@echo $$(date) \"$@ $$HOME\"\n", "$@", .property),
            (.makefile, "HERE := $(shell pwd)\n", "pwd", .function),
            (.markdown, "```make\nall: ; echo ok\n```\n", "all", .function),
            (.markdown, "# Edit\n\n**Bold**\n\n```rs\nfn main() {}\n```\n", "main", .function),
            (.markdown, "# Edit ###\n", "# Edit ###", .markup),
            (.markdown, "| `Head` | Name |\n| --- | --- |\n| `cell` | Example |\n", "`Head`", .markup),
            (.markdown, "| `Head` | Name |\n| --- | --- |\n| `cell` | Example |\n", "`cell`", .markup),
            (.markdown, "<!-- open\n\n# Hidden\n", "<!-- open\n\n# Hidden\n", .comment),
            (.markdown, "Text <!-- open\n\n# Hidden\n\n```rs\nfn main() {}\n```\n", "# Hidden\n\n```rs\nfn main() {}\n```\n", .comment),
            (.markdown, "Text <!-- closed -->\n\n# Visible\n", "# Visible", .markup),
            (.markdown, "Code `<!-- literal`\n\n# Visible\n", "# Visible", .markup),
            (.markdown, "```text\n<!-- literal\n```\n\n# Visible\n", "# Visible", .markup),
            (.markdown, "```objective-c++\n@interface Widget\n@end\n```\n", "@interface", .keyword),
            (.objectiveC, "@interface Widget\n- (void)update:(id)value;\n@end\n", "update", .function),
            (.objectiveC, "id title(void) { return @\"Edit\"; }", "@\"Edit\"", .string),
            (.objectiveCPP, "namespace ui { template <typename T> class Box {}; }\n@interface Widget\n@end\n", "template", .keyword),
            (.objectiveCPP, "namespace ui { int run() { return [Widget count]; } }", "count", .function),
            (.odin, "package shapes\n\nArea :: proc(n: f64) -> f64 { return n }\n", "proc", .keyword),
            (.odin, "package shapes\n\nArea :: proc(n: f64) -> f64 { return n }\n", "Area", .function),
            (.odin, "package shapes\n\nArea :: proc(n: f64) -> f64 { return n }\n", "f64", .type),
            (.odin, "package shapes\n\nArea :: proc(n: f64) -> f64 { return n }\n", "return", .control),
            (.odin, "package shapes\n\nimport \"core:fmt\"\nmain :: proc() { fmt.println(\"café 🦜\") }\n", "\"café 🦜\"", .string),
            (.odin, "package shapes\n\nCallback :: #type proc(n: int) -> int\n", "Callback", .type),
            (.odin, "package shapes\n\npending :: proc(n: int) -> int {\n    return", "pending", .function),
            (.odin, "package shapes\n\n/* outer /* nested */ still a comment */\n", "still a comment", .comment),
            (.odin, "proc \"", "\"", .control),
            (.odin, "f :: proc \"cust", "\"cust", .control),
            (.odin, "f :: proc /* ABI */\n \"c\" () {}", "\"c\"", .control),
            (.odin, "callback_proc :: \"", "\"", .string),
            (.odin, "callback_proc \"", "\"", .string),
            (.odin, "foo() '", "'", .string),
            (.odin, "\"", "\"", .string),
            (.odin, "'", "'", .string),
            (.odin, "text :: \"left\\\"right\nnext :: 42", "\"left\\\"right", .string),
            (.odin, "text :: \"left\\\"right\nnext :: 42", "42", .number),
            (.odin, "r :: '\\''\nnext :: 42", "'\\''", .string),
            (.odin, "text :: \"\"\"\nproc \"\nthird line", "third line", .string),
            (.odin, "text :: `proc \" ' still raw", "still raw", .string),
            (.odin, "/*\" proc \" ' still a comment", "still a comment", .comment),
            (.markdown, "```odin\npackage shapes\nArea :: proc() {}\n```\n", "Area", .function),
            (.python, "def greet():\n    return 1\n", "greet", .function),
            (.ruby, "def greet\n  'hello'\nend", "greet", .function),
            (.ruby, "\"", "\"", .string),
            (.ruby, "\"hello\ndef fn", "\"hello\ndef fn", .string),
            (.ruby, "puts 'hello\ndef fn", "'hello\ndef fn", .string),
            (.ruby, "%q(hello\ndef fn", "%q(hello\ndef fn", .string),
            (.ruby, #""escaped \"# + "\n" + "def fn", "def fn", .string),
            (.ruby, #""escape\"#, #""escape\"#, .string),
            (.ruby, "\"hello #{name}\ndef fn", "def fn", .string),
            (.ruby, "\"hello #{name}\ndef fn", "name", .function),
            (.ruby, "\"hello\"\ndef fn\nend", "def", .keyword),
            (.rust, "fn main() { let café = \"🦜\"; }", "\"🦜\"", .string),
            (.shell, "greet() { echo hello; }", "greet", .function),
            (.solidity, "contract Counter { function get() public pure returns (uint) { return 1; } }", "get", .function),
            (.solidity, "contract Counter { string s = unicode\"café 🦜\nuint value = 42; }", "\"café 🦜", .string),
            (.solidity, "contract Counter { string s = unicode\"café 🦜\nuint value = 42; }", "uint", .type),
            (.solidity, "contract Counter { /* unclosed\nuint value = 42; }", "uint value = 42; }", .comment),
            (.solidity, #"contract Counter { string s = "/* literal */ // text"; uint n = 42; }"#, "42", .number),
            (.markdown, "```solidity\ncontract Counter { bytes s = hex\"b\nuint n = 42; }\n```\n", "hex\"b", .string),
            (.swift, "func greet() -> String { return \"hello\" }", "greet", .function),
            (.toml, "title = \"Edit\"", "title", .property),
            (.typescript, "type Shape = { radius: number };", "Shape", .type),
            (.tsx, "const card = <section />;", "section", .markup),
            (.yaml, "name: Edit\n", "name", .property),
            (.zig, ".{ .version = \"0.1.0\" }", "version", .property),
            (.zig, ".{ .version = \"0.1.0\", .id = 0x0123456789abcdef }", "\"0.1.0\"", .string),
            (.zig, "const value = \"", "\"", .string),
            (.zig, "const value = \"hello", "\"hello", .string),
            (.zig, "\"hello\nconst next = 1;", "\"hello", .string),
            (.zig, "\"hello\nconst next = 1;", "const", .keyword),
            (.zig, ".{ .name = \"hello", "\"hello", .string),
            (.zig, #"const s = "escaped \" tail"#, #""escaped \" tail"#, .string),
            (.zig, #"const s = "escape\"#, #""escape\"#, .string),
            (.zig, "fn use(arg: u32) void {}", "u32", .type),
            (.zig, #"const @"quoted\nname" = "ordinary\ntext";"#, #""ordinary\ntext""#, .string),
        ]
        for (mode, source, text, color) in fixtures {
            let token = (source as NSString).range(of: text)
            guard let spans = SyntaxEngine.spans(in: source, language: mode),
                  spans.contains(where: { $0.start <= token.location && $0.end >= NSMaxRange(token) && $0.color == color }) else {
                throw Failure("Missing \(mode.displayName) capture for \(text).")
            }
        }
        for source in ["lemma unregistered", "admit cases trivial true simp", "obj.sorry «admit» sorry₁ theorem' #evalNext"] {
            guard let spans = SyntaxEngine.spans(in: source, language: .lean), spans.isEmpty else {
                throw Failure("Lean's base grammar guessed a role in \(source).")
            }
        }
        for source in [#"const @"open"#, #"const @"escape\"#, #"// "comment"#] {
            guard let spans = SyntaxEngine.spans(in: source, language: .zig), !spans.contains(where: { $0.color == .string }) else {
                throw Failure("Recovered Zig string highlighting leaked into \(source).")
            }
        }
        for literal in ["null", "undefined", "unreachable", "true", "false"] {
            let source = "const value = \(literal);"
            let token = (source as NSString).range(of: literal)
            guard let spans = SyntaxEngine.spans(in: source, language: .zig),
                  spans.contains(where: { $0.start == token.location && $0.end == token.upperBound && $0.color == .control }) else {
                throw Failure("Missing Zig keyword literal color for \(literal).")
            }
        }
        let zigSource = #"""
            const std = @import("module");
            const MAX_SIZE = 32;
            const Record = struct { field: u32, null: f80 };
            const Tuple = struct { TupleItem, TupleItem };
            const KnownTuple = struct { u8, bool };
            const Explicit: type = struct {};
            const Options = enum { One, @"two words", true };
            const Variant = union(enum) { empty, tagged: c_char };
            const Faults = error{ Declared };
            const missing = error.Missing;
            const frameType = anyframe->void;
            const frameValue = anyframe;
            const ByteSlice = []const u8;
            const unresolved: UnknownType = struct {};
            const unknownSlice = []UnknownType;
            const claimedType: type = 21;
            const @"quoted\nname" = "ordinary\ntext";
            var Counter: u32 = 0;
            var usingnamespace = 42;
            var async = 1;
            var await = 2;
            extern "c" fn variadic(ordinaryParam: c_int, ...) void;
            fn declare(comptime TypeParam: type, someInt: u32, zeroBit: u0, obj: InputType) void {
                _ = obj.Member;
                _ = obj.size;
                _ = obj.c_char;
                _ = .looseTag;
                _ = Record{ .designator = 1 };
                callee();
                obj.callback();
                blockName: { break :breakTarget; }
            }
            """#
        guard let zigSpans = SyntaxEngine.spans(in: zigSource, language: .zig) else {
            throw Failure("Missing Zig Tree-sitter captures.")
        }
        let source = zigSource as NSString
        let coloredTokens: [(String, SyntaxColor)] = [
            ("@import", .function),
            ("Record", .type), ("KnownTuple", .type), ("Explicit", .type), ("Options", .type), ("Variant", .type), ("Faults", .type),
            ("Declared", .type), ("Missing", .type), ("f80", .type), ("c_char", .type), ("ByteSlice", .type),
            ("TypeParam", .type), ("u0", .type), ("...", .type),
            ("field", .property), ("null", .property), ("One", .property), (#"@"two words""#, .property),
            ("true", .property), ("empty", .property), ("tagged", .property), ("designator", .property),
            ("ordinaryParam", .property), ("someInt", .property), ("zeroBit", .property),
            ("blockName", .control), ("breakTarget", .control), ("anyframe", .keyword),
        ]
        for (spelling, color) in coloredTokens {
            let token = source.range(of: spelling)
            guard zigSpans.contains(where: { $0.start == token.location && $0.end == token.upperBound && $0.color == color }) else {
                throw Failure("Expected Zig Tree-sitter color \(color) for \(spelling).")
            }
        }
        let standaloneFrame = source.range(of: "anyframe", options: .backwards)
        guard zigSpans.contains(where: { $0.start == standaloneFrame.location && $0.end == standaloneFrame.upperBound && $0.color == .type }) else {
            throw Failure("Expected the standalone Zig anyframe type color.")
        }
        for name in ["std", "MAX_SIZE", "Counter", "Member", "size", "looseTag", "obj.c_char", "Tuple", "TupleItem",
                     #"@"quoted\nname""#, "usingnamespace", "async", "await", "declare", "obj", "InputType", "callee",
                     "callback", "unresolved", "UnknownType", "unknownSlice", "claimedType"] {
            let token = source.range(of: name)
            guard token.location != NSNotFound,
                  !zigSpans.contains(where: { $0.start < token.upperBound && $0.end > token.location }) else {
                throw Failure("Expected an uncolored Zig identifier for \(name).")
            }
        }
        let names: [(String, SyntaxLanguage)] = [
            ("main.RS", .rust), ("widget.test.ts", .typescript), ("widget.tsx", .tsx),
            ("tsconfig.json", .json), (".zshrc", .shell), ("Cargo.lock", .toml),
            ("Gemfile", .ruby), ("library.h", .cpp), ("Counter.t.sol", .solidity),
            ("Makefile", .makefile), ("makefile", .makefile), ("GNUmakefile", .makefile),
            ("OCamlMakefile", .makefile), ("Makefile.am", .makefile), ("Makefile.in", .makefile),
            ("rules.MK", .makefile), ("project.mak", .makefile), ("build.make", .makefile),
            ("Emakefile", .erlang), ("CMakeLists.txt", .plainText),
            ("widget.c", .c), ("widget.cc", .cpp), ("widget.M", .objectiveC), ("widget.mm", .objectiveCPP),
            ("lakefile.lean", .lean), ("Proof.LEAN", .lean),
            ("build.zig.zon", .zig), ("main.odin", .odin), ("example.ODIN", .odin),
            ("app.app.src", .erlang), ("rebar.config", .erlang),
            ("deps.edn", .clojure), ("extensionless", .plainText)
        ]
        for (name, language) in names {
            guard SyntaxLanguage.detected(at: URL(fileURLWithPath: name)) == language else {
                throw Failure("Unexpected syntax mode for \(name).")
            }
        }
    }
}
