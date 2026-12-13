import Foundation

@MainActor
final class FileUnicodeInput {
    private static let key = "fileUnicodeInputOverrides"
    private let defaults: UserDefaults?
    private var values: [String: Bool] {
        didSet { defaults?.set(values, forKey: Self.key) }
    }

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        values = defaults?.dictionary(forKey: Self.key) as? [String: Bool] ?? [:]
    }

    subscript(file: URL) -> Bool? {
        get { values[file.path] }
        set { values[file.path] = newValue }
    }

    func move(from source: URL, to destination: URL) {
        var updated = values
        for (path, enabled) in values {
            guard let suffix = DocumentWindow.worktreePathSuffix(from: source, to: URL(fileURLWithPath: path)) else { continue }
            updated.removeValue(forKey: path)
            updated[suffix.isEmpty ? destination.path : destination.appending(path: suffix).path] = enabled
        }
        if updated != values { values = updated }
    }
}
