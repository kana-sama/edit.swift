// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "EditHost",
    platforms: [.macOS("27.0")],
    products: [.library(name: "EditHost", type: .dynamic, targets: ["EditHost"])],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.99.3", traits: []),
    ],
    targets: [
        .target(name: "EditHost", dependencies: [.product(name: "SwiftTerm", package: "SwiftTerm")], path: "Runtime"),
    ]
)
