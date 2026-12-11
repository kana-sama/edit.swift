import Foundation

struct LSPQuickFixContext: Equatable, Sendable {
    var range: LSPRange
    var diagnostics: [Data]
}

extension LSPPublishedDiagnostics {
    /// Preserve each server's opaque diagnostic data, codes, notes and source when requesting fixes.
    func quickFixContexts(wire: Data, index: LSPTextIndex) -> [Int: LSPQuickFixContext] {
        guard let message = try? JSONSerialization.jsonObject(with: wire) as? [String: Any],
              let params = message["params"] as? [String: Any],
              let raw = params["diagnostics"] as? [[String: Any]], raw.count == diagnostics.count else { return [:] }
        var rows: [Int: LSPQuickFixContext] = [:]
        for (diagnostic, object) in zip(diagnostics, raw) {
            let range = diagnostic.range
            guard diagnostic.editorSeverity != nil, index.nsRange(range) != nil,
                  let end = index.lineContentEnd(at: range.start.line),
                  let wire = try? JSONSerialization.data(withJSONObject: object, options: .sortedKeys) else { continue }
            if let previous = rows[end]?.range {
                rows[end]?.range = .init(start: min(previous.start, range.start), end: max(previous.end, range.end))
                rows[end]?.diagnostics.append(wire)
            } else {
                rows[end] = .init(range: range, diagnostics: [wire])
            }
        }
        return rows
    }
}

struct LSPQuickFix: Sendable {
    let title: String
    let preferred: Bool
    let edits: [EditorTextEdit]

    struct Response: Decodable {
        private struct Diagnostic: Decodable { let range: LSPRange }
        private enum CodingKeys: String, CodingKey { case title, kind, command, disabled, isPreferred, edit, diagnostics }

        private let title: String
        private let preferred: Bool
        private let edit: LSPWorkspaceEdit?
        private let diagnostics: [Diagnostic]

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            title = (try? values.decode(String.self, forKey: .title)) ?? ""
            preferred = (try? values.decode(Bool.self, forKey: .isPreferred)) ?? false
            diagnostics = (try? values.decode([Diagnostic].self, forKey: .diagnostics)) ?? []
            let kind = try? values.decode(String.self, forKey: .kind)
            guard !title.isEmpty, !values.contains(.disabled), !values.contains(.command),
                  kind == nil || kind == "quickfix" || kind?.hasPrefix("quickfix.") == true else {
                edit = nil
                return
            }
            // A resource operation or other unsupported edit disqualifies the whole action.
            edit = try? values.decode(LSPWorkspaceEdit.self, forKey: .edit)
        }

        func fix(in snapshot: LSPDocument, index: LSPTextIndex, context: LSPQuickFixContext,
                 server: LanguageServer) -> LSPQuickFix? {
            guard let url = snapshot.url, let documents = edit?.documents, !documents.isEmpty,
                  documents.allSatisfy({ $0.url.standardizedFileURL == url.standardizedFileURL &&
                      ($0.version == nil || $0.version == snapshot.revision) }) else { return nil }
            let changes = documents.flatMap(\.edits)
            let line = context.range.start.line
            if !diagnostics.isEmpty {
                guard diagnostics.contains(where: { $0.range.start.line == line }) else { return nil }
            } else if server == .zls {
                // ZLS returns fixes for the whole AST even when asked for one diagnostic's range.
                guard changes.contains(where: { $0.range.start.line <= line && $0.range.end.line >= line }) else { return nil }
            }
            guard let edits = try? EditorLanguageAssistance.orderedEdits(EditorLanguageAssistance.edits(changes, in: index)),
                  !edits.isEmpty else { return nil }
            return .init(title: title, preferred: preferred, edits: edits)
        }
    }
}
