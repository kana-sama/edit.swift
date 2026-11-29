import Foundation
import SwiftTerm

struct TerminalFileLink {
    let path: String

    init?(_ text: String, explicit: Bool = false) {
        var path = text.trimmingCharacters(in: .whitespaces)
        if explicit {
            guard let decoded = text.removingPercentEncoding else { return nil }
            path = decoded
        }
        guard !path.isEmpty, !path.hasPrefix("/"), !path.hasPrefix("~"),
              !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        if let scheme = URLComponents(string: text)?.scheme {
            // Foundation also parses compiler locations such as main.swift:12 as URLs.
            guard !["tel", "sms", "facetime", "facetime-audio", "callto", "fax"].contains(scheme.lowercased()),
                  path.wholeMatch(of: #/[^/:]+:[0-9]+(?::[0-9]+)?/#) != nil else { return nil }
        }
        self.path = path
    }

    @concurrent
    func resolve(in directory: URL) async -> (file: URL, position: LSPPosition?)? {
        let exact = directory.appending(path: path, directoryHint: .notDirectory)
        if FileIdentity.at(exact) != nil { return (FileBuffer.canonicalURL(exact), nil) }
        guard let suffix = path.firstMatch(of: #/:([0-9]+)(?::([0-9]+))?$/#),
              let line = Int(suffix.1), line > 0 else { return nil }
        let file = directory.appending(path: String(path[..<suffix.range.lowerBound]), directoryHint: .notDirectory)
        guard FileIdentity.at(file) != nil else { return nil }
        let column = suffix.2.flatMap { Int($0) } ?? 1
        return (FileBuffer.canonicalURL(file), LSPPosition(line: line - 1, character: max(1, column) - 1))
    }

    // SwiftTerm detects URLs and paths such as ./file or src/file.swift. A
    // standalone filename or a path such as src/Makefile also names a file.
    static func token(in screen: TerminalContentSnapshot, row: Int, column: Int) -> Self? {
        guard screen.rows.indices.contains(row), screen.rows[row].cells.indices.contains(column) else { return nil }
        var first = row
        var last = row
        while first > 0 && screen.rows[first].isWrapped { first -= 1 }
        while last + 1 < screen.rows.count && screen.rows[last + 1].isWrapped { last += 1 }

        var text = ""
        var hit: Int?
        for index in first...last {
            let cells = screen.rows[index].cells
            for (col, cell) in cells.enumerated() {
                if cell.isBlank, col > 0, cells[col - 1].width == 2 { continue }
                if index == row && (col == column || (cell.width == 2 && col + 1 == column)) { hit = text.utf16.count }
                text += cell.isBlank ? " " : cell.text
            }
        }
        guard let hit else { return nil }
        let point = String.Index(utf16Offset: hit, in: text)
        let tokens = #/"([^"]+)"|'([^']+)'|([^\s"'()\[\]{},;<>]+)/#
        guard let match = text.matches(of: tokens).first(where: { $0.range.contains(point) }) else { return nil }
        if let quoted = match.1 ?? match.2 { return Self(String(quoted)) }
        guard let token = match.3 else { return nil }
        return Self(String(token.hasSuffix(":") ? token.dropLast() : token))
    }
}
