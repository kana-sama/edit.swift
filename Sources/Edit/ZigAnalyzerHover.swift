import Foundation

enum ZigAnalyzerHover {
    typealias Section = EditorHoverPresentation.Section
    private typealias Parts = ArraySlice<Substring>

    static func sections(in markdown: String) -> [Section]? {
        var parts = paragraphs(in: markdown)[...]
        let loading = "_The project is still loading, so this result may be incomplete._"
        let hasNote = parts.suffix(2).elementsEqual(["---", Substring(loading)])
        if hasNote { parts = parts.dropLast(2) }

        var sections: [Section] = []
        var fields: [Section] = []
        var builtin = true // Some builtins have documentation and an inferred result but no signature.
        if let first = parts.first, let signature = zigCode(first) {
            sections.append(code(.declaration, signature))
            builtin = signature.hasPrefix("@")
            parts = parts.dropFirst()
            fields = readFields(from: &parts)
        }
        var body = parts
        for index in parts.indices where index >= body.startIndex {
            let marker = parts[index]
            let inferred = builtin && marker == "Inferred result:"
            guard marker == "---" || inferred else { continue }
            var next = parts[(index + 1)...]
            guard let first = next.popFirst(), let signature = zigCode(first) else { continue }
            let nextFields = readFields(from: &next)
            // The analyzer identifies every expanded alternative by its inference source.
            guard inferred || (!sections.isEmpty && nextFields.contains { $0.kind == .source }) else { continue }
            sections += documentation(body[..<index], in: markdown) + fields
            sections.append(code(inferred ? .inferredResult : .instance, signature))
            fields = nextFields
            body = next
            builtin = false
        }

        if sections.isEmpty {
            // Configuration hovers are prose followed by an optional default and example.
            if body.count >= 2, body[body.endIndex - 2] == "Example:", let example = body.last.flatMap(zigCode) {
                fields.append(code(.example, example))
                body = body.dropLast(2)
            }
            if let last = body.last, let value = inlineCode(last, prefix: "Default: `") {
                fields.insert(code(.defaultValue, value), at: 0)
                body = body.dropLast()
            }
            guard !fields.isEmpty || hasNote else { return nil }
        } else {
            while let last = body.last,
                  last.wholeMatch(of: /Refers to [0-9]+ other declarations? under other instances; go to definition lists them|Takes [0-9]+ other values? at other exits of the block/) != nil {
                body = body.dropLast()
                // Both summaries can follow the same declaration. Keep their server order.
                let insertion = fields.firstIndex { $0.kind == .instances } ?? fields.endIndex
                fields.insert(text(.instances, last), at: insertion)
            }
        }
        sections += documentation(body, in: markdown) + fields
        if hasNote { sections.append(text(.note, Substring(loading))) }
        return sections
    }

    static func bindingType(in markdown: String, named name: String) -> String? {
        guard let opening = markdown.range(of: "```zig\n", options: .anchored),
              let closing = markdown[opening.upperBound...].range(of: "\n```") else { return nil }
        let declaration = markdown[opening.upperBound..<closing.lowerBound]
        for prefix in ["\(name): ", "const \(name): ", "var \(name): "] where declaration.hasPrefix(prefix) {
            let typeAndValue = declaration.dropFirst(prefix.count)
            let end = typeAndValue.range(of: " = ")?.lowerBound ?? typeAndValue.endIndex
            return typeAndValue[..<end].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }

    private static func readFields(from parts: inout Parts) -> [Section] {
        var fields: [Section] = []
        while let part = parts.first {
            if let layout = part.wholeMatch(of: /size: ([0-9]+) · align: ([0-9]+)/) {
                fields.append(bytes(.size, layout.1))
                fields.append(bytes(.alignment, layout.2))
            } else if let offset = part.wholeMatch(of: /offset: ([0-9]+)/) {
                fields.append(bytes(.offset, offset.1))
            } else if let name = inlineCode(part, prefix: "fqn: `") {
                fields.append(code(.fullName, name))
            } else if let errors = inlineCode(part, prefix: "errors: `") {
                fields.append(code(.errors, errors))
            } else if let file = part.wholeMatch(of: /Embedded file (`.+`: [0-9]+ bytes)/) {
                var content = String(file.1)
                if let preview = parts.dropFirst().first, let opening = preview.split(whereSeparator: \.isNewline).first,
                   opening.wholeMatch(of: /`{3,}text/) != nil {
                    content += "\n\n" + preview
                    parts = parts.dropFirst()
                }
                fields.append(text(.embeddedFile, content[...]))
            } else if part.wholeMatch(of: /(?:at .+, )?inferred from (?:the call at|iteration [0-9]+ of the loop at|the exit at|the end of the block at) .+/) != nil {
                fields.append(text(.source, part))
            } else { break }
            parts = parts.dropFirst()
        }
        return fields
    }

    private static func bytes(_ kind: Section.Kind, _ count: Substring) -> Section {
        let unit = count == "1" ? "byte" : "bytes"
        return Section(kind: kind, content: EditorHoverContent(text: "\(count) \(unit)", isMarkdown: false))
    }

    private static func code(_ kind: Section.Kind, _ value: Substring) -> Section {
        Section(kind: kind, content: EditorHoverContent(code: [String(value)], language: .zig))
    }

    private static func text(_ kind: Section.Kind, _ value: Substring) -> Section {
        Section(kind: kind, content: EditorHoverContent(text: String(value), isMarkdown: true))
    }

    private static func documentation(_ parts: Parts, in markdown: String) -> [Section] {
        guard let first = parts.first, let last = parts.last else { return [] }
        return [text(.documentation, markdown[first.startIndex..<last.endIndex])]
    }

    private static func inlineCode(_ part: Substring, prefix: String) -> Substring? {
        guard part.hasPrefix(prefix), part.hasSuffix("`"), !part.contains(where: \.isNewline) else { return nil }
        let value = part.dropFirst(prefix.count).dropLast()
        return value.isEmpty ? nil : value
    }

    private static func zigCode(_ part: Substring) -> Substring? {
        guard part.hasPrefix("```zig\n"), part.hasSuffix("\n```") else { return nil }
        let value = part.dropFirst(7).dropLast(4)
        guard !value.isEmpty, !value.split(whereSeparator: \.isNewline).contains("```") else { return nil }
        return value
    }

    // Server fields occupy whole paragraphs. Blank lines and metadata examples inside a fence
    // belong to that fence. Keep original source ranges for the Markdown documentation renderer.
    private static func paragraphs(in markdown: String) -> [Substring] {
        var result: [Substring] = []
        var current: Range<String.Index>?
        var fence = HoverMarkdownFence()
        for line in markdown.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            if !fence.contains(line), line.isEmpty {
                if let current { result.append(markdown[current]) }
                current = nil
            } else {
                current = (current?.lowerBound ?? line.startIndex)..<line.endIndex
            }
        }
        if let current { result.append(markdown[current]) }
        return result
    }
}
