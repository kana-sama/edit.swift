import Darwin
import EditSyntaxABI
import Foundation

enum SyntaxColor: Sendable, Hashable, CaseIterable {
    case plain, keyword, proofPlaceholder, control, type, function, string, number, comment, property, markup, attribute
    case bracket1, bracket2, bracket3, unexpectedBracket

    fileprivate var priority: Int {
        switch self {
        case .bracket1, .bracket2, .bracket3, .unexpectedBracket: 4
        case .plain: 0
        case .property, .attribute, .function, .control: 3
        case .comment, .markup, .type: 2
        case .keyword, .proofPlaceholder, .string, .number: 1
        }
    }

    init?(capture: String) {
        switch capture {
        case "keyword.placeholder":
            self = .proofPlaceholder
        case "string.special.key":
            self = .property
        case let name where name.hasPrefix("keyword.control"), let name where name.hasPrefix("keyword.directive"):
            self = .control
        default:
            switch capture.split(separator: ".").first {
            case "keyword", "constant", "boolean", "operator":
                self = .keyword
            case "include", "conditional", "repeat", "exception", "preproc", "directive":
                self = .control
            case "type", "namespace", "module", "constructor":
                self = .type
            case "function", "method":
                self = .function
            case "string", "character", "escape":
                self = .string
            case "number", "float":
                self = .number
            case "comment":
                self = .comment
            case "property", "field", "symbol":
                self = .property
            case "tag":
                self = capture.hasPrefix("tag.attribute") ? .attribute : .markup
            case "heading", "title", "emphasis", "strong", "text", "markup":
                self = .markup
            case "attribute":
                self = .attribute
            default:
                return nil
            }
        }
    }
}

struct SyntaxSpan: Sendable {
    let start: Int
    let end: Int
    let color: SyntaxColor
    var isKeyword = false
    var provisional = false
    var embeddedLanguage: SyntaxLanguage? = nil
    var isOdinImportPath = false

    var range: NSRange { NSRange(location: start, length: end - start) }
}

struct SyntaxSnapshot: Sendable {
    let language: SyntaxLanguage
    let analysis: SyntaxAnalysis
    var bracketIndex: BracketMatching? = nil
    let coversDocument: Bool
    var tree: SyntaxEngine.Tree? = nil
    var coveredRange: NSRange? = nil
}

struct SyntaxAnalysis: Sendable {
    let spans: [SyntaxSpan]
    let brackets: BracketSyntax.Context

    static let empty = Self(spans: [], brackets: .empty)
}

enum SyntaxEngine {
    private final class Captures {
        private struct Style {
            let color: SyntaxColor
            let isKeyword: Bool
            let isOdinImportPath: Bool
        }

        var values: [SyntaxSpan] = []
        var excluded: [NSRange] = []
        var languages: [BracketSyntax.EmbeddedLanguage] = []
        private var styles: [UnsafePointer<CChar>: Style?] = [:]
        private var grammarStack: [SyntaxLanguage?] = []
        private let deadline: ContinuousClock.Instant?

        init(deadline: ContinuousClock.Instant? = nil) {
            self.deadline = deadline
        }

        var cancelled: Bool { Task.isCancelled || deadline.map { ContinuousClock.now >= $0 } == true }

        func append(start: UInt32, end: UInt32, name: UnsafePointer<CChar>) {
            let style: Style?
            if let cached = styles[name] {
                style = cached
            } else {
                let capture = String(cString: name)
                style = SyntaxColor(capture: capture).map {
                    let category = capture.split(separator: ".").first
                    let isKeyword = (category == "keyword" || category == "conditional" || category == "repeat"
                        || category == "exception" || category == "include" || category == "directive")
                        && !capture.hasSuffix(".label") && !capture.hasSuffix(".ternary")
                    return Style(color: $0, isKeyword: isKeyword, isOdinImportPath: capture == "string.odin-import")
                }
                styles.updateValue(style, forKey: name)
            }
            if let style {
                values.append(SyntaxSpan(start: Int(start), end: Int(end), color: style.color,
                                         isKeyword: style.isKeyword, embeddedLanguage: grammarStack.last ?? nil,
                                         isOdinImportPath: style.isOdinImportPath))
            }
        }

        func enterOrLeaveGrammar(_ name: UnsafePointer<CChar>?) {
            if let name {
                let raw = String(cString: name)
                grammarStack.append(raw == "markdown-inline" ? .markdown : SyntaxLanguage(rawValue: raw))
            } else {
                grammarStack.removeLast()
            }
        }

        func appendBracket(start: UInt32, end: UInt32, name: UnsafePointer<CChar>?) {
            guard start < end else { return }
            let range = NSRange(location: Int(start), length: Int(end - start))
            if let name {
                if let language = SyntaxLanguage(rawValue: String(cString: name)) {
                    languages.append(.init(range: range, language: language))
                }
            } else {
                excluded.append(range)
            }
        }

        func bracketContext() -> BracketSyntax.Context {
            var merged: [NSRange] = []
            for range in excluded.sorted(by: { $0.location < $1.location }) {
                if let previous = merged.last, range.location <= previous.upperBound {
                    merged[merged.count - 1] = NSUnionRange(previous, range)
                } else {
                    merged.append(range)
                }
            }
            return .init(ignoredRanges: merged, embeddedLanguages: languages)
        }
    }

    private static let captureBracket: EditSyntaxCapture = { context, start, end, name in
        guard let context else { return }
        Unmanaged<Captures>.fromOpaque(context).takeUnretainedValue().appendBracket(start: start, end: end, name: name)
    }

    // The signed library is loaded only when the first supported file needs highlighting.
    // The handle is intentionally kept for the process lifetime with the function pointer.
    nonisolated(unsafe) private static let library: UnsafeMutableRawPointer? = {
        let module = String(reflecting: SyntaxEngine.self).prefix(while: { $0 != "." })
        let filename = "lib\(module)Syntax.dylib"
        guard let directory = Bundle.main.privateFrameworksURL,
              let handle = dlopen(directory.appending(path: filename).path, RTLD_LOCAL | RTLD_NOW | RTLD_FIRST) else {
            return nil
        }
        return handle
    }()

    private static let analyze: EditSyntaxAnalyze? = {
        guard let library, let entry = dlsym(library, "edit_syntax_analyze_v1") else { return nil }
        return unsafeBitCast(entry, to: EditSyntaxAnalyze.self)
    }()

    private static let treeAPI: (project: EditSyntaxTreeProject, parse: EditSyntaxTreeParse,
                                 query: EditSyntaxTreeQuery, release: EditSyntaxTreeRelease)? = {
        guard let library, let project = dlsym(library, "edit_syntax_tree_project_v1"),
              let parse = dlsym(library, "edit_syntax_tree_parse_v2"),
              let query = dlsym(library, "edit_syntax_tree_query_v2"),
              let release = dlsym(library, "edit_syntax_tree_release_v1") else { return nil }
        return (unsafeBitCast(project, to: EditSyntaxTreeProject.self), unsafeBitCast(parse, to: EditSyntaxTreeParse.self),
                unsafeBitCast(query, to: EditSyntaxTreeQuery.self), unsafeBitCast(release, to: EditSyntaxTreeRelease.self))
    }()

    private static let readZigTests: EditZigTests? = {
        guard let library, let entry = dlsym(library, "edit_zig_tests_v3") else { return nil }
        return unsafeBitCast(entry, to: EditZigTests.self)
    }()

    private static let readRubyStatements: EditRubyStatements? = {
        guard let library, let entry = dlsym(library, "edit_ruby_statements_v1") else { return nil }
        return unsafeBitCast(entry, to: EditRubyStatements.self)
    }()

    private static let readOdinRuns: EditOdinRuns? = {
        guard let library, let entry = dlsym(library, "edit_odin_runs_v2") else { return nil }
        return unsafeBitCast(entry, to: EditOdinRuns.self)
    }()

    static func supportsIncremental(_ language: SyntaxLanguage) -> Bool {
        language != .plainText && treeAPI != nil && queries != nil
    }

    // The native entry points copy the immutable tree before editing or querying it.
    final class Tree: @unchecked Sendable {
        let language: SyntaxLanguage
        private let units: [UInt16]
        private let tree: UnsafeMutableRawPointer
        var length: Int { units.count }

        private init(language: SyntaxLanguage, units: [UInt16], tree: UnsafeMutableRawPointer) {
            self.language = language
            self.units = units
            self.tree = tree
        }

        convenience init?(source: String, language: SyntaxLanguage, previous: Tree?, prefix: Int = 0, suffix: Int = 0,
                          deadline: ContinuousClock.Instant? = nil) {
            guard deadline.map({ ContinuousClock.now < $0 }) ?? true else { return nil }
            let units = Array(source.utf16)
            let projected: Tree?
            if let previous, previous.language == language {
                guard let result = previous.projected(on: units, prefix: prefix, suffix: suffix, deadline: deadline) else {
                    return nil
                }
                projected = result
            } else {
                projected = nil
            }
            guard let tree = Self.parse(language: language, units: units, previous: projected, deadline: deadline) else {
                return nil
            }
            self.init(language: language, units: units, tree: tree)
        }

        func projected(on source: String, prefix: Int, suffix: Int, deadline: ContinuousClock.Instant) -> Tree? {
            projected(on: Array(source.utf16), prefix: prefix, suffix: suffix, deadline: deadline)
        }

        private func projected(on units: [UInt16], prefix: Int, suffix: Int, deadline: ContinuousClock.Instant?) -> Tree? {
            guard let api = treeAPI, let count = UInt32(exactly: units.count),
                  let prefix = UInt32(exactly: prefix), let suffix = UInt32(exactly: suffix),
                  deadline.map({ ContinuousClock.now < $0 }) ?? true else { return nil }
            let sink = Captures(deadline: deadline)
            let context = Unmanaged.passUnretained(sink).toOpaque()
            let previousCount = UInt32(self.units.count)
            let projected = withExtendedLifetime(sink) {
                self.units.withUnsafeBufferPointer { old in
                    units.withUnsafeBufferPointer { new in
                        guard let oldBuffer = old.baseAddress, let newBuffer = new.baseAddress else { return nil as UnsafeMutableRawPointer? }
                        return api.project(UnsafeRawPointer(tree), oldBuffer, previousCount, newBuffer, count, prefix, suffix,
                                           Self.cancelled, context)
                    }
                }
            }
            return projected.map { Tree(language: language, units: units, tree: $0) }
        }

        func reparsed(deadline: ContinuousClock.Instant?) -> Tree? {
            Self.parse(language: language, units: units, previous: self, deadline: deadline)
                .map { Tree(language: language, units: units, tree: $0) }
        }

        private static let cancelled: EditSyntaxCancelled = { context in
            guard let context else { return true }
            return Unmanaged<Captures>.fromOpaque(context).takeUnretainedValue().cancelled
        }

        private static func parse(language: SyntaxLanguage, units: [UInt16], previous: Tree?,
                                  deadline: ContinuousClock.Instant?) -> UnsafeMutableRawPointer? {
            guard let api = treeAPI, let count = UInt32(exactly: units.count), count > 0,
                  deadline.map({ ContinuousClock.now < $0 }) ?? true else { return nil }
            let sink = Captures(deadline: deadline)
            let context = Unmanaged.passUnretained(sink).toOpaque()
            return withExtendedLifetime((sink, previous)) {
                units.withUnsafeBufferPointer { buffer in
                    guard let base = buffer.baseAddress else { return nil }
                    return api.parse(language.rawValue, base, count, previous.map { UnsafeRawPointer($0.tree) }, Self.cancelled, context)
                }
            }
        }

        deinit { treeAPI?.release(tree) }

        func brewfile() -> Brewfile? {
            guard language == .ruby, let readRubyStatements else { return nil }
            typealias Statements = [(NSRange, String)]
            var result: Statements = []
            let found = withUnsafeMutablePointer(to: &result) { output in
                readRubyStatements(UnsafeRawPointer(tree), { context, start, end, kind in
                    guard let context, let kind else { return }
                    context.assumingMemoryBound(to: Statements.self).pointee.append(
                        (NSRange(Int(start)..<Int(end)), String(cString: kind))
                    )
                }, { _ in Task.isCancelled }, output)
            }
            return found ? Brewfile(units: units, statements: result) : nil
        }

        func runDeclarations() -> [RunDeclaration]? {
            if language == .zig { return zigTests()?.map(RunDeclaration.zig) }
            guard language == .odin, let readOdinRuns else { return nil }
            struct Captures {
                let units: [UInt16]
                var package: String?
                var declarations: [RunDeclaration] = []

                mutating func append(_ range: Range<Int>, anchor: Int, kind: String) {
                    let name = String(decoding: units[range], as: UTF16.self)
                    if kind == "package" {
                        package = name
                    } else if let package {
                        declarations.append(.odin(OdinProcedure(range: NSRange(anchor..<range.upperBound),
                                                                package: package, name: name, isTest: kind == "test")))
                    }
                }
            }
            var captures = Captures(units: units)
            let found = units.withUnsafeBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return false }
                return withUnsafeMutablePointer(to: &captures) { output in
                    readOdinRuns(UnsafeRawPointer(tree), base, UInt32(length), { context, anchor, start, end, kind in
                        context?.assumingMemoryBound(to: Captures.self).pointee.append(
                            Int(start)..<Int(end), anchor: Int(anchor), kind: String(cString: kind)
                        )
                    }, { _ in Task.isCancelled }, output)
                }
            }
            return found ? captures.declarations : nil
        }

        func zigTests() -> [ZigTestDeclaration]? {
            guard language == .zig, let readZigTests else { return nil }
            var captures = ZigTestDeclaration.Captures()
            let found = withUnsafeMutablePointer(to: &captures) { output in
                readZigTests(UnsafeRawPointer(tree), { context, scope, start, headerEnd, nameStart, nameEnd, isIdentifier in
                    context?.assumingMemoryBound(to: ZigTestDeclaration.Captures.self).pointee.tests.append(.init(
                        scope: scope, header: Int(start)..<Int(headerEnd), name: Int(nameStart)..<Int(nameEnd), isIdentifier: isIdentifier
                    ))
                }, { context, scope, nameStart, nameEnd in
                    context?.assumingMemoryBound(to: ZigTestDeclaration.Captures.self).pointee.definitions.append(.init(
                        scope: scope, name: Int(nameStart)..<Int(nameEnd)
                    ))
                }, { context, scope, parent, nameStart, nameEnd, isPublic in
                    context?.assumingMemoryBound(to: ZigTestDeclaration.Captures.self).pointee.scopes.append(.init(
                        id: scope, parent: parent, name: Int(nameStart)..<Int(nameEnd), isPublic: isPublic
                    ))
                }, { _ in Task.isCancelled }, output)
            }
            return found ? ZigTestDeclaration.read(captures, from: units) : nil
        }

        func highlights(in range: NSRange, deadline: ContinuousClock.Instant? = nil) -> [SyntaxSpan]? {
            if range.length == 0 { return [] }
            guard let sink = query(range, highlight: { context, start, end, name in
                guard let context, let name else { return }
                Unmanaged<Captures>.fromOpaque(context).takeUnretainedValue().append(start: start, end: end, name: name)
            }, bracket: nil, deadline: deadline) else { return nil }
            let overlapping = sink.values.filter { NSIntersectionRange($0.range, range).length > 0 }
            let spans = resolveOverlaps(overlapping, length: length, keepTokenBoundaries: true, deadline: deadline)
            return sink.cancelled ? nil : spans
        }

        func bracketContext(deadline: ContinuousClock.Instant? = nil) -> BracketSyntax.Context? {
            query(NSRange(location: 0, length: 0), highlight: nil, bracket: { context, start, end, name in
                guard let context else { return }
                Unmanaged<Captures>.fromOpaque(context).takeUnretainedValue().appendBracket(start: start, end: end, name: name)
            }, deadline: deadline)?.bracketContext()
        }

        private func query(_ range: NSRange, highlight: EditSyntaxCapture?, bracket: EditSyntaxCapture?,
                           deadline: ContinuousClock.Instant?) -> Captures? {
            guard let api = treeAPI, let queries, range.location >= 0, range.upperBound <= length else { return nil }
            let sink = Captures(deadline: deadline)
            let success = units.withUnsafeBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return false }
                return api.query(UnsafeRawPointer(tree), language.rawValue, queries, base, UInt32(length), UInt32(range.location),
                                 UInt32(range.upperBound), deadline != nil, highlight == nil ? nil : { context, name in
                    guard let context else { return }
                    Unmanaged<Captures>.fromOpaque(context).takeUnretainedValue().enterOrLeaveGrammar(name)
                }, highlight, bracket, { context in
                    guard let context else { return true }
                    return Unmanaged<Captures>.fromOpaque(context).takeUnretainedValue().cancelled
                }, Unmanaged.passUnretained(sink).toOpaque())
            }
            return success && !sink.cancelled ? sink : nil
        }
    }

    private static let markdownTable: EditMarkdownTable? = {
        guard let library, let entry = dlsym(library, "edit_markdown_table_v1") else { return nil }
        return unsafeBitCast(entry, to: EditMarkdownTable.self)
    }()

    private static let solidityEnumMembers: EditSolidityEnumMembers? = {
        guard let library, let entry = dlsym(library, "edit_solidity_enum_members_v1") else { return nil }
        return unsafeBitCast(entry, to: EditSolidityEnumMembers.self)
    }()

    static func enumMembers(in source: String, receiver: NSRange) -> [NSRange] {
        guard let solidityEnumMembers, let start = UInt32(exactly: receiver.location),
              let end = UInt32(exactly: receiver.upperBound), start < end, !Task.isCancelled else { return [] }
        let units = Array(source.utf16)
        guard let count = UInt32(exactly: units.count), end <= count else { return [] }
        var members: [NSRange] = []
        let found = withUnsafeMutablePointer(to: &members) { output in
            units.withUnsafeBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return false }
                return solidityEnumMembers(base, count, start, end, { context, start, end, _ in
                    context?.assumingMemoryBound(to: [NSRange].self).pointee.append(
                        NSRange(location: Int(start), length: Int(end - start))
                    )
                }, { _ in Task.isCancelled }, output)
            }
        }
        return found ? members : []
    }

    static func markdownTableRows(in source: String, caret: Int) -> [NSRange] {
        guard let markdownTable, let caret = UInt32(exactly: caret), !source.isEmpty else { return [] }
        let units = Array(source.utf16)
        guard let count = UInt32(exactly: units.count) else { return [] }
        var rows: [NSRange] = []
        let found = withUnsafeMutablePointer(to: &rows) { rows in
            units.withUnsafeBufferPointer { buffer in
                markdownTable(buffer.baseAddress!, count, caret, { context, start, end, _ in
                    context?.assumingMemoryBound(to: [NSRange].self).pointee.append(
                        NSRange(location: Int(start), length: Int(end - start))
                    )
                }, rows)
            }
        }
        return found ? rows : []
    }

    private static let queries = Bundle.main.resourceURL?.appending(path: "syntax/queries").path

    static func prepareOpening(
        _ text: String, language: SyntaxLanguage, topOffset: Int, visibleLines: Int
    ) -> SyntaxSnapshot? {
        // Start at the beginning for lexical context, and bound the work before showing the file.
        let maximumPrefixLength = 16 * 1_024
        guard language != .plainText, topOffset >= 0, topOffset < maximumPrefixLength else { return nil }
        let units = text.utf16
        let prefix = units.prefix(maximumPrefixLength)
        if prefix.endIndex == units.endIndex {
            guard let tree = Tree(source: text, language: language, previous: nil),
                  let spans = tree.highlights(in: NSRange(location: 0, length: tree.length)),
                  let brackets = tree.bracketContext() else { return nil }
            return SyntaxSnapshot(language: language, analysis: SyntaxAnalysis(spans: spans, brackets: brackets),
                                  bracketIndex: BracketMatching(text: text, language: language, context: brackets,
                                                                colorization: .document),
                                  coversDocument: true, tree: tree)
        }
        let lines = String(decoding: prefix, as: UTF16.self) as NSString
        guard topOffset <= lines.length else { return nil }

        // A few extra lines preserve context at the edge and cover initial layout adjustments.
        var end = lines.lineRange(for: NSRange(location: topOffset, length: 0)).location
        for line in 0..<(visibleLines + 16) {
            if end == lines.length { break }
            let next = NSMaxRange(lines.lineRange(for: NSRange(location: end, length: 0)))
            if next == lines.length {
                // An unusually long line or a deep viewport can open without a preview.
                guard line >= visibleLines else { return nil }
                break
            }
            end = next
        }

        let source = lines.substring(to: end)
        guard let prefixTree = Tree(source: source, language: language, previous: nil),
              let spans = prefixTree.highlights(in: NSRange(location: 0, length: prefixTree.length)),
              let brackets = prefixTree.bracketContext() else { return nil }
        let index = units.count <= BracketMatching.colorizationLimit
            ? BracketMatching(text: source, language: language, context: brackets, colorization: .prefix) : nil
        return SyntaxSnapshot(language: language, analysis: SyntaxAnalysis(spans: spans, brackets: brackets),
                              bracketIndex: index,
                              coversDocument: false, coveredRange: NSRange(location: 0, length: end))
    }

    #if EDIT_AGENT_CHECKS
    static func spans(in text: String, language: SyntaxLanguage) -> [SyntaxSpan]? {
        analysis(in: text, language: language, includesBrackets: false)?.spans
    }
    #endif

    static func analysis(
        in text: String, language: SyntaxLanguage, includesBrackets: Bool = true
    ) -> SyntaxAnalysis? {
        guard !text.isEmpty else { return .empty }
        guard language != .plainText, let analyze, let queries, !Task.isCancelled else { return nil }
        let units = Array(text.utf16)
        guard let count = UInt32(exactly: units.count) else { return nil }
        let sink = Captures()
        let context = Unmanaged.passUnretained(sink).toOpaque()
        let success = units.withUnsafeBufferPointer { buffer in
            analyze(language.rawValue, queries, buffer.baseAddress!, count, 0, 0, nil, { context, start, end, name in
                guard let context, let name else { return }
                Unmanaged<Captures>.fromOpaque(context).takeUnretainedValue().append(start: start, end: end, name: name)
            }, includesBrackets ? captureBracket : nil, { _ in Task.isCancelled }, context)
        }
        guard success, !Task.isCancelled else { return nil }
        return SyntaxAnalysis(spans: resolveOverlaps(sink.values, length: units.count), brackets: sink.bracketContext())
    }

    static func bracketContext(in source: String, language: SyntaxLanguage,
                               deadline: ContinuousClock.Instant) -> BracketSyntax.Context? {
        if language == .plainText { return .empty }
        guard let analyze, let queries, !source.isEmpty, ContinuousClock.now < deadline else { return nil }
        let units = Array(source.utf16)
        guard let count = UInt32(exactly: units.count) else { return nil }
        let sink = Captures(deadline: deadline)
        let success = units.withUnsafeBufferPointer { buffer in
            analyze(language.rawValue, queries, buffer.baseAddress!, count, 0, 0, nil, nil, captureBracket, { context in
                guard let context else { return true }
                return Unmanaged<Captures>.fromOpaque(context).takeUnretainedValue().cancelled
            }, Unmanaged.passUnretained(sink).toOpaque())
        }
        return success && !sink.cancelled ? sink.bracketContext() : nil
    }

    private static func resolveOverlaps(_ input: [SyntaxSpan], length: Int, keepTokenBoundaries: Bool = false,
                                        deadline: ContinuousClock.Instant? = nil) -> [SyntaxSpan] {
        let byStart = input.indices.sorted {
            let left = input[$0]
            let right = input[$1]
            return left.start == right.start ? $0 < $1 : left.start < right.start
        }
        var spans: [SyntaxSpan] = []
        var active: [Int] = []
        var next = 0
        var at = 0
        while next < byStart.count || !active.isEmpty {
            if Task.isCancelled || deadline.map({ ContinuousClock.now >= $0 }) == true { return [] }
            active.removeAll { input[$0].end <= at }
            while next < byStart.count, input[byStart[next]].start <= at {
                active.append(byStart[next])
                next += 1
            }
            let nextStart = next < byStart.count ? input[byStart[next]].start : length
            let nextEnd = active.reduce(length) { min($0, input[$1].end) }
            let end = min(nextStart, nextEnd)
            guard end > at else { break }
            if let winner = active.min(by: {
                let first = input[$0]
                let second = input[$1]
                let firstLength = first.end - first.start
                let secondLength = second.end - second.start
                if firstLength != secondLength { return firstLength < secondLength }
                if first.color.priority != second.color.priority { return first.color.priority > second.color.priority }
                if first.isOdinImportPath != second.isOdinImportPath { return first.isOdinImportPath }
                return $0 > $1
            }) {
                let token = input[winner]
                // The editable tree keeps a boundary between adjacent literals. Nested
                // captures of the same color, such as a string escape, can still coalesce.
                if let last = spans.last, last.end == at, last.color == token.color, last.isKeyword == token.isKeyword,
                   last.embeddedLanguage == token.embeddedLanguage, last.isOdinImportPath == token.isOdinImportPath,
                   !keepTokenBoundaries || active.contains(where: {
                       input[$0].start < at && input[$0].color == token.color && input[$0].isKeyword == token.isKeyword
                           && input[$0].embeddedLanguage == token.embeddedLanguage
                           && input[$0].isOdinImportPath == token.isOdinImportPath
                   }) {
                    spans[spans.count - 1] = SyntaxSpan(start: last.start, end: end, color: token.color,
                                                        isKeyword: token.isKeyword,
                                                        embeddedLanguage: token.embeddedLanguage,
                                                        isOdinImportPath: token.isOdinImportPath)
                } else {
                    spans.append(SyntaxSpan(start: at, end: end, color: token.color,
                                            isKeyword: token.isKeyword, embeddedLanguage: token.embeddedLanguage,
                                            isOdinImportPath: token.isOdinImportPath))
                }
            }
            at = end
        }
        return spans
    }
}
