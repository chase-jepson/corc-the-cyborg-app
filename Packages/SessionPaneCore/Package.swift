// swift-tools-version: 6.0
import PackageDescription

// SessionPaneCore — WS-B's pure logic: a registry of concurrent live-agent session panes, a
// generalized launcher wrapper (arbitrary CLI + project dir + per-subscription config-home overrides),
// and a bounded scrollback buffer. Depends on TerminalCore (PTYSession/ProcessTreeController/
// ReattachableFrameHost/TerminalFrame — the proven PTY substrate) and CommandOSShell (the seam
// protocols + ProcessLaunchEnvironment). No SwiftTerm — that lives in App/Sources/Sessions (phase 2).
// The only SwiftUI is the layout-only `UI/` views whose fit must be tested (the app has no test
// target). Pure SwiftPM so `swift test` runs it directly, mirroring SessionRotation/SessionAllocation.
//
// Also depends on SessionAllocation (WS-agent-depth v1): `AgentSessionDescriptor` persists a launched
// agent's `Subscription` (provider + workspace) alongside its model/project — no cycle, SessionAllocation
// has zero dependencies of its own.
//
// And on AgentStateCore (core-three I1a): descriptor v5 carries the agent's `AgentID` and `Generation`,
// and Relaunch reads the agent's lineage to tell its active generation from a retired one. No cycle:
// AgentStateCore depends on SessionAllocation only.
let package = Package(
  name: "SessionPaneCore",
  platforms: [.macOS(.v14)],
  products: [
    .library(name: "SessionPaneCore", targets: ["SessionPaneCore"]),
  ],
  dependencies: [
    .package(path: "../TerminalCore"),
    .package(path: "../CommandOSShell"),
    .package(path: "../SessionAllocation"),
    .package(path: "../ThemeCore"),
    .package(path: "../AgentStateCore"),
    // Tests only: a fake Claude over a real PTY drives the injector end to end (core-three I1b).
    .package(path: "../AgentSignalsCore"),
  ],
  targets: [
    .target(
      name: "SessionPaneCore",
      dependencies: [
        "TerminalCore", "CommandOSShell", "SessionAllocation",
        .product(name: "ThemeCoreSwiftUI", package: "ThemeCore"),
        .product(name: "AgentStateCore", package: "AgentStateCore"),
      ]),
    .testTarget(
      name: "SessionPaneCoreTests",
      dependencies: [
        "SessionPaneCore",
        .product(name: "AgentStateCore", package: "AgentStateCore"),
        .product(name: "AgentSignalsCore", package: "AgentSignalsCore"),
        .product(name: "ThemeCore", package: "ThemeCore"),
        .product(name: "ThemeCoreSwiftUI", package: "ThemeCore"),
      ]),
  ]
)
