// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CodexProtocol",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "CodexProtocol", targets: ["CodexProtocol"])],
    targets: [
        .target(name: "CodexProtocol", path: "Protocol"),
        .testTarget(name: "CodexProtocolTests", dependencies: ["CodexProtocol"], path: "Tests")
    ],
    swiftLanguageModes: [.v6]
)
