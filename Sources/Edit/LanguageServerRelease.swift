import Foundation

/// Only compare versions when the server and its distribution use the same stable release tags.
struct LanguageServerRelease: Hashable, Sendable {
    let server: LanguageServer
    let version: String
    let repository: String

    init?(_ server: LanguageServer, version: String?) {
        guard let version, let number = Self.number(version) else { return nil }
        self.server = server
        self.version = number
        switch server {
        case .lean: repository = "leanprover/lean4"
        case .zls: repository = "zigtools/zls"
        case .zigAnalyzer: repository = "jinzhongjia/zig-analyzer"
        case .odin: repository = "DanielGavin/ols"
        // SourceKit ships with the compiler. Solar's LSP version is not a Forge release.
        case .sourceKit, .solidity: return nil
        }
    }

    private static func number(_ tag: String) -> String? {
        let value = tag.dropFirst(tag.hasPrefix("v") ? 1 : 0)
        let components = value.split(separator: ".", omittingEmptySubsequences: false)
        guard components.count == 3, components.allSatisfy({ !$0.isEmpty && $0.count <= 8 && $0.utf8.allSatisfy { (48...57).contains($0) } })
        else { return nil }
        return String(value)
    }

    func newerVersion(at location: URL) -> String? {
        guard location.scheme == "https", location.host == "github.com",
              location.deletingLastPathComponent().path == "/\(repository)/releases/tag",
              let latest = Self.number(location.lastPathComponent),
              version.compare(latest, options: .numeric) == .orderedAscending else { return nil }
        return latest
    }

    // The Location header contains the tag. Never follow it to the release page.
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    @concurrent func check() async -> String? {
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
        return newerVersion(at: location.absoluteURL)
    }
}
