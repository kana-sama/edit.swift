import AppKit

/// The shortest matching spelling is also the Lean extension's Tab completion.
/// Keep the upstream order when two spellings have the same length.
private struct LeanAbbreviations {
    struct Match {
        let spelling: String
        let symbol: String
        var unique: Bool
    }

    static let prefixes: [String: Match] = {
        guard let url = Bundle.main.url(forResource: "abbreviations", withExtension: "json", subdirectory: "lean"),
              let data = try? Data(contentsOf: url),
              let pairs = try? JSONDecoder().decode([[String]].self, from: data) else { return [:] }
        var matches: [String: Match] = [:]
        for pair in pairs where pair.count == 2 {
            let spelling = pair[0]
            var prefix = ""
            for character in spelling {
                prefix.append(character)
                if var previous = matches[prefix], previous.spelling.count <= spelling.count {
                    previous.unique = false
                    matches[prefix] = previous
                } else {
                    matches[prefix] = Match(spelling: spelling, symbol: pair[1], unique: matches[prefix] == nil)
                }
            }
        }
        return matches
    }()
}

struct LeanUnicodeInput {
    let prefix: String
    let carets: [NSRange]
}

extension EditorTextView {
    func beginLeanInput(typing character: String) -> String? {
        guard syntaxLanguage == .lean, !hasMarkedText(), isEditable else { return nil }
        if let current = leanUnicodeInput, current.carets == caretSelections {
            let extended = current.prefix + character
            if LeanAbbreviations.prefixes[extended] != nil { return extended }
            _ = convertLeanInput()
        }
        return character == "\\" ? "" : nil
    }

    func trackLeanInput(_ prefix: String) {
        let carets = caretSelections
        guard let text = textStorage?.mutableString,
              leanInputRanges(prefix, at: carets, in: text) != nil else { return }
        leanUnicodeInput = LeanUnicodeInput(prefix: prefix, carets: carets)
        if let match = LeanAbbreviations.prefixes[prefix], match.unique, match.spelling == prefix {
            _ = convertLeanInput()
        }
    }

    private func leanInputRanges(_ prefix: String, at carets: [NSRange], in text: NSString) -> [NSRange]? {
        let sequence = "\\" + prefix
        let length = sequence.utf16.count
        var ranges: [NSRange] = []
        for caret in carets {
            guard caret.length == 0, caret.location >= length, caret.location <= text.length else { return nil }
            let range = NSRange(location: caret.location - length, length: length)
            guard text.substring(with: range) == sequence else { return nil }
            ranges.append(range)
        }
        return ranges
    }

    @discardableResult
    func convertLeanInput() -> Bool {
        defer { leanUnicodeInput = nil }
        guard syntaxLanguage == .lean, !hasMarkedText(), !isRenamingSymbol,
              let input = leanUnicodeInput, input.carets == caretSelections,
              let match = LeanAbbreviations.prefixes[input.prefix], let text = textStorage?.mutableString,
              let ranges = leanInputRanges(input.prefix, at: input.carets, in: text) else { return false }
        let parts = match.symbol.components(separatedBy: "$CURSOR")
        let result = parts.joined()
        let edits = ranges.map { range in
            LineEditing.Edit(range: range, replacement: result,
                             selection: NSRange(location: range.location + parts[0].utf16.count, length: 0))
        }
        let plan = MultiCaretEditing.typingPlan(edits)
        return applyMultiEdits(plan.edits, selections: plan.selections, actionName: "Insert Lean Symbol")
    }
}
