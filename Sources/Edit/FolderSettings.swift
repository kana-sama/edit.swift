import Foundation

struct FolderSettings {
    let folder: URL

    private struct Zig: Decodable {
        let zlsPath: String?

        enum CodingKeys: String, CodingKey {
            case zlsPath = "zls_path"
        }
    }

    private struct SettingsError: LocalizedError {
        let errorDescription: String?
        init(_ reason: String) { errorDescription = ".edit/zig.json: \(reason)" }
    }

    func zlsExecutable() throws -> URL? {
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

        let settings: Zig
        do {
            settings = try JSONDecoder().decode(Zig.self, from: data)
        } catch {
            throw SettingsError("Expected a JSON object with an optional string named zls_path.")
        }
        guard let path = settings.zlsPath else { return nil }
        guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !path.utf8.contains(0) else {
            throw SettingsError("zls_path must contain a file path.")
        }
        let expanded = (path as NSString).expandingTildeInPath
        let base = URL(filePath: folder.path, directoryHint: .isDirectory)
        let executable = URL(filePath: expanded, directoryHint: .notDirectory, relativeTo: base).standardizedFileURL
        let target = executable.resolvingSymlinksInPath()
        guard (try? target.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              FileManager.default.isExecutableFile(atPath: target.path) else {
            throw SettingsError("zls_path does not point to an executable file: \(executable.path)")
        }
        return executable
    }
}
