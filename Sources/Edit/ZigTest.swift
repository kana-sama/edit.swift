import Foundation

struct ZigTestDeclaration: Equatable, Sendable {
    struct Captures {
        struct Test {
            let scope: UInt32
            let header: Range<Int>
            let name: Range<Int>
            let isIdentifier: Bool
        }

        struct Definition {
            let scope: UInt32
            let name: Range<Int>
        }

        struct Scope {
            let id: UInt32
            let parent: UInt32
            let name: Range<Int>
            let isPublic: Bool
        }

        var tests: [Test] = []
        var definitions: [Definition] = []
        var scopes: [Scope] = []
    }

    private struct Namespace: Equatable, Sendable {
        var names: [String] = []
        var isPublic = true
    }

    var header: NSRange
    var definition: NSRange? = nil
    let name: String
    let namePrefix: String
    let nameLiteral: String
    private let namespace: Namespace

    var publicContainer: [String]? {
        namespace.isPublic && !namespace.names.isEmpty ? namespace.names : nil
    }

    func compilerName(in file: URL) -> String {
        let base = Self.quoted(file.deletingPathExtension().lastPathComponent).dropLast()
        let scopes = namespace.names.map { "." + $0.dropFirst().dropLast() }.joined()
        return base + scopes + namePrefix + nameLiteral.dropFirst()
    }

    var anchors: [Int] {
        if let definition { return [header.location, definition.location] }
        return [header.location]
    }

    static func read(_ captures: Captures, from units: [UInt16]) -> [Self] {
        func identifier(_ range: Range<Int>) -> ArraySlice<UInt16> {
            let token = units[range]
            if token.starts(with: "@\"".utf16), token.count >= 3 { return token.dropFirst(2).dropLast() }
            return token
        }

        let definitions = Dictionary(grouping: captures.definitions, by: \.scope).mapValues {
            Dictionary(grouping: $0.map(\.name), by: identifier)
        }
        var namespaces: [UInt32: Namespace] = [0: Namespace()]
        for scope in captures.scopes {
            guard var namespace = namespaces[scope.parent] else { continue }
            let token = String(decoding: units[scope.name], as: UTF16.self)
            namespace.names.append(token.hasPrefix("@\"") ? String(token.dropFirst()) : quoted(token))
            namespace.isPublic = namespace.isPublic && scope.isPublic
            namespaces[scope.id] = namespace
        }
        var anonymous: [UInt32: Int] = [:]
        return captures.tests.compactMap { capture in
            guard let namespace = namespaces[capture.scope] else { return nil }
            let header = NSRange(capture.header)
            guard !capture.name.isEmpty else {
                let ordinal = anonymous[capture.scope, default: 0]
                anonymous[capture.scope] = ordinal + 1
                return Self(header: header, name: "Unnamed test", namePrefix: ".test_", nameLiteral: quoted(String(ordinal)),
                            namespace: namespace)
            }
            let token = String(decoding: units[capture.name], as: UTF16.self)
            let literal = capture.isIdentifier && token.hasPrefix("@\"") ? String(token.dropFirst()) : token
            let prefix = capture.isIdentifier ? ".decltest." : ".test."
            let matches = capture.isIdentifier ? definitions[capture.scope]?[identifier(capture.name)] : nil
            let definition = matches?.count == 1 ? matches?.first.map { NSRange($0) } : nil
            if literal.first == "\"", literal.last == "\"", literal.count >= 2 {
                return Self(header: header, definition: definition, name: String(literal.dropFirst().dropLast()),
                            namePrefix: prefix, nameLiteral: literal, namespace: namespace)
            }
            guard capture.isIdentifier else { return nil }
            return Self(header: header, definition: definition, name: token, namePrefix: prefix, nameLiteral: quoted(token),
                        namespace: namespace)
        }
    }

    static func quoted(_ string: String) -> String {
        let contents = string.utf8.map { byte in
            if (0x20...0x7e).contains(byte), byte != 0x22, byte != 0x5c {
                return String(UnicodeScalar(byte))
            }
            return String(format: "\\x%02x", byte)
        }.joined()
        return "\"\(contents)\""
    }
}

struct ZigTestTarget: Sendable {
    let test: ZigTestDeclaration
    let file: URL
    let folder: URL?
}

// Zig's compiler filter matches substrings. Compare the complete compiler name before invoking a test.
final class ZigTestInvocation: Sendable {
    let target: ZigTestTarget
    let executable: URL
    let arguments: [String]
    let environment: [String: String]
    let directory: URL
    private let cache: ZigTestCache

    @concurrent static func prepare(_ target: ZigTestTarget, cacheRoot: URL) async throws -> ZigTestInvocation {
        let environment = await ShellEnvironment.shared.values
        try Task.checkCancellation()
        guard let executable = ShellEnvironment.executable(in: environment["PATH"] ?? "", named: "zig") else {
            throw RunError.zigUnavailable
        }
        let parent = target.file.deletingLastPathComponent()
        let discoveredRoot = LanguageServer.zls.projectRoot(in: target.folder ?? parent, activeFile: target.file,
                                                             previousRoot: nil, searchesParents: target.folder == nil) ?? parent
        let root = FileBuffer.canonicalURL(discoveredRoot)
        let project = await ZigProjectTest.find(executable: executable, environment: environment, directory: root,
                                                file: target.file)
        let containerSource = Self.containerSource(for: target.file)
        try Task.checkCancellation()
        return try ZigTestInvocation(target: target, directory: root, executable: executable,
                                     environment: environment, project: project, containerSource: containerSource, cacheRoot: cacheRoot)
    }

    private init(target: ZigTestTarget, directory: URL, executable: URL,
                 environment: [String: String], project: ZigProjectTest?, containerSource: String, cacheRoot: URL) throws {
        let file = target.file
        // Pass the full name as a Zig string literal, preserving escapes in the declaration.
        let selection = Self.selectionFlag + target.test.compilerName(in: file)
        let inputs = [Self.runner] + (project?.cacheInputs ?? [])
        let (cache, arguments) = try ZigTestCache.prepare(in: cacheRoot, project: directory, executable: executable,
                                                          inputs: inputs) { generated, staging in
            let runner = generated.appending(path: "runner.zig")
            if let staging {
                try Self.runner.write(to: staging.appending(path: "runner.zig"), atomically: true, encoding: .utf8)
            }
            let containers = try ZigTestCache.containerSource(containerSource, beside: generated)
            if let project {
                return try project.arguments(runner: runner, containers: containers, generated: generated, staging: staging)
                    + ["--", selection]
            }
            return ["test", "--dep", "__edit_test_source=root", "--dep", "__edit_test_containers", "-Mroot=\(file.path)",
                    "-M__edit_test_containers=\(containers.path)", "--test-runner", runner.path, "--test-cmd-bin", "--test-cmd", selection]
        }
        self.target = target
        self.cache = cache
        self.executable = executable
        self.arguments = arguments
        self.environment = environment.merging(["ZIG_LOCAL_CACHE_DIR": cache.local.path, "ZIG_GLOBAL_CACHE_DIR": cache.global.path]) {
            _, cachePath in cachePath
        }
        self.directory = directory
    }

    private static func containerSource(for file: URL) -> String {
        // Use the saved source so warm runs share one binary across its tests, including reruns from another file.
        let source = try? String(contentsOf: file, encoding: .utf8)
        let tests = source.flatMap { SyntaxEngine.Tree(source: $0, language: .zig, previous: nil)?.zigTests() } ?? []
        let paths = Set(tests.compactMap(\.publicContainer)).sorted { $0.lexicographicallyPrecedes($1) }
        let entries = paths.map { "&.{\($0.joined(separator: ", "))}" }.joined(separator: ", ")
        return "pub const paths: []const []const []const u8 = &.{\(entries)};\n"
    }

    var displayCommand: String {
        let command = ([executable.path] + arguments).map(Self.shellArgument).joined(separator: " ")
        return """
        $ cd \(Self.shellArgument(directory.path))
        $ export ZIG_LOCAL_CACHE_DIR=\(Self.shellArgument(cache.local.path))
        $ export ZIG_GLOBAL_CACHE_DIR=\(Self.shellArgument(cache.global.path))
        $ \(command)
        """.replacingOccurrences(of: "\n", with: "\r\n")
    }

    private static func shellArgument(_ argument: String) -> String {
        let unquoted = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_./-=+:")
        if !argument.isEmpty, argument.unicodeScalars.allSatisfy(unquoted.contains) { return argument }
        if argument.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) {
            return "$'" + argument.utf8.map { String(format: "\\x%02x", $0) }.joined() + "'"
        }
        return "'" + argument.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private enum RunError: LocalizedError {
        case zigUnavailable

        var errorDescription: String? { "Zig was not found on PATH." }
    }

    private static let selectionFlag = "--edit-test="
    private static let runner =
        """
        const std = @import("std");
        const builtin = @import("builtin");
        const selection_flag = "\(selectionFlag)";
        var logged_error = std.atomic.Value(bool).init(false);
        pub const std_options: std.Options = .{ .logFn = log };
        pub const main = if (@hasDecl(std.testing, "io_instance")) mainWithEnvironment else mainLegacy;

        comptime {
            // Zig discovers tests in a container only after analyzing that container.
            for (@import("__edit_test_containers").paths) |path| {
                var container = @import("__edit_test_source");
                for (path) |name| container = @field(container, name);
            }
        }

        fn mainWithEnvironment(init: std.process.Init.Minimal) !void {
            var args = std.process.Args.Iterator.init(init.args);
            return runSelected(init, &args);
        }

        fn mainLegacy() !void {
            var args = std.process.args();
            return runSelected({}, &args);
        }

        fn runSelected(init: anytype, args: anytype) !void {
            _ = args.next(); // executable
            const literal = while (args.next()) |arg| {
                if (std.mem.startsWith(u8, arg, selection_flag)) break arg[selection_flag.len..];
            } else return error.MissingTestSelection;
            const allocator = std.heap.page_allocator;
            const selected = try std.zig.string_literal.parseAlloc(allocator, literal);
            defer allocator.free(selected);
            for (builtin.test_functions) |test_fn| {
                if (!std.mem.eql(u8, test_fn.name, selected)) continue;
                return run(test_fn, init);
            }
            std.debug.print("Test not found: {s}\\n", .{selected});
            return error.TestNotFound;
        }

        fn run(test_fn: anytype, init: anytype) !void {
            if (@hasDecl(std.testing, "io_instance")) {
                std.testing.allocator_instance = .init(std.heap.page_allocator, .{});
                std.testing.io_instance = .init(std.testing.allocator, .{ .argv0 = .init(init.args), .environ = init.environ });
                if (@hasDecl(std.testing, "environ")) std.testing.environ = init.environ;
            } else {
                std.testing.allocator_instance = .{};
            }
            std.debug.print("{s}\\n", .{test_fn.name});
            const result = test_fn.func();
            if (@hasDecl(std.testing, "io_instance")) std.testing.io_instance.deinit();
            const leaks = std.testing.allocator_instance.deinit();
            if (if (@TypeOf(leaks) == usize) leaks != 0 else leaks != .ok) return error.TestLeakedMemory;
            if (logged_error.load(.monotonic)) return error.TestLoggedError;
            result catch |err| {
                if (err != error.SkipZigTest) return err;
                std.debug.print("Skipped\\n", .{});
                return;
            };
            std.debug.print("Passed\\n", .{});
        }

        fn log(comptime level: std.log.Level, comptime scope: @TypeOf(.default),
            comptime format: []const u8, args: anytype) void {
            if (level == .err) logged_error.store(true, .monotonic);
            std.log.defaultLog(level, scope, format, args);
        }

        pub fn fuzz(context: anytype, comptime testOne: anytype, options: anytype) !void {
            if (@hasDecl(std.testing, "Smith")) {
                for (options.corpus) |input| {
                    var smith: std.testing.Smith = .{ .in = input };
                    try testOne(context, &smith);
                }
                var smith: std.testing.Smith = .{ .in = "" };
                try testOne(context, &smith);
            } else {
                for (options.corpus) |input| try testOne(context, input);
                try testOne(context, "");
            }
        }
        """
}
