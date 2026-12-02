// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "ChatBench",
    platforms: [.macOS(.v13)],
    dependencies: [.package(path: "../../ios")],
    targets: [.executableTarget(name: "ChatBench", dependencies: [.product(name: "AtumChat", package: "ios")])]
)
