import Foundation

enum OpenWindowChoice: String {
    case automatic, new, reuse
}

struct ExternalOpen {
    let urls: [URL]
    let window: OpenWindowChoice
    let allowMissing: Bool

    init(urls: [URL], window: OpenWindowChoice = .automatic, allowMissing: Bool = false) {
        self.urls = urls
        self.window = window
        self.allowMissing = allowMissing
    }

    init?(launcherURL url: URL) {
        guard url.scheme == "dev-edit-swift", url.host == "open",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let choice = OpenWindowChoice(rawValue: items.first { $0.name == "window" }?.value ?? "automatic")
        else { return nil }
        var paths: [URL] = []
        for item in items where item.name == "path" {
            guard let path = item.value, path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
            paths.append(URL(filePath: path, directoryHint: .inferFromPath))
        }
        guard !paths.isEmpty || choice != .automatic else { return nil }
        self.init(urls: paths, window: choice, allowMissing: true)
    }

    init(arguments: ArraySlice<String>) {
        var choice = OpenWindowChoice.automatic
        var paths: [URL] = []
        var options = true
        for argument in arguments {
            switch argument {
            case "--" where options: options = false
            case "--force-user-env" where options, "--force-disable-user-env" where options: continue
            case "-n" where options, "--new-window" where options: choice = .new
            case "-r" where options, "--reuse-window" where options: choice = .reuse
            default: paths.append(URL(filePath: argument, directoryHint: .inferFromPath))
            }
        }
        self.init(urls: paths, window: choice, allowMissing: true)
    }
}

struct OpenFileTarget: Sendable {
    let url: URL
    let canonical: URL
    let identity: FileIdentity?
    let isDirectory: Bool

    @concurrent
    static func resolve(_ url: URL) async -> Self {
        let canonical = FileBuffer.canonicalURL(url)
        let info = FileIdentity.openTarget(at: canonical)
        return Self(url: url, canonical: canonical, identity: info.file, isDirectory: info.isDirectory)
    }
}
