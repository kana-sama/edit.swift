// swift-tools-version: 6.4
import Foundation
import PackageDescription

let agentChecks = ProcessInfo.processInfo.environment["EDIT_AGENT_BUILD"] == "1"
let editorTarget = ProcessInfo.processInfo.environment["EDIT_CORE_MODULE"] ?? (agentChecks ? "EditAgentCore" : "EditCore")
var editorSettings: [SwiftSetting] = agentChecks ? [.define("EDIT_AGENT_CHECKS")] : []
// SwiftPM's native backend supplies per-file outputs for an optimized build.
// Swift Build plans different outputs for Release and must use its own defaults.
if ProcessInfo.processInfo.environment["EDIT_SWIFTPM_BUILD_SYSTEM"] == "native" {
    editorSettings.append(.unsafeFlags([
        "-no-whole-module-optimization", "-incremental", "-enable-batch-mode",
    ], .when(configuration: .release)))
}

let package = Package(
    name: "Edit",
    platforms: [.macOS("27.0")],
    products: [
        .executable(name: "EditLauncher", targets: ["EditLauncher"]),
        .library(name: editorTarget, type: .dynamic, targets: [editorTarget]),
    ],
    dependencies: [.package(path: "Sources/EditHost")],
    targets: [
        .systemLibrary(name: "EditSyntaxABI"),
        .executableTarget(name: "EditLauncher", dependencies: [.product(name: "EditHost", package: "EditHost")]),
        .target(
            name: editorTarget,
            dependencies: ["EditSyntaxABI", .product(name: "EditHost", package: "EditHost")],
            path: "Sources/Edit",
            exclude: agentChecks ? [] : ["Checks"],
            resources: [.copy("Resources/Seti"), .copy("Resources/LanguageServerLogos")],
            swiftSettings: editorSettings
        ),
    ]
)
