// swift-tools-version: 6.0
import PackageDescription

// AgentStateCore — agent identity, the durable per-agent journal and the data-folder layout (core-three
// plan §3.2, §3.7, §3.12, session S0). The automation packages build on it: SessionRotation (the
// active-generation CAS), SessionMessaging (the message ledger), AgentBridgeCore (the socket and spool
// paths) and AgentSignalsCore. Pure logic plus file I/O: no AppKit, no process launching.
//
// `journal-probe` is a test helper, not a product: the single-writer tests run it as a second
// Corc that shares the data folder (Review Focus 5).
//
// Pure SwiftPM so `swift test` runs it (gate.sh globs Packages/*/).
let package = Package(
  name: "AgentStateCore",
  platforms: [.macOS(.v14)],
  products: [
    .library(name: "AgentStateCore", targets: ["AgentStateCore"]),
  ],
  dependencies: [
    .package(path: "../SessionAllocation"),
  ],
  targets: [
    .target(name: "AgentStateCore", dependencies: ["SessionAllocation"]),
    .executableTarget(name: "journal-probe", dependencies: ["AgentStateCore"]),
    .testTarget(
      name: "AgentStateCoreTests",
      dependencies: ["AgentStateCore", "SessionAllocation", "journal-probe"]),
  ]
)
