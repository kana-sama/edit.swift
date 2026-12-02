import Foundation

enum ShellEnvironmentCheck {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = "Shell environment: " + message }
    }

    static func run() async throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.appending(path: "Edit shell \(UUID())", directoryHint: .isDirectory)
        let bin = home.appending(path: "Tool Chain", directoryHint: .isDirectory)
        try files.createDirectory(at: bin, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: home) }
        let profile = home.appending(path: ".zprofile")
        let rc = home.appending(path: ".zshrc")
        try "export FROM_LOGIN=login\n".write(to: profile, atomically: true, encoding: .utf8)
        try """
            print banner
            print started >> "$ZDOTDIR/count"
            [[ $EDIT_RESOLVING_ENVIRONMENT == 1 && $VSCODE_RESOLVING_ENVIRONMENT == 1 ]] || exit 42
            export PATH="$ZDOTDIR/Tool Chain:$PATH"
            export FROM_RC=$'value=1\\nline 2'
            unset OBSOLETE
            """.write(to: rc, atomically: true, encoding: .utf8)
        let tool = bin.appending(path: "check-tool")
        try "#!/bin/sh\nprintf '%s' \"$FROM_LOGIN:$FROM_RC\"\n".write(to: tool, atomically: true, encoding: .utf8)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        let inherited = ["HOME": home.path, "ZDOTDIR": home.path, "SHELL": "/bin/zsh", "PATH": "/usr/bin:/bin", "OBSOLETE": "1"]
        let gui = ShellEnvironment(inherited: inherited, capture: true, home: home, timeout: 5)
        async let first = gui.values
        async let second = gui.values
        let (env, other) = await (first, second)
        guard env == other, env["FROM_LOGIN"] == "login", env["FROM_RC"] == "value=1\nline 2",
              env["OBSOLETE"] == nil, env["EDIT_RESOLVING_ENVIRONMENT"] == nil, env["VSCODE_RESOLVING_ENVIRONMENT"] == nil,
              let executable = ShellEnvironment.executable(in: env["PATH"] ?? "", named: "check-tool") else {
            throw Failure("expected the interactive login shell’s exports")
        }
        let output = try await JJCommand.run(executable, arguments: [], in: home, environment: env, limit: 256, timeout: 2)
        guard output.status == 0, output.stdout == Data("login:value=1\nline 2".utf8) else {
            throw Failure("a tool on the resolved PATH did not inherit the same exports")
        }

        try "exit 37\n".write(to: rc, atomically: true, encoding: .utf8)
        let cached = await gui.values
        let count = try String(contentsOf: home.appending(path: "count"), encoding: .utf8)
        guard cached == env, count == "started\n" else { throw Failure("ran the shell again for a later consumer") }
        let cli = ShellEnvironment(inherited: inherited, capture: false, home: home, timeout: 5)
        guard await cli.values == inherited, cli.resolution == nil else { throw Failure("replaced CLI exports") }
        let failed = ShellEnvironment(inherited: inherited, capture: true, home: home, timeout: 5)
        guard await failed.values == inherited, await failed.resolution?.value.warning?.contains("37") == true else {
            throw Failure("lost the launch environment or the shell exit status after a failure")
        }
        try "exec /bin/sleep 30\n".write(to: rc, atomically: true, encoding: .utf8)
        let stalled = ShellEnvironment(inherited: inherited, capture: true, home: home, timeout: 0.2)
        guard await stalled.values == inherited, await stalled.resolution?.value.warning?.contains("longer") == true else {
            throw Failure("failed to recover from a stalled shell")
        }
    }
}
