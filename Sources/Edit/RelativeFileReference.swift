import Foundation

struct RelativeFileReference {
    typealias Target = (file: URL, position: LSPPosition?)

    let path: String
    private let location: (path: String, position: LSPPosition)?

    var hasPosition: Bool { location != nil }

    init?(_ path: String) {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.hasPrefix("~"),
              !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        let suffix = path.firstMatch(of: #/:([0-9]+)(?::([0-9]+))?$/#)
        if let scheme = URLComponents(string: path)?.scheme {
            // Foundation also parses compiler locations such as main.swift:12 as URLs.
            guard !["tel", "sms", "facetime", "facetime-audio", "callto", "fax"].contains(scheme.lowercased()),
                  suffix?.range.lowerBound == path.firstIndex(of: ":") else { return nil }
        }
        self.path = path
        if let suffix, suffix.range.lowerBound > path.startIndex, let line = Int(suffix.1), line > 0 {
            let column = suffix.2.flatMap { Int($0) } ?? 1
            location = (String(path[..<suffix.range.lowerBound]), LSPPosition(line: line - 1, character: max(1, column) - 1))
        } else {
            location = nil
        }
    }

    @concurrent
    func resolve(in directory: URL) async -> Target? {
        let exact = directory.appending(path: path, directoryHint: .notDirectory)
        if FileIdentity.at(exact) != nil { return (FileBuffer.canonicalURL(exact), nil) }
        guard let location else { return nil }
        let file = directory.appending(path: location.path, directoryHint: .notDirectory)
        guard FileIdentity.at(file) != nil else { return nil }
        return (FileBuffer.canonicalURL(file), location.position)
    }
}
