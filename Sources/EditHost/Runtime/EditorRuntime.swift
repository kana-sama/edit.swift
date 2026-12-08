import AppKit
import Darwin

@MainActor
public protocol EditorRuntime: AnyObject {
    func run() throws
    func prepareUpdate(_ session: Data) async throws -> @MainActor ([EditorRuntimeWindow]) -> Void
}

@MainActor
public struct EditorRuntimeWindow {
    public let window: EditorDocumentWindow
    public let terminals: [UUID: TerminalSessionView]
    public let terminalState: Data?
    public let renderedMarkdown: NSView?

    public init(window: EditorDocumentWindow, terminals: [UUID: TerminalSessionView], terminalState: Data?,
                renderedMarkdown: NSView?) {
        self.window = window
        self.terminals = terminals
        self.terminalState = terminalState
        self.renderedMarkdown = renderedMarkdown
    }
}

@MainActor
public final class EditorRuntimeLoader {
    public static let shared = EditorRuntimeLoader()
    public private(set) var current: (any EditorRuntime)?
    public let applicationURL = Bundle.main.bundleURL
    private var libraries: [URL: UnsafeMutableRawPointer] = [:]
    public private(set) var buildInfo: [String: Any] = [:]

    private init() {}

    public func readBuildInfo() throws -> [String: Any] {
        let data = try Data(contentsOf: applicationURL.appending(path: "Contents/Info.plist"))
        guard let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              info["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier else {
            throw Failure("The installed bundle is not Edit.")
        }
        return info
    }

    public func makeRuntime(from info: [String: Any]) throws -> any EditorRuntime {
        guard let core = info["EditCoreModule"] as? String, !core.isEmpty,
              core.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }) else {
            throw Failure("The installed bundle does not contain a compatible editor module.")
        }
        let path = applicationURL.appending(path: "Contents/Frameworks/lib\(core).dylib")
        let library: UnsafeMutableRawPointer
        if let existing = libraries[path] {
            library = existing
        } else {
            // Swift registers type metadata for the lifetime of the host process.
            guard let loaded = dlopen(path.path, RTLD_LOCAL | RTLD_NOW | RTLD_FIRST) else {
                throw Failure(dlerror().map { String(cString: $0) } ?? "Could not load the editor module.")
            }
            libraries[path] = loaded
            library = loaded
        }
        guard let entry = dlsym(library, "edit_create_runtime_v1") else {
            throw Failure("The installed editor module has an incompatible entry point.")
        }
        let create = unsafeBitCast(entry, to: (@convention(c) () -> UnsafeMutableRawPointer).self)
        let object = Unmanaged<AnyObject>.fromOpaque(create()).takeRetainedValue()
        guard let runtime = object as? any EditorRuntime else {
            throw Failure("The installed editor module has an incompatible interface.")
        }
        return runtime
    }

    public func install(_ runtime: any EditorRuntime, buildInfo: [String: Any]) {
        current = runtime
        self.buildInfo = buildInfo
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
}
