import Foundation
import SwiftTerm

enum TerminalFileLink {
    // SwiftTerm detects URLs and paths such as ./file or src/file.swift. A
    // standalone filename or a path such as src/Makefile also names a file.
    static func token(in screen: TerminalContentSnapshot, row: Int, column: Int) -> RelativeFileReference? {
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
        if let quoted = match.1 ?? match.2 { return RelativeFileReference(String(quoted)) }
        guard let token = match.3 else { return nil }
        return RelativeFileReference(String(token.hasSuffix(":") ? token.dropLast() : token))
    }
}
