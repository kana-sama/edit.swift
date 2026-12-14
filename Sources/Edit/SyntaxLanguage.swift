import Foundation

enum SyntaxLanguage: String, CaseIterable, Sendable {
    case plainText = "plain-text"
    case c
    case cpp
    case clojure
    case css
    case erlang
    case go
    case html
    case javascript
    case javascriptJSX = "javascript-jsx"
    case json
    case lean
    case lua
    case makefile
    case markdown
    case objectiveC = "objective-c"
    case objectiveCPP = "objective-cpp"
    case odin
    case python
    case ruby
    case rust
    case shell
    case solidity
    case swift
    case toml
    case typescript
    case tsx
    case yaml
    case zig

    static let pickerLanguages: [Self] = [.plainText] + allCases.filter { $0 != .plainText }.sorted {
        $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
    }

    var displayName: String {
        switch self {
        case .plainText: "Plain Text"
        case .c: "C"
        case .cpp: "C++"
        case .clojure: "Clojure"
        case .css: "CSS"
        case .erlang: "Erlang"
        case .go: "Go"
        case .html: "HTML"
        case .javascript: "JavaScript"
        case .javascriptJSX: "JavaScript JSX"
        case .json: "JSON"
        case .lean: "Lean 4"
        case .lua: "Lua"
        case .makefile: "Makefile"
        case .markdown: "Markdown"
        case .objectiveC: "Objective-C"
        case .objectiveCPP: "Objective-C++"
        case .odin: "Odin"
        case .python: "Python"
        case .ruby: "Ruby"
        case .rust: "Rust"
        case .shell: "Shell Script"
        case .solidity: "Solidity"
        case .swift: "Swift"
        case .toml: "TOML"
        case .typescript: "TypeScript"
        case .tsx: "TypeScript JSX"
        case .yaml: "YAML"
        case .zig: "Zig"
        }
    }

    var iconIdentifier: String {
        switch self {
        case .shell: "shellscript"
        case .javascriptJSX: "javascriptreact"
        case .tsx: "typescriptreact"
        default: rawValue
        }
    }

    var preferredFileExtension: String {
        Self.fileExtensions[self]?.first ?? "txt"
    }

    var lineCommentPrefix: String? {
        switch self {
        case .c, .cpp, .go, .javascript, .javascriptJSX, .objectiveC, .objectiveCPP, .odin, .rust, .solidity, .swift,
             .typescript, .tsx, .zig: "//"
        case .makefile, .python, .ruby, .shell, .toml, .yaml: "#"
        case .clojure: ";"
        case .erlang: "%"
        case .lean, .lua: "--"
        case .plainText, .css, .html, .json, .markdown: nil
        }
    }

    static func detected(at url: URL?) -> Self {
        guard let name = url?.lastPathComponent.lowercased() else { return .plainText }
        if let exact = exactNames[name] { return exact }
        for (suffix, language) in suffixes where name.hasSuffix(suffix) {
            return language
        }
        return .plainText
    }

    private static let exactNames: [String: Self] = [
        "emakefile": .erlang, "rebar.config": .erlang, "jakefile": .javascript,
        "makefile": .makefile, "gnumakefile": .makefile, "ocamlmakefile": .makefile,
        "makefile.am": .makefile, "makefile.in": .makefile,
        "sconscript": .python, "sconstruct": .python,
        "brewfile": .ruby, ".brewfile": .ruby, "gemfile": .ruby, "podfile": .ruby, "rakefile": .ruby, "vagrantfile": .ruby,
        ".bash_profile": .shell, ".bashrc": .shell, ".envrc": .shell, ".profile": .shell,
        ".zprofile": .shell, ".zshenv": .shell, ".zshrc": .shell, "apkbuild": .shell, "pkgbuild": .shell,
        "cargo.lock": .toml
    ]

    // The first extension for each language is the one suggested on save.
    private static let fileExtensions: [Self: [String]] = [
        .c: ["c", "i"],
        .cpp: ["cpp", "c++", "cc", "cppm", "cxx", "h", "h++", "hh", "hpp", "hxx", "inl", "ipp", "ixx", "tpp"],
        .clojure: ["clj", "cljc", "cljs", "edn"],
        .css: ["css"],
        .erlang: ["erl", "app.src", "erlang", "escript", "hrl", "xrl", "yrl"],
        .go: ["go"],
        .html: ["html", "htm", "xhtml"],
        .javascript: ["js", "cjs", "mjs"],
        .javascriptJSX: ["jsx"],
        .json: ["json", "code-workspace", "geojson", "jsonc", "jsonld", "webmanifest"],
        .lean: ["lean"],
        .lua: ["lua"],
        .makefile: ["mk", "mak", "make"],
        .markdown: ["md", "markdown", "mdown", "mkd"],
        .objectiveC: ["m"],
        .objectiveCPP: ["mm"],
        .odin: ["odin"],
        .python: ["py", "pyi", "pyw"],
        .ruby: ["rb", "gemspec", "podspec", "rake", "rbi", "ru"],
        .rust: ["rs"],
        .shell: ["sh", "bash", "bats", "zsh"],
        .solidity: ["sol"],
        .swift: ["swift", "swiftinterface"],
        .toml: ["toml"],
        .typescript: ["ts", "cts", "d.ts", "mts"],
        .tsx: ["tsx"],
        .yaml: ["yaml", "yml"],
        .zig: ["zig", "zon"]
    ]

    private static let suffixes = fileExtensions.flatMap { language, values in
        values.map { ("." + $0, language) }
    }.sorted { $0.0.count > $1.0.count }
}

@MainActor
final class SyntaxLanguageOverrides {
    private let defaults: UserDefaults?
    private var values: [[String: String]]
    private static let key = "syntaxLanguageOverrides"

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        values = (defaults?.array(forKey: Self.key) as? [[String: String]]) ?? []
    }

    func language(for url: URL?) -> SyntaxLanguage? {
        guard let url, let raw = values.first(where: { $0["path"] == url.path })?["language"] else {
            return nil
        }
        return SyntaxLanguage(rawValue: raw)
    }

    func set(_ language: SyntaxLanguage?, for url: URL?) {
        guard let url else { return }
        let path = url.path
        let previous = values
        values.removeAll { $0["path"] == path }
        if let language {
            values.insert(["path": path, "language": language.rawValue], at: 0)
        }
        if values.count > 100 {
            values.removeSubrange(100...)
        }
        if values != previous {
            defaults?.set(values, forKey: Self.key)
        }
    }
}

enum LeanIdentifier {
    static func identifier(in spelling: String) -> String? {
        let scalars = spelling.unicodeScalars
        guard let first = scalars.first else { return nil }
        if first == "«", scalars.last == "»" {
            let interior = scalars.dropFirst().dropLast()
            return interior.contains("»") ? nil : String(interior)
        }
        guard isStart(first), scalars.dropFirst().allSatisfy(isContinuation) else { return nil }
        return spelling
    }

    static func isContinuation(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x30...0x39, 0x2080...0x2089, 0x2090...0x209C, 0x1D62...0x1D6A, 0x2C7C: return true
        default: return scalar == "'" || scalar == "!" || scalar == "?" || isStart(scalar)
        }
    }

    // Lean.Init.Meta.Defs limits unquoted names to ASCII and these letter-like blocks.
    private static func isStart(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x41...0x5A, 0x61...0x7A, 0x5F, 0x0100...0x017F, 0x03CA...0x03FB,
             0x1F00...0x1FFE, 0x2100...0x214F, 0x1D49C...0x1D59F: return true
        case 0x03B1...0x03C9: return scalar != "λ"
        case 0x0391...0x03A9: return scalar != "Π" && scalar != "Σ"
        case 0x00C0...0x00FF: return scalar != "×" && scalar != "÷"
        default: return false
        }
    }
}
