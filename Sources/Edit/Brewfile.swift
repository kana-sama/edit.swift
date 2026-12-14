import Foundation

struct Brewfile: Sendable {
    enum Kind: String, CaseIterable, Sendable {
        case brew, cask, cargo, npm, uv

        func label(_ count: Int) -> String {
            switch self {
            case .brew: count == 1 ? "formula" : "formulae"
            case .cask: count == 1 ? "cask" : "casks"
            case .cargo: "Cargo"
            case .npm: "npm"
            case .uv: "uv"
            }
        }

        func key(_ name: String) -> String {
            switch self {
            case .brew, .cask:
                var parts = name.lowercased().components(separatedBy: "/")
                if parts.count == 3 {
                    parts[1] = String(parts[1].trimmingPrefix("homebrew-"))
                    if parts[0] == "homebrew", ["core", "cask", "homebrew"].contains(parts[1]) { return parts[2] }
                }
                return parts.joined(separator: "/")
            case .uv:
                return String(name.prefix { $0 != "[" }).lowercased().replacing(/[-_.]+/, with: "-")
            case .cargo, .npm: return name
            }
        }

        func accepts(_ name: String) -> Bool {
            switch self {
            case .brew, .cask: name.wholeMatch(of: #/(?:[a-zA-Z0-9_][\w.-]*\/[a-zA-Z0-9_][\w.-]*\/)?[a-zA-Z0-9_][a-zA-Z0-9@+_.-]*/#) != nil
            case .npm: name.wholeMatch(of: #/(?:@[a-zA-Z0-9_-][\w.-]*\/)?[a-zA-Z0-9_][\w.-]*/#) != nil
            case .cargo: name.wholeMatch(of: /[a-zA-Z0-9_][a-zA-Z0-9_-]*/) != nil
            case .uv: name.wholeMatch(of: /[a-zA-Z0-9][a-zA-Z0-9_.-]*(?:\[[a-zA-Z0-9_,.-]+\])?/) != nil
            }
        }
    }

    struct Package: Hashable, Sendable {
        let kind: Kind
        let name: String
        private(set) var options = ""
        var key: String { kind.key(name) }
        var declaration: String { "\(kind.rawValue) \"\(name)\"\(options)" }

        init?(_ kind: Kind, _ name: String) {
            guard kind.accepts(name) else { return nil }
            self.kind = kind
            self.name = name
        }

        // Only pass reconstructed literals to Bundle. The buffer itself is executable Ruby.
        init?(declaration: String) {
            guard let match = declaration.prefixMatch(of: #/^(\w+)(?:\s*\(\s*|\s+)(["'])([^"']+)\2/#),
                  let kind = Kind(rawValue: String(match.1)) else { return nil }
            self.init(kind, String(match.3))
            var tail = declaration[match.range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
            if match.0.contains("(") {
                guard tail.last == ")" else { return nil }
                tail.removeLast()
            }
            var keys = Set<String>()
            while let option = tail.prefixMatch(of: #/^\s*,\s*(\w+):\s*/#) {
                let key = String(option.1)
                guard keys.insert(key).inserted else { return nil }
                tail.removeSubrange(option.range)
                if (kind == .brew && ["start_service", "restart_service", "link", "pin"].contains(key) ||
                    kind == .cask && key == "pin"), let flag = tail.prefixMatch(of: /^(true|false|:changed|:always)/),
                   !flag.1.hasPrefix(":") || key == "restart_service" {
                    options += ", \(key): \(flag.1)"
                    tail.removeSubrange(flag.range)
                } else if key == "source", kind == .cargo || kind == .uv,
                          let value = tail.prefixMatch(of: #/^(["'])((?:git\+)?(?:https?|ssh|git):\/\/[a-zA-Z0-9._~:/?@%&=+,-]+)\1/#) {
                    options += ", source: \"\(value.2)\""
                    tail.removeSubrange(value.range)
                } else if key == "with", kind == .uv,
                          let array = tail.prefixMatch(of: #/^\[((?:\s*(["'])[a-zA-Z0-9][a-zA-Z0-9._<>=!~+,\[\] -]*\2\s*,?)*)\]/#) {
                    let values = array.1.matches(of: #/["']([^"']+)["']/#).map { "\"\($0.1)\"" }
                    options += ", with: [\(values.joined(separator: ", "))]"
                    tail.removeSubrange(array.range)
                } else { return nil }
            }
            guard tail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        }
    }

    struct Row: Sendable {
        let range: NSRange
        let package: Package
        let hasOtherOptions: Bool
    }

    private(set) var rows: [Row] = []
    private(set) var commented: [(package: Package, prefix: NSRange)] = []
    private(set) var methods: [NSRange: String] = [:]
    private(set) var complete = true

    init(units: [UInt16] = [], statements: [(NSRange, String)] = []) {
        for (range, kind) in statements {
            let text = String(decoding: units[range.location..<range.upperBound], as: UTF16.self)
            if kind == "comment" {
                // Only remove the marker of a standalone, literal package declaration.
                guard let prefix = text.prefixMatch(of: /^#[ \t]*/),
                      units[..<range.location].reversed().prefix(while: { $0 != 10 && $0 != 13 })
                        .allSatisfy({ $0 == 32 || $0 == 9 }),
                      let package = Package(declaration: String(text[prefix.range.upperBound...].prefix { $0 != "#" }))
                else { continue }
                commented.append((package, NSRange(location: range.location, length: prefix.0.utf16.count)))
                continue
            }
            guard kind == "call" || kind == "identifier", let method = text.prefixMatch(of: /^\w+/),
                  let documentation = Self.documentation[String(method.output)] else {
                complete = false
                continue
            }
            let name = String(method.output)
            methods[NSRange(location: range.location, length: name.utf16.count)] = documentation
            guard let kind = Kind(rawValue: name) else { continue }
            if let package = Package(declaration: text) {
                rows.append(Row(range: range, package: package, hasOtherOptions: false))
            } else if let first = text.prefixMatch(of: #/^\w+(?:\s*\(\s*|\s+)(["'])([^"']+)\1\s*,/#),
                      let package = Package(kind, String(first.2)) {
                rows.append(Row(range: range, package: package, hasOtherOptions: true))
            } else {
                complete = false
            }
        }
    }

    static let documentation = [
        "brew": """
        `brew "formula"`

        Install a Homebrew formula. Use `owner/tap/name` for a tapped formula or `name@version` for a versioned one.

        `restart_service: true` restarts its service after an upgrade. `link: false` leaves it unlinked.
        """,
        "cask": """
        `cask "token"`

        Install an app, font or other binary distribution. Use a full tap name for a third-party cask.

        `args: { appdir: "~/Applications" }` overrides `cask_args` for this cask.
        """,
        "cargo": """
        `cargo "crate"`

        Install a Rust executable with Cargo. Use the crate name, which can differ from the binary name.

        `source: "https://github.com/owner/repo?branch=main"` selects a Git source. You can also select a `tag` or `rev`.
        """,
        "npm": """
        `npm "@scope/package"`

        Install an npm package globally. Use the package name, including its scope. Local project dependencies stay in `package.json`.
        """,
        "uv": """
        `uv "tool"`

        Install a Python CLI in an isolated uv tool environment. Extras go in the name, as in `uv "httpie[cli]"`.

        `with: ["plugin"]` adds requirements. `source:` selects a remote URL or Git source.
        """,
        "tap": """
        `tap "owner/repository"`

        Add a repository of formulae and casks. A second string sets a custom remote. `trusted: true` trusts the whole tap.
        """,
        "cask_args": "`cask_args appdir: \"~/Applications\"`\n\nSupply default install options for subsequent casks.",
        "mas": "`mas \"App\", id: 123456789`\n\nInstall a Mac App Store application by its numeric ID.",
        "vscode": "`vscode \"publisher.extension\"`\n\nInstall a Visual Studio Code extension.",
        "go": "`go \"example.org/path/tool\"`\n\nInstall a Go executable from its package path.",
        "krew": "`krew \"plugin\"`\n\nInstall a kubectl plugin with Krew.",
        "flatpak": "`flatpak \"app.id\"`\n\nInstall a Linux application with Flatpak.",
        "winget": "`winget \"Publisher.App\"`\n\nInstall a Windows application through WinGet in WSL."
    ]
}
