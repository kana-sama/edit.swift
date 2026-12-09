import Foundation

struct FileReference {
    typealias Target = (file: URL, position: LSPPosition?)

    private let path: String
    private let location: (path: String, position: LSPPosition)?

    var hasPosition: Bool { location != nil }
    var pathWithoutPosition: String { location?.path ?? path }

    init?(relativePath path: String) {
        guard !path.hasPrefix("/"), !path.hasPrefix("~") else { return nil }
        self.init(path)
    }

    init?(_ path: String) {
        guard !path.isEmpty,
              !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        let suffix = path.firstMatch(of: #/(?::([0-9]+)(?::([0-9]+))?|\(([0-9]+):([0-9]+)\))$/#)
        if let scheme = URLComponents(string: path)?.scheme {
            // Foundation also parses compiler locations such as main.swift:12 as URLs.
            guard !["tel", "sms", "facetime", "facetime-audio", "callto", "fax"].contains(scheme.lowercased()),
                  suffix?.range.lowerBound == path.firstIndex(of: ":") else { return nil }
        }
        self.path = path
        if let suffix, suffix.range.lowerBound > path.startIndex,
           let line = (suffix.1 ?? suffix.3).flatMap({ Int($0) }), line > 0 {
            let column = (suffix.2 ?? suffix.4).flatMap { Int($0) } ?? 1
            location = (String(path[..<suffix.range.lowerBound]), LSPPosition(line: line - 1, character: max(1, column) - 1))
        } else {
            location = nil
        }
    }

    @concurrent
    func resolve(in directory: URL) async -> Target? {
        func fileURL(for path: String) -> URL {
            let expanded = path.hasPrefix("~") ? (path as NSString).expandingTildeInPath : path
            if expanded.hasPrefix("/") { return URL(filePath: expanded, directoryHint: .notDirectory) }
            return directory.appending(path: expanded, directoryHint: .notDirectory)
        }

        let exact = fileURL(for: path)
        if FileIdentity.at(exact) != nil { return (FileBuffer.canonicalURL(exact), nil) }
        guard let location else { return nil }
        let file = fileURL(for: location.path)
        guard FileIdentity.at(file) != nil else { return nil }
        return (FileBuffer.canonicalURL(file), location.position)
    }
}
