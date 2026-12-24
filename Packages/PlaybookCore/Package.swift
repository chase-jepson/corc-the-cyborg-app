// swift-tools-version: 6.0
import PackageDescription

// PlaybookCore — Playbooks, saved and scheduled audits (unpublished plan "playbooks" §3.12).
//
// `PlaybookCore` is pure: no process, no git. It owns the playbook definition and its strict parser,
// schedule and watermark math, the findings parser, diff and ledger, the spend guard, the account
// chooser, the state model, the audit prompt and the starter templates.
//
// `PlaybookRunner` holds the adapters, tested with temp git repos and fake agents: the pinned audit
// command, the init attestation and event watch, the run pipeline, the own-copy adapter, the fence
// and memory checks, the run and state stores, the scheduler lock, the launch sweep and the library
// scan. Its resources are Codex's locked tool lists (R29): one model catalog per exact Codex version.
//
// Pure SwiftPM so `swift test` runs it (gate.sh globs Packages/*/). App/Sources/Playbooks stays thin
// glue and UI over these two libraries.
let package = Package(
  name: "PlaybookCore",
  platforms: [.macOS(.v14)],
  products: [
    .library(name: "PlaybookCore", targets: ["PlaybookCore"]),
    .library(name: "PlaybookRunner", targets: ["PlaybookRunner"]),
  ],
  dependencies: [
    .package(path: "../SessionAllocation"),
    .package(path: "../OrchestrationCore"),
    .package(path: "../WorktreeCore"),
    .package(path: "../GitPanelCore"),
    .package(path: "../CommandOSShell"),
  ],
  targets: [
    .target(name: "PlaybookCore", dependencies: ["SessionAllocation"], resources: [.copy("Starters")]),
    .target(
      name: "PlaybookRunner",
      dependencies: [
        "PlaybookCore", "OrchestrationCore", "WorktreeCore", "GitPanelCore", "CommandOSShell", "SessionAllocation",
      ],
      resources: [.copy("CodexToolLists")]),
    .testTarget(name: "PlaybookCoreTests", dependencies: ["PlaybookCore"]),
    .testTarget(
      name: "PlaybookRunnerTests",
      dependencies: [
        "PlaybookRunner", "PlaybookCore", "WorktreeCore", "GitPanelCore", "CommandOSShell", "OrchestrationCore",
        "SessionAllocation",
      ]),
  ]
)
