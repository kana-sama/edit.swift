import Foundation

/// Turn the server's argument labels into one signature per call, outside text layout.
enum InlaySignatures {
    private struct Argument {
        let start: Int
        var end: Int
        var name: String?
        var nested: [LSPInlayHint] = []
    }

    private struct Call {
        let opening: Int
        let depth: Int
        var arguments: [Argument]

        init(opening: Int, depth: Int) {
            self.opening = opening
            self.depth = depth
            arguments = [Argument(start: opening + 1, end: opening + 1)]
        }

        func labels(in text: NSString) -> [LSPInlayHint] {
            guard arguments.contains(where: { $0.name != nil }),
                  let callee = identifier(before: opening, in: text) else {
                return arguments.flatMap(\.nested)
            }
            var label = text.substring(with: callee) + "("
            var parameters: [LSPInlayHint.Parameter] = []
            var separate: [LSPInlayHint] = []
            for argument in arguments {
                guard let name = argument.name else {
                    separate += argument.nested
                    continue
                }
                if !parameters.isEmpty { label += ", " }
                parameters.append(.init(
                    argument: NSRange(location: argument.start - callee.location, length: argument.end - argument.start),
                    name: NSRange(location: label.utf16.count, length: name.utf16.count)
                ))
                label += name
                if argument.nested.count == 1, let child = argument.nested.first {
                    label += ": "
                    let base = label.utf16.count
                    for var parameter in child.parameters {
                        parameter.name.location += base
                        parameter.argument.location += child.offset - callee.location
                        parameters.append(parameter)
                    }
                    label += child.label
                } else {
                    separate += argument.nested
                }
            }
            label += ")"
            return [.init(offset: callee.location, label: label, parameters: parameters)] + separate
        }
    }

    private static func identifier(before offset: Int, in text: NSString) -> NSRange? {
        var end = offset
        while end > 0, [9, 32].contains(text.character(at: end - 1)) { end -= 1 }
        guard var range = EditorWordBoundary.plainText.wordRange(containing: end - 1, within: 0..<end, in: text)
        else { return nil }
        if range.location > 0, text.character(at: range.location - 1) == 64 {
            range.location -= 1
            range.length += 1
        }
        return range
    }

    @concurrent static func labels(_ hints: [LSPInlayHint], in source: String, ignoring ignored: [NSRange]) async throws -> [LSPInlayHint] {
        let text = source as NSString
        var result: [LSPInlayHint] = []
        var names: [Int: String] = [:]
        for hint in hints {
            if hint.label.hasPrefix(": "), let name = identifier(before: hint.offset, in: text) {
                result.append(.init(offset: name.location, label: text.substring(with: name) + hint.label))
            } else if hint.label.hasSuffix(":") {
                names[hint.offset] = String(hint.label.dropLast())
            } else {
                result.append(hint)
            }
        }
        guard !names.isEmpty else { return result }
        // Match the original UTF-16 positions, skipping the same strings and comments as bracket navigation.
        var calls: [Call] = []
        var depth = 0
        var skip = ignored[...]
        var offset = 0
        while offset < text.length {
            if offset.isMultiple(of: 4096) { try Task.checkCancellation() }
            let top = calls.count - 1
            let direct = top >= 0 && calls[top].depth == depth
            if direct, let name = names[offset] {
                let index = calls[top].arguments.count - 1
                calls[top].arguments[index].name = name
            }
            while let range = skip.first, range.upperBound <= offset { skip.removeFirst() }
            if let range = skip.first, range.location <= offset {
                offset = range.upperBound
                continue
            }
            switch text.character(at: offset) {
            case 40: // (
                calls.append(Call(opening: offset, depth: depth))
            case 91, 123: depth += 1
            case 93, 125: depth = max(0, depth - 1)
            case 44 where direct: // ,
                let index = calls[top].arguments.count - 1
                calls[top].arguments[index].end = offset
                calls[top].arguments.append(Argument(start: offset + 1, end: offset + 1))
            case 41 where direct: // )
                var call = calls.removeLast()
                call.arguments[call.arguments.count - 1].end = offset
                let labels = call.labels(in: text)
                if !labels.isEmpty, top > 0, calls[top - 1].depth == depth {
                    let argument = calls[top - 1].arguments.count - 1
                    calls[top - 1].arguments[argument].nested += labels
                } else {
                    result += labels
                }
            default: break
            }
            offset += 1
        }
        for call in calls { result += call.arguments.flatMap(\.nested) }
        return result.sorted { $0.offset < $1.offset }
    }
}
