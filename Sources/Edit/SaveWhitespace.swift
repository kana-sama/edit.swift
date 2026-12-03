import Foundation

enum SaveWhitespace {
    static func deletions(in text: NSString) -> [EditorTextEdit] {
        guard text.length > 0 else { return [] }

        let lastContent = text.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted, options: .backwards)
        let lastLine = LineEditing.line(at: lastContent.location == NSNotFound ? 0 : lastContent.location, in: text)
        var edits: [EditorTextEdit] = []
        var start = 0
        while start < lastLine.end {
            let line = LineEditing.line(at: start, in: text)
            let contents = NSRange(location: start, length: line.contentEnd - start)
            let last = text.rangeOfCharacter(from: CharacterSet.whitespaces.inverted, options: .backwards, range: contents)
            let trimFrom = last.location == NSNotFound ? start : last.upperBound
            if trimFrom < line.contentEnd {
                edits.append(.init(range: NSRange(trimFrom..<line.contentEnd), text: ""))
            }
            start = line.end
        }
        if lastLine.end < text.length {
            edits.append(.init(range: NSRange(lastLine.end..<text.length), text: ""))
        }
        return edits
    }
}

@MainActor
final class FileSaveCleanup {
    private static let key = "filesWithoutSaveCleanup"
    private let defaults: UserDefaults?
    private var disabledPaths: Set<String>

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        disabledPaths = Set(defaults?.stringArray(forKey: Self.key) ?? [])
    }

    func isEnabled(for file: URL) -> Bool { !disabledPaths.contains(file.path) }

    func setEnabled(_ enabled: Bool, for file: URL) {
        if enabled {
            guard disabledPaths.remove(file.path) != nil else { return }
        } else {
            guard disabledPaths.insert(file.path).inserted else { return }
        }
        persist()
    }

    func move(from source: URL, to destination: URL) {
        let moved = disabledPaths.compactMap { path -> (String, String)? in
            guard let suffix = DocumentWindow.worktreePathSuffix(from: source, to: URL(fileURLWithPath: path)) else {
                return nil
            }
            return (path, suffix.isEmpty ? destination.path : destination.appending(path: suffix).path)
        }
        guard !moved.isEmpty else { return }
        disabledPaths.subtract(moved.map { $0.0 })
        disabledPaths.formUnion(moved.map { $0.1 })
        persist()
    }

    private func persist() {
        defaults?.set(disabledPaths.sorted(), forKey: Self.key)
    }
}
