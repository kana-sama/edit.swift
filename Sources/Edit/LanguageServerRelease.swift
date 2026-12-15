import Foundation

/// The running server and the upstream project that publishes its releases.
struct LanguageServerRelease: Hashable, Sendable {
    let server: LanguageServer
    let version: String?
    let executable: URL

    var repository: String {
        switch server {
        case .lean: "leanprover/lean4"
        case .zls: "zigtools/zls"
        case .zigAnalyzer: "jinzhongjia/zig-analyzer"
        case .odin: "DanielGavin/ols"
        case .sourceKit: "swiftlang/sourcekit-lsp"
        case .solidity: "foundry-rs/foundry"
        }
    }

    private var name: String {
        switch server {
        case .lean: "Lean"
        case .solidity: "Foundry"
        default: server.name
        }
    }

    // Only run local version commands on demand. Solar reports its own version, not Forge's.
    @concurrent func installedVersion() async -> String? {
        if server != .solidity, let version, !version.isEmpty { return version }
        if server == .lean { return nil }
        var tool = executable
        if server == .sourceKit {
            tool = executable.resolvingSymlinksInPath().deletingLastPathComponent().appending(path: "swiftc")
        }
        let environment = await LanguageServerLaunch.toolEnvironment(for: server, from: ShellEnvironment.shared.values)
        guard FileManager.default.isExecutableFile(atPath: tool.path),
              let result = try? await JJCommand.run(tool, arguments: [server == .odin ? "version" : "--version"],
                                                   in: tool.deletingLastPathComponent(), environment: environment,
                                                   limit: 8192, timeout: 2),
              result.status == 0 else { return nil }
        let output = String(decoding: result.stdout + result.stderr, as: UTF8.self)
        switch server {
        case .sourceKit:
            guard let range = output.range(of: "Swift version ") else { return nil }
            return output[range.upperBound...].split(whereSeparator: \.isWhitespace).first.map(String.init)
        case .solidity, .odin:
            return output.split(whereSeparator: \.isNewline).first?.split(whereSeparator: \.isWhitespace).last.map(String.init)
        default:
            return output.split(whereSeparator: \.isWhitespace).first.map(String.init)
        }
    }

    private func number(_ value: String) -> [Int]? {
        let parts = value.split(separator: server == .odin ? "-" : ".", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.count <= 8 && $0.utf8.allSatisfy { (48...57).contains($0) } })
        else { return nil }
        let numbers = parts.compactMap { Int($0) }
        if server == .odin {
            guard parts.count == 2, parts[0].count == 4, parts[1].count == 2, (1...12).contains(numbers[1]) else { return nil }
        }
        return numbers.count == 2 ? numbers + [0] : numbers
    }

    private func releaseNumber(_ tag: String) -> String? {
        switch server {
        case .sourceKit:
            guard tag.hasPrefix("swift-"), tag.hasSuffix("-RELEASE") else { return nil }
            return String(tag.dropFirst(6).dropLast(8))
        case .odin:
            guard tag.hasPrefix("dev-") else { return nil }
            return String(tag.dropFirst(4))
        default:
            return String(tag.dropFirst(tag.hasPrefix("v") ? 1 : 0))
        }
    }

    func notice(at location: URL, installed: String?) -> String? {
        guard location.scheme == "https", location.host == "github.com",
              location.deletingLastPathComponent().path == "/\(repository)/releases/tag",
              let latest = releaseNumber(location.lastPathComponent), let remote = number(latest) else { return nil }
        let label = server == .odin ? "dev-\(latest)" : latest
        let upstream = "\(name) upstream release \(label)."
        guard let installed, !installed.isEmpty, installed.utf8.count <= 80,
              !installed.contains(where: \.isWhitespace) else { return upstream }
        // OLS dev-YYYY-MM-DD-hash records the build date, not the upstream month.
        let base: String?
        if server == .odin {
            base = releaseNumber(installed)
        } else {
            let local = releaseNumber(installed) ?? installed
            base = String(local.prefix { $0 != "+" && $0 != "-" })
        }
        guard let base, let local = number(base) else { return "\(upstream) Local build \(installed)." }
        let prerelease = ["-dev", "-rc", "-beta", "-alpha"].contains { installed.contains($0) }
        guard local.lexicographicallyPrecedes(remote) || (remote == local && prerelease) else { return nil }
        return "\(name) \(label) is available. You’re using \(installed)."
    }

    // The Location header contains the tag. Never follow it to the release page.
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    @concurrent func latestRelease() async -> URL? {
        guard let url = URL(string: "https://github.com/\(repository)/releases/latest") else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 5)
        request.httpMethod = "HEAD"
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        guard let (_, response) = try? await session.data(for: request, delegate: NoRedirect()),
              let http = response as? HTTPURLResponse, (300..<400).contains(http.statusCode),
              let header = http.value(forHTTPHeaderField: "Location"), let location = URL(string: header, relativeTo: url)
        else { return nil }
        return location.absoluteURL
    }
}
