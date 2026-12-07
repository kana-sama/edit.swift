import Foundation

struct LSPInlayHint: Equatable, Sendable {
    struct Parameter: Equatable, Sendable {
        // Both ranges are relative to their respective starts (callee and displayed label).
        var argument: NSRange
        var name: NSRange
    }

    var offset: Int
    let label: String
    var parameters: [Parameter] = []
}

struct LSPInlayHintResponse: Decodable, Sendable {
    private struct LabelPart: Decodable { let value: String }

    let position: LSPPosition
    let label: String
    let kind: Int?

    private enum CodingKeys: String, CodingKey { case position, label, kind }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        position = try values.decode(LSPPosition.self, forKey: .position)
        if let text = try? values.decode(String.self, forKey: .label) {
            label = text
        } else {
            label = try values.decode([LabelPart].self, forKey: .label).map(\.value).joined()
        }
        kind = try values.decodeIfPresent(Int.self, forKey: .kind)
    }

    func hint(in index: LSPTextIndex, language: SyntaxLanguage?) -> LSPInlayHint? {
        var label = label.components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        let isType = kind == 1 || (kind == nil && label.first == ":")
        let isParameter = kind == 2 || (kind == nil && !isType && label.last == ":")
        if isType && label.first == ":" {
            label = label.dropFirst().trimmingCharacters(in: .whitespaces)
        }
        if isParameter && label.last == ":" {
            label = label.dropLast().trimmingCharacters(in: .whitespaces)
        }
        guard !label.isEmpty,
              let offset = index.nsRange(.init(start: position, end: position), clampingColumns: false)?.location
        else { return nil }
        if language == .zig && isType { label = ZigInlayLabels.compactType(label) }
        if isType { label = ": " + label }
        if isParameter { label += ":" }
        return .init(offset: offset, label: label)
    }
}

private enum ZigInlayLabels {
    static func compactType(_ label: String) -> String {
        var rest = label[...]
        var result = ""
        while let first = rest.first {
            if first == "\"" || first == "'", let literal = quotedPrefix(in: rest) {
                result += literal
                rest = rest.dropFirst(literal.count)
            } else if isIdentifier(first) {
                let name = rest.prefix(while: isIdentifier)
                result += name
                rest = rest.dropFirst(name.count)
                if name == "error", rest.first == "{", let end = closingDelimiter(in: rest) {
                    result += "{...}"
                    rest = rest[rest.index(after: end)...]
                } else if rest.first == "(", let end = closingDelimiter(in: rest),
                          name.count + rest[...end].count > 30 {
                    result += "(...)"
                    rest = rest[rest.index(after: end)...]
                }
            } else {
                result.append(first)
                rest = rest.dropFirst()
            }
        }
        return result
    }

    private static func isIdentifier(_ character: Character) -> Bool {
        character == "_" || character.isLetter || character.isNumber
    }

    private static func quotedPrefix(in text: Substring) -> Substring? {
        let quote = text.first
        var escaped = false
        for index in text.indices.dropFirst() {
            let character = text[index]
            if character == quote && !escaped { return text[...index] }
            escaped = character == "\\" && !escaped
        }
        return nil
    }

    private static func closingDelimiter(in text: Substring) -> String.Index? {
        var closes: [Character] = []
        var index = text.startIndex
        while index < text.endIndex {
            switch text[index] {
            case "(": closes.append(")")
            case "[": closes.append("]")
            case "{": closes.append("}")
            case ")", "]", "}":
                guard closes.popLast() == text[index] else { return nil }
                if closes.isEmpty { return index }
            case "\"", "'":
                guard let literal = quotedPrefix(in: text[index...]) else { return nil }
                index = literal.endIndex
                continue
            default: break
            }
            text.formIndex(after: &index)
        }
        return nil
    }
}
