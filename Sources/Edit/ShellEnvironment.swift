import Darwin
import Foundation

/// One environment for the lifetime of the editor, including concurrent requests during startup.
struct ShellEnvironment: Sendable {
    static let launchArguments = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-psn_") }
    static let shared: ShellEnvironment = {
        let inherited = ProcessInfo.processInfo.environment
        let options = launchArguments.prefix { $0 != "--" }
        let fromCLI = inherited["EDIT_CLI"] == "1" || getppid() != 1
        let capture = !options.contains("--force-disable-user-env") && (!fromCLI || options.contains("--force-user-env"))
        let configured = UserDefaults.standard.object(forKey: "application.shellEnvironmentResolutionTimeout") as? NSNumber
        return ShellEnvironment(inherited: inherited, capture: capture, home: FileManager.default.homeDirectoryForCurrentUser,
                                timeout: min(120, max(1, configured?.doubleValue ?? 10)))
    }()

    struct Resolution: Sendable {
        let values: [String: String]
        var warning: String?
    }

    let inherited: [String: String]
    let resolution: Task<Resolution, Never>?
    var values: [String: String] {
        get async { await resolution?.value.values ?? inherited }
    }

    init(inherited: [String: String], capture: Bool, home: URL, timeout: TimeInterval) {
        var environment = inherited
        environment.removeValue(forKey: "EDIT_CLI")
        self.inherited = environment
        resolution = capture ? Task.detached { [environment] in
            await Self.resolve(environment, home: home, timeout: timeout)
        } : nil
    }

    static func systemShell(in environment: [String: String]) -> String {
        let shell = environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 }
            ?? getpwuid(getuid())?.pointee.pw_shell.map { String(cString: $0) }
            ?? "/bin/sh"
        return shell == "/bin/false" ? "/bin/bash" : shell
    }

    private static let reader = "EDIT_SHELL_ENV_READER"

    // Run before AppKit starts. JSON escapes multiline values and the random framing excludes shell banners.
    static func printIfRequested() throws -> Bool {
        let args = CommandLine.arguments
        guard args.count == 3, args[1] == "--print-shell-environment", UUID(uuidString: args[2]) != nil,
              ProcessInfo.processInfo.environment[reader] != nil else { return false }
        var output = Data(args[2].utf8)
        output.append(try JSONEncoder().encode(ProcessInfo.processInfo.environment))
        output.append(contentsOf: args[2].utf8)
        try FileHandle.standardOutput.write(contentsOf: output)
        return true
    }

    private static func resolve(_ inherited: [String: String], home: URL, timeout: TimeInterval) async -> Resolution {
        let shell = systemShell(in: inherited)
        let marker = UUID().uuidString
        let arguments = "--print-shell-environment " + marker
        var probe = inherited
        probe[reader] = Bundle.main.executableURL?.path
        probe["EDIT_RESOLVING_ENVIRONMENT"] = "1"
        probe["VSCODE_RESOLVING_ENVIRONMENT"] = "1"

        let shellArguments: [String]
        switch URL(filePath: shell).lastPathComponent {
        case "pwsh", "pwsh-preview", "powershell", "powershell-preview":
            shellArguments = ["-Login", "-Command", "& $env:\(reader) \(arguments)"]
        case "nu":
            shellArguments = ["-i", "-l", "-c", "^$env.\(reader) \(arguments)"]
        case "xonsh":
            shellArguments = ["-i", "-l", "-c", "/usr/bin/env $\(reader) \(arguments)"]
        case "csh", "tcsh":
            shellArguments = ["-ic", "\"$\(reader)\" \(arguments)"]
        default:
            shellArguments = ["-i", "-l", "-c", "\"$\(reader)\" \(arguments)"]
        }

        do {
            let result = try await JJCommand.run(URL(filePath: shell), arguments: shellArguments, in: home,
                                                 environment: probe, limit: 2 * 1024 * 1024, timeout: timeout)
            guard result.status == 0 else {
                return Resolution(values: inherited, warning: "\(shell) exited with status \(result.status).")
            }
            guard let start = result.stdout.range(of: Data((marker + "{").utf8)),
                  let end = result.stdout[start.upperBound...].range(of: Data(("}" + marker).utf8)),
                  var values = try? JSONDecoder().decode([String: String].self,
                      from: result.stdout[(start.upperBound - 1)...end.lowerBound])
            else { return Resolution(values: inherited, warning: "\(shell) did not return its environment.") }
            for key in [reader, "EDIT_RESOLVING_ENVIRONMENT", "VSCODE_RESOLVING_ENVIRONMENT", "XDG_RUNTIME_DIR"] {
                values[key] = inherited[key]
            }
            return Resolution(values: values)
        } catch JJCommand.Failure.timedOut {
            return Resolution(values: inherited, warning: "\(shell) took longer than \(timeout.formatted()) seconds to start.")
        } catch {
            return Resolution(values: inherited, warning: "Could not read the environment from \(shell).")
        }
    }

    static func executable(in path: String, named name: String) -> URL? {
        guard !path.isEmpty else { return nil }
        let files = FileManager.default
        let current = URL(filePath: files.currentDirectoryPath, directoryHint: .isDirectory)
        for entry in path.split(separator: ":", omittingEmptySubsequences: false) {
            let directory = entry.isEmpty ? current : URL(filePath: String(entry), directoryHint: .isDirectory, relativeTo: current)
            let candidate = directory.appending(path: name).standardizedFileURL
            var isDirectory: ObjCBool = false
            if files.fileExists(atPath: candidate.path, isDirectory: &isDirectory), !isDirectory.boolValue,
               files.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        return nil
    }
}
