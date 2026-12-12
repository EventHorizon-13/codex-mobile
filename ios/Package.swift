// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CodexProtocol",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "CodexProtocol", targets: ["CodexProtocol"])],
    targets: [
        .target(name: "CodexProtocol", path: "Protocol"),
        .systemLibrary(name: "CSQLite", path: "CSQLite", pkgConfig: "sqlite3", providers: [.apt(["libsqlite3-dev"])]),
        .target(name: "WorkspaceStorage", dependencies: ["CodexProtocol", .target(name: "CSQLite", condition: .when(platforms: [.linux]))],
                path: "App", exclude: ["AttachmentPicker.swift", "AppServerConnection.swift", "BridgeSettingsView.swift", "ChatDictation.swift", "ChatStyle.swift", "CodexMobileApp.swift",
                    "ConversationView.swift", "ManagementViews.swift", "MessageRow.swift", "ServerProfiles.swift",
                    "WebGatewayConnection.swift", "WebLaunchView.swift", "WorkspaceModel.swift", "WorkspaceToolsView.swift", "WorkspaceView.swift"],
                sources: ["LocalWorkspaceStore.swift"]),
        .testTarget(name: "WorkspaceStorageTests", dependencies: ["WorkspaceStorage"], path: "StorageTests"),
        .testTarget(name: "CodexProtocolTests", dependencies: ["CodexProtocol"], path: "Tests")
    ],
    swiftLanguageModes: [.v6]
)
