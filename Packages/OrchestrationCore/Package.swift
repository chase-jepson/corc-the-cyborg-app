// swift-tools-version: 6.0
import PackageDescription

// OrchestrationCore — WS-E's pure logic for LIVE agent launches: given a subscription (provider +
// workspace) and a model, resolve the SessionLaunchRequest that fires the REAL claude/codex CLI through
// SessionPaneCore's proven launcher/registry (WS-B), never a shell. Depends on SessionPaneCore (the
// launch request shape + registry it reuses), SessionAllocation (Provider/Workspace/Subscription — the
// existing identity types, not reinvented here), and CommandOSShell (seam protocols). No SwiftUI, no
// I/O, no process spawning — that lives in App/Sources/Orchestration. Pure SwiftPM so `swift test` runs
// it directly, mirroring SessionPaneCore/SessionAllocation.
//
// Core-three (I1a): AgentStateCore for agent identity and the launch record, the AgentBridgeCore
// LIBRARY for `HelperInvocation` — the one builder of every `commandos-agent` command line (corc3's
// ruling), never the executable — and AgentSignalsCore for the rules a launch follows that it owns: the
// CLI write gate (A17) and the initial-prompt rule (`PromptLine`, review-i1a LOW-7).
//
// Core-three F2: SessionMessaging (the message ledger) and SessionRotation (each agent's arbiter) for
// the messaging glue the App's service runs — the bridge's five tools, the delivery loop, the restart
// search — so it is tested here, over a fake CLI on a real PTY.
//
// Core-three F3: SessionRotation for the live side of a rotation — the pane control, the turn-end
// watch, the observation, the banners and the protected operations — tested here over real PTYs.
let package = Package(
  name: "OrchestrationCore",
  platforms: [.macOS(.v14)],
  products: [
    .library(name: "OrchestrationCore", targets: ["OrchestrationCore"]),
  ],
  dependencies: [
    .package(path: "../SessionPaneCore"),
    .package(path: "../SessionAllocation"),
    .package(path: "../CommandOSShell"),
    .package(path: "../TerminalCore"),
    .package(path: "../AgentStateCore"),
    .package(path: "../AgentBridgeCore"),
    .package(path: "../AgentSignalsCore"),
    .package(path: "../SessionMessaging"),
    .package(path: "../SessionRotation"),
  ],
  targets: [
    .target(
      name: "OrchestrationCore",
      dependencies: [
        "SessionPaneCore", "SessionAllocation", "CommandOSShell", "TerminalCore",
        .product(name: "AgentStateCore", package: "AgentStateCore"),
        .product(name: "AgentBridgeCore", package: "AgentBridgeCore"),
        .product(name: "AgentSignalsCore", package: "AgentSignalsCore"),
        .product(name: "SessionMessaging", package: "SessionMessaging"),
        .product(name: "SessionRotation", package: "SessionRotation"),
      ]),
    .testTarget(
      name: "OrchestrationCoreTests",
      dependencies: [
        "OrchestrationCore",
        .product(name: "AgentStateCore", package: "AgentStateCore"),
        .product(name: "AgentBridgeCore", package: "AgentBridgeCore"),
        .product(name: "AgentSignalsCore", package: "AgentSignalsCore"),
        .product(name: "SessionMessaging", package: "SessionMessaging"),
        .product(name: "SessionRotation", package: "SessionRotation"),
      ]),
  ]
)
