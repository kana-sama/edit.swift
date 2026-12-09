import Foundation
import SwiftTerm

enum TerminalFileLink {
    static func reference(for link: String, isExplicit: Bool = false) -> FileReference? {
        if let url = URLComponents(string: link), url.scheme?.lowercased() == "file" {
            guard isLocalHost(url.host ?? ""), url.user == nil, url.password == nil, url.port == nil,
                  url.path.hasPrefix("/") else { return nil }
            return FileReference(url.path)
        }
        guard let path = isExplicit ? link.removingPercentEncoding : link else { return nil }
        return FileReference(path)
    }

    static func isLocalHost(_ host: String) -> Bool {
        func shortName(_ value: String) -> String {
            let name = value.lowercased()
            return name.hasSuffix(".local") ? String(name.dropLast(6)) : name
        }
        let name = shortName(host)
        return name.isEmpty || name == "localhost" || name == shortName(ProcessInfo.processInfo.hostName)
    }

    // SwiftTerm detects URLs and paths such as ./file or src/file.swift. A
    // standalone filename or a path such as src/Makefile also names a file.
    static func token(in screen: TerminalContentSnapshot, row: Int, column: Int) -> String? {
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
        let tokens = #/(?:"([^"]+)"|'([^']+)'|([^\s"'()\[\]{},;<>]+))(\([0-9]+:[0-9]+\))?/#
        guard let match = text.matches(of: tokens).first(where: { $0.range.contains(point) }) else { return nil }
        if let position = match.4, let path = match.1 ?? match.2 ?? match.3 { return String(path) + position }
        if let quoted = match.1 ?? match.2 { return String(quoted) }
        guard let token = match.3 else { return nil }
        return String(token.hasSuffix(":") ? token.dropLast() : token)
    }
}
