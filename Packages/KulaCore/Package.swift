// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "KulaCore",
    defaultLocalization: "zh-Hans",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "Contracts", targets: ["Contracts"]),
        .library(name: "VoiceCaptureShim", targets: ["VoiceCaptureShim"]),
        .library(name: "Theme", targets: ["Theme"]),
        .library(name: "Router", targets: ["Router"]),
        .library(name: "DirectActions", targets: ["DirectActions"]),
        .library(name: "Resources", targets: ["Resources"]),
        .library(name: "LocalStore", targets: ["LocalStore"]),
        .library(name: "CloudSync", targets: ["CloudSync"]),
        .library(name: "ToolService", targets: ["ToolService"]),
        .library(name: "AgentHost", targets: ["AgentHost"]),
        .library(name: "Memory", targets: ["Memory"]),
        .library(name: "Scheduler", targets: ["Scheduler"]),
        .library(name: "Search", targets: ["Search"]),
        .library(name: "Adapters", targets: ["Adapters"]),
        .library(name: "MCPLink", targets: ["MCPLink"]),
        .library(name: "MCPGateway", targets: ["MCPGateway"]),
        .library(name: "TextRecognition", targets: ["TextRecognition"]),
        .library(name: "ScreenshotCore", targets: ["ScreenshotCore"]),
        .executable(name: "asky-ocr", targets: ["asky-ocr"]),
    ],
    targets: [
        .target(name: "Contracts", resources: [.process("Resources")]),
        .target(name: "Theme"),
        .target(name: "VoiceCaptureShim"),
        .target(name: "Router", dependencies: ["Contracts", "DirectActions"]),
        .target(name: "DirectActions", dependencies: ["Contracts"]),
        .target(name: "Resources"),
        .target(name: "LocalStore", dependencies: ["Contracts"], linkerSettings: [.linkedLibrary("sqlite3")]),
        .target(name: "TextRecognition"),
        .target(name: "ScreenshotCore", dependencies: ["Contracts"]),
        .target(name: "CurlShim", linkerSettings: [.linkedLibrary("curl")]),
        .executableTarget(name: "asky-ocr", dependencies: ["TextRecognition"]),
        .target(name: "ToolService", dependencies: ["Contracts", "LocalStore", "DirectActions", "Resources", "TextRecognition", "CurlShim"], linkerSettings: [.linkedLibrary("xml2")]),
        .target(name: "AgentHost", dependencies: ["Contracts", "ToolService", "Resources"]),
        .target(name: "Memory", dependencies: ["Contracts", "LocalStore", "ToolService"]),
        .target(name: "Scheduler", dependencies: ["Contracts", "LocalStore", "ToolService"]),
        .target(name: "Search", dependencies: ["Contracts", "LocalStore", "ToolService"]),
        .target(name: "Adapters", dependencies: ["Contracts", "LocalStore", "ToolService", "Search", "DirectActions", "Memory", "Router"]),
        .target(name: "MCPLink", dependencies: ["Contracts"]),
        .target(name: "MCPGateway", dependencies: ["Contracts", "LocalStore", "ToolService", "MCPLink"]),
        .target(name: "CloudSync", dependencies: ["Contracts", "LocalStore", "ToolService"]),

        .testTarget(name: "ContractsTests", dependencies: ["Contracts"]),
        .testTarget(name: "ThemeTests", dependencies: ["Theme"]),
        .testTarget(name: "RouterTests", dependencies: ["Router", "DirectActions"]),
        .testTarget(name: "DirectActionsTests", dependencies: ["DirectActions"]),
        .testTarget(name: "ResourcesTests", dependencies: ["Resources"]),
        .testTarget(name: "LocalStoreTests", dependencies: ["LocalStore"]),
        .testTarget(name: "ToolServiceTests", dependencies: ["ToolService", "LocalStore", "TextRecognition", "asky-ocr"]),
        .testTarget(name: "AgentHostTests", dependencies: ["AgentHost", "Adapters", "LocalStore", "Resources", "MCPGateway"]),
        .testTarget(name: "MemoryTests", dependencies: ["Memory", "LocalStore"]),
        .testTarget(name: "SchedulerTests", dependencies: ["Scheduler", "LocalStore"]),
        .testTarget(name: "SearchTests", dependencies: ["Search", "LocalStore"]),
        .testTarget(name: "AdaptersTests", dependencies: ["Adapters", "ToolService", "LocalStore"]),
        .testTarget(name: "MCPGatewayTests", dependencies: ["MCPGateway", "MCPLink", "ToolService", "LocalStore"]),
        .testTarget(name: "ScreenshotCoreTests", dependencies: ["ScreenshotCore"]),
        .testTarget(name: "CloudSyncTests", dependencies: ["CloudSync", "LocalStore", "ToolService", "Contracts"]),
    ],
    swiftLanguageModes: [.v6]
)

// SwiftPM builds unrelated executables during swift test. Keep the default gate lean.
if Context.environment["ASKY_SKIP_STRESS_BUILD"] != "1" {
    package.products.append(.executable(name: "asky-stress", targets: ["asky-stress"]))
    package.targets.append(.executableTarget(
        name: "asky-stress", dependencies: ["Contracts", "LocalStore", "ToolService", "AgentHost", "Search",
                                           "ScreenshotCore", "MCPGateway", "DirectActions", "TextRecognition",
                                           "CloudSync", "Resources"]
    ))
}
