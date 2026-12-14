import Foundation

enum LeanCalcAlignment {
    // Skip the declaration's := and any equality in its type before parsing the first step.
    private static func calcBody(in line: String) -> Substring? {
        guard line.contains("calc"),
              let header = line.firstMatch(of: /(?:^|:=|\bby[ \t]+)[ \t]*calc(?:[ \t]+|$)/) else { return nil }
        let prefix = line[..<header.range.lowerBound]
        guard !prefix.contains("--"), !prefix.contains("/-"), !prefix.contains("\"") else { return nil }
        return line[header.range.upperBound...]
    }

    private struct Row {
        let indent: NSRange
        let prefix: String
        let placeholder: Bool
        let leftEnd: Int
        let beforeEqual: NSRange
        let afterEqual: NSRange
        let expressionWidth: Int
        let beforeProof: NSRange
        let afterProof: NSRange
        let hasProof: Bool

        init?(_ line: NSString, at start: Int, settings: Indentation) {
            let lastAssignment = line.range(of: ":=", options: .backwards).location
            guard lastAssignment != NSNotFound,
                  line.range(of: "=", range: NSRange(0..<lastAssignment)).location != NSNotFound else { return nil }
            func skip(_ offset: Int) -> Int {
                var i = offset
                while i < line.length, line.character(at: i) == 32 || line.character(at: i) == 9 { i += 1 }
                return i
            }
            func trim(_ offset: Int) -> Int {
                var i = offset
                while i > 0, line.character(at: i - 1) == 32 || line.character(at: i - 1) == 9 { i -= 1 }
                return i
            }
            func range(_ from: Int, _ to: Int) -> NSRange { NSRange((start + from)..<(start + to)) }

            let first = skip(0)
            guard let (equal, proof) = Self.operators(in: line as String) else { return nil }
            let left = trim(equal)
            let right = skip(equal + 1)
            let end = trim(proof)
            guard first < left, right < end else { return nil }
            indent = range(0, first)
            prefix = line.substring(to: first)
            placeholder = left == first + 1 && line.character(at: first) == 95
            leftEnd = settings.column(after: line.substring(to: left))
            beforeEqual = range(left, equal)
            afterEqual = range(equal + 1, right)
            expressionWidth = line.substring(with: NSRange(right..<end)).count
            beforeProof = range(end, proof)
            let body = skip(proof + 2)
            afterProof = range(proof + 2, body)
            hasProof = body < line.length
        }

        // Only the outer equality and its proof separator delimit columns.
        private static func operators(in line: String) -> (Int, Int)? {
            var equal: Int?
            var closers: [UInt16] = []
            var quoted = false
            var escaped = false
            var bindings = 0
            let body = calcBody(in: line) ?? line[...]
            for index in body.indices {
                let c = line[index]
                if quoted {
                    if escaped { escaped = false }
                    else if c == "\\" { escaped = true }
                    else if c == "\"" { quoted = false }
                    continue
                }
                if c == "\"" { quoted = true; continue }
                let rest = line[index...]
                if (c == "-" && rest.hasPrefix("--")) || (c == "/" && rest.hasPrefix("/-")) { return nil }
                if let unit = c.utf16.first {
                    if unit == closers.last { closers.removeLast(); continue }
                    if let closer = TypingDelimiters.closingBracket(for: unit, in: .lean) {
                        closers.append(closer)
                        continue
                    }
                }
                guard closers.isEmpty else { continue }
                if (c == "l" && rest.hasPrefix("let ") || c == "h" && rest.hasPrefix("have ")),
                   line[..<index].last?.isWhitespace != false {
                    bindings += 1
                }
                if c == ":", rest.hasPrefix(":=") {
                    if bindings > 0 { bindings -= 1; continue }
                    return equal.map { ($0, index.utf16Offset(in: line)) }
                }
                if c == "=", equal == nil {
                    guard let previous = line[..<index].last, !"<>!:=".contains(previous),
                          !rest.hasPrefix("=="), !rest.hasPrefix("=>") else { return nil }
                    equal = index.utf16Offset(in: line)
                }
            }
            return nil
        }
    }

    // Padding ranges refer to the buffer immediately after the user's edit.
    static func padding(in text: NSString, for edit: EditorTextEdit, settings: Indentation,
                        ignored: (Int) -> Bool) -> [EditorTextEdit] {
        guard edit.range.location <= text.length else { return [] }
        let line = LineEditing.line(at: edit.range.location, in: text)
        guard edit.range.upperBound <= line.contentEnd, !edit.text.contains(where: \.isNewline) else { return [] }
        let original = text.substring(with: line.contentRange) as NSString
        let local = NSRange(location: edit.range.location - line.start, length: edit.range.length)
        let updated = original.replacingCharacters(in: local, with: edit.text) as NSString
        guard let current = Row(updated, at: line.start, settings: settings),
              !ignored(LineEditing.indentationEnd(in: line, text: text)) else { return [] }
        let old = Row(original, at: line.start, settings: settings)
        var rows: [Row] = []
        var cursor = line
        var connected = true
        var needsHeader = !current.placeholder
        if calcBody(in: updated as String) == nil {
            while true {
                guard cursor.start > 0 else { return [] }
                cursor = LineEditing.line(at: cursor.start - 1, in: text)
                let source = text.substring(with: cursor.contentRange) as NSString
                let first = LineEditing.indentationEnd(in: cursor, text: text)
                if first == cursor.contentEnd { connected = false; continue }
                guard !ignored(first) else { return [] }
                if let body = calcBody(in: source as String) {
                    if body.isEmpty { break }
                    guard !needsHeader else { return [] }
                    if connected, let row = Row(source, at: cursor.start, settings: settings) { rows.append(row) }
                    break
                }
                guard !needsHeader else { return [] }
                let row = Row(source, at: cursor.start, settings: settings)
                if connected, let row { rows.append(row) }
                needsHeader = row?.placeholder != true
            }
        }
        rows.reverse()
        let index = rows.count
        cursor = line
        while cursor.end < text.length {
            cursor = LineEditing.line(at: cursor.end, in: text)
            let first = LineEditing.indentationEnd(in: cursor, text: text)
            guard first < cursor.contentEnd, text.character(at: first) == 95, !ignored(first),
                  let row = Row(text.substring(with: cursor.contentRange) as NSString,
                                at: cursor.start + edit.lengthChange, settings: settings), row.placeholder else { break }
            rows.append(row)
        }
        guard !rows.isEmpty else { return [] }
        return align(rows, replacing: old, with: current, at: index, edit: edit)
    }

    private static func align(_ neighbors: [Row], replacing old: Row?, with current: Row, at index: Int,
                              edit: EditorTextEdit) -> [EditorTextEdit] {
        var rows = neighbors
        if let old { rows.insert(old, at: index) }

        // Padding on a short row includes its unused column width. Only propagate
        // the user's change to the gap next to the widest entry.
        func gap(_ key: KeyPath<Row, NSRange>, beside reference: Row) -> Int {
            let width = reference[keyPath: key].length
            guard let old, edit.text.allSatisfy({ $0 == " " }) else { return width }
            let space = old[keyPath: key]
            guard edit.range.location >= space.location, edit.range.upperBound <= space.upperBound else { return width }
            return max(0, width + edit.lengthChange)
        }
        let widestLeft = rows.max { $0.leftEnd < $1.leftEnd }!
        let widestRight = rows.max { $0.expressionWidth < $1.expressionWidth }!
        let beforeEqual = gap(\.beforeEqual, beside: widestLeft)
        let beforeProof = gap(\.beforeProof, beside: widestRight)
        let afterEqual = gap(\.afterEqual, beside: rows[0])
        let proof = rows.first(where: \.hasProof) ?? rows[0]
        let afterProof = old?.hasProof == true ? gap(\.afterProof, beside: proof) : proof.afterProof.length
        if old != nil { rows[index] = current } else { rows.insert(current, at: index) }
        guard let step = rows.first(where: \.placeholder) else { return [] }
        let indent = current.placeholder && old != nil && old?.prefix != current.prefix ? current : step
        let leftEnd = rows.map { $0.placeholder ? indent.leftEnd : $0.leftEnd }.max()!
        let rightWidth = rows.map(\.expressionWidth).max()!
        var changes: [EditorTextEdit] = []
        func pad(_ range: NSRange, to width: Int) {
            let delta = width - range.length
            if delta > 0 {
                changes.append(EditorTextEdit(range: NSRange(location: range.upperBound, length: 0),
                                              text: String(repeating: " ", count: delta)))
            } else if delta < 0 {
                changes.append(EditorTextEdit(range: NSRange((range.upperBound + delta)..<range.upperBound), text: ""))
            }
        }
        for row in rows {
            if row.placeholder, row.leftEnd != indent.leftEnd {
                changes.append(EditorTextEdit(range: row.indent, text: indent.prefix))
            }
            pad(row.beforeEqual, to: beforeEqual + leftEnd - (row.placeholder ? indent.leftEnd : row.leftEnd))
            pad(row.afterEqual, to: afterEqual)
            pad(row.beforeProof, to: beforeProof + rightWidth - row.expressionWidth)
            if row.hasProof { pad(row.afterProof, to: afterProof) }
        }
        return changes
    }
}

extension EditorTextView {
    // Keep native typing and undo coalescing when no other whitespace needs to change.
    func alignLeanCalc(_ input: EditorTextEdit, selection: NSRange? = nil, actionName: String? = nil,
                       automaticPairsAfter: [TypingDelimiters.Pair]? = nil) -> Bool {
        guard syntaxLanguage == .lean, !hasMarkedText(), !hasSecondarySelections, !isRenamingSymbol,
              let text = textStorage?.mutableString else { return false }
        let padding = LeanCalcAlignment.padding(in: text, for: input, settings: indentationSettings) {
            syntaxHighlighting?.isInCommentOrString(at: $0) == true
        }
        guard !padding.isEmpty else { return false }

        // The undo transaction needs every range in the original buffer.
        let inserted = input.result(at: 0)
        var edits = padding
        let index = edits.firstIndex { $0.range.upperBound > inserted.location } ?? edits.endIndex
        for i in index..<edits.endIndex {
            guard edits[i].range.location >= inserted.upperBound else { return false }
            edits[i].range.location -= input.lengthChange
        }
        edits.insert(input, at: index)
        let caret = selection ?? NSRange(location: inserted.upperBound, length: 0)
        let changes = padding.map { EditorTextChange(range: $0.range, delta: $0.lengthChange) }
        let pairs = automaticPairsAfter?.compactMap { $0.remapped(after: changes) }
        return applyMultiEdits(edits, selections: MultiCaretEditing.mapped([caret], after: padding),
                               actionName: actionName ?? "Typing", automaticPairsAfter: pairs)
    }
}
