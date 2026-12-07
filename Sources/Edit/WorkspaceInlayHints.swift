import Foundation

@MainActor
final class WorkspaceInlayHints {
    private static let key = "inlay-hints-disabled-workspaces"
    private let defaults: UserDefaults?
    private var disabled: Set<String>

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        disabled = Set(defaults?.stringArray(forKey: Self.key) ?? [])
    }

    func isEnabled(in folder: URL?) -> Bool {
        !disabled.contains(folder?.standardizedFileURL.path ?? "")
    }

    func toggle(in folder: URL?) {
        let path = folder?.standardizedFileURL.path ?? ""
        if !disabled.insert(path).inserted { disabled.remove(path) }
        defaults?.set(disabled.sorted(), forKey: Self.key)
    }
}
