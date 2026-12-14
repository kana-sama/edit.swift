import Foundation

struct FolderSettings {
    let folder: URL

    private struct SettingsError: LocalizedError {
        let errorDescription: String?
        init(_ reason: String) { errorDescription = ".edit/zig.json: \(reason)" }
    }

    func zigExecutable(for server: LanguageServer) throws -> URL? {
        let key: String
        switch server {
        case .zls: key = "zls_path"
        case .zigAnalyzer: key = "zig_analyzer_path"
        default: return nil
        }
        let file = folder.appending(path: ".edit/zig.json", directoryHint: .notDirectory)
        let data: Data
        do {
            let target = file.resolvingSymlinksInPath()
            guard try target.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw SettingsError("Expected a regular file.")
            }
            data = try Data(contentsOf: target)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        } catch let error as CocoaError {
            throw SettingsError(error.localizedDescription)
        }

        guard let settings = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw SettingsError("Expected a JSON object.")
        }
        guard let value = settings[key], !(value is NSNull) else { return nil }
        guard let path = value as? String else { throw SettingsError("\(key) must be a string.") }
        guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !path.utf8.contains(0) else {
            throw SettingsError("\(key) must contain a file path.")
        }
        let expanded = (path as NSString).expandingTildeInPath
        let base = URL(filePath: folder.path, directoryHint: .isDirectory)
        let executable = URL(filePath: expanded, directoryHint: .notDirectory, relativeTo: base).standardizedFileURL
        let target = executable.resolvingSymlinksInPath()
        guard (try? target.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              FileManager.default.isExecutableFile(atPath: target.path) else {
            throw LanguageServerLaunch.Missing(".edit/zig.json: \(key) does not point to an executable file: \(executable.path)")
        }
        return executable
    }
}
