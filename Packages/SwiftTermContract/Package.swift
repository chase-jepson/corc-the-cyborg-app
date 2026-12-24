// swift-tools-version: 6.0
import PackageDescription

// SwiftTermContract — tests only. Pins what Corc assumes about the SwiftTerm the app ships
// (the vendored copy, Vendor/SwiftTerm, as App/project.yml) against a real SwiftTerm `TerminalView`, and runs
// SessionPaneCore's terminal key mapping through one. Codex's own output replays through it for the
// Codex screen check (AgentSignalsCore's `CodexScreenReader`, CT-122).
let package = Package(
  name: "SwiftTermContract",
  platforms: [.macOS(.v14)],
  dependencies: [
    .package(path: "../AgentSignalsCore"),
    .package(path: "../SessionAllocation"),
    .package(path: "../TerminalCore"),
    .package(path: "../SessionPaneCore"),
    .package(path: "../TerminalTheming"),
    .package(path: "../ThemeCore"),
    .package(path: "../SettingsCore"),
    .package(path: "../../Vendor/SwiftTerm"),
  ],
  targets: [
    .testTarget(
      name: "SwiftTermContractTests",
      dependencies: [
        .product(name: "AgentSignalsCore", package: "AgentSignalsCore"),
        .product(name: "SessionAllocation", package: "SessionAllocation"),
        .product(name: "TerminalCore", package: "TerminalCore"),
        .product(name: "SessionPaneCore", package: "SessionPaneCore"),
        .product(name: "TerminalTheming", package: "TerminalTheming"),
        .product(name: "ThemeCore", package: "ThemeCore"),
        .product(name: "SettingsCore", package: "SettingsCore"),
        .product(name: "SwiftTerm", package: "SwiftTerm"),
      ],
      resources: [.copy("Fixtures")]),
  ]
)
