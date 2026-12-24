// swift-tools-version: 6.0
import PackageDescription

// CorcAsksCore — the asks feed of Corc's bubble (step 6 A1, unpublished plan "step6-corc" §4.4, T6).
// One pure model: a snapshot of the app's existing state (`AskSources`) goes in, the asks Chase must answer come out
// (`CorcAskFeed.asks(from:)`), each with Corc's words, buttons, the route of every button, a size and its cues. The
// Later/Dismiss and answered state (`CorcAskBook`), the one way to answer (`AskAnswer.perform`) and the map of the
// notifications each ask posted (`CorcNoticeMap`) are plain values with explicit update functions: no actors, no
// timers, no clock (the snapshot carries its time). No SwiftUI, no I/O.
//
// Its one subsystem is OrchestrationCore: the banner board's entries with their detail and occurrence (step 6 A0),
// `AutomationBannerAction` and `PaneBannerClick`. The other three packages are only the ones that define the
// detail's own member types (`RotationReason`, `WritePause`, `SessionDependents`, `UsageLimitWindow`, …); all three
// are OrchestrationCore's own dependencies. The other sources (waiting panes, failed messages, playbooks, the
// notification permission, file conflicts) come in as small value types defined here, which the App fills. Pure
// SwiftPM so `swift test` runs it (gate.sh globs Packages/*/).
let package = Package(
  name: "CorcAsksCore",
  platforms: [.macOS(.v14)],
  products: [
    .library(name: "CorcAsksCore", targets: ["CorcAsksCore"]),
  ],
  dependencies: [
    .package(path: "../OrchestrationCore"),
    .package(path: "../SessionRotation"),
    .package(path: "../AgentSignalsCore"),
    .package(path: "../SessionAllocation"),
    .package(path: "../FileWorkspaceCore"),
  ],
  targets: [
    .target(
      name: "CorcAsksCore",
      dependencies: [
        .product(name: "OrchestrationCore", package: "OrchestrationCore"),
        .product(name: "SessionRotation", package: "SessionRotation"),
        .product(name: "AgentSignalsCore", package: "AgentSignalsCore"),
        .product(name: "SessionAllocation", package: "SessionAllocation"),
      ]),
    .testTarget(
      name: "CorcAsksCoreTests",
      dependencies: [
        "CorcAsksCore",
        .product(name: "OrchestrationCore", package: "OrchestrationCore"),
        .product(name: "SessionRotation", package: "SessionRotation"),
        .product(name: "AgentSignalsCore", package: "AgentSignalsCore"),
        .product(name: "SessionAllocation", package: "SessionAllocation"),
        .product(name: "FileWorkspaceCore", package: "FileWorkspaceCore"),
      ]),
  ]
)
