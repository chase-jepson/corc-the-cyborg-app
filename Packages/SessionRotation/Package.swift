// swift-tools-version: 6.0
import PackageDescription

// SessionRotation v2 — a full agent session hands off to a fresh one (core-three plan §3.8, session
// S3). Identity, the lineage journal and the active-generation CAS come from AgentStateCore. This
// package holds the rotation logic: the trigger policy, the safe point, the handoff request and
// kickoff templates, the Corc-built handoff, the coordinator that drives one rotation through
// live protocols (the App conforms in F3 and I1c), launch recovery, and the one automation arbiter
// per agent (A16) that serializes rotation, failover, limit resume and message delivery.
//
// It reads no signals itself: the App folds hooks, the status line and the transcript (AgentSignalsCore)
// into a `RotationObservation` per call. Pure SwiftPM so `swift test` runs it (gate.sh globs Packages/*/).
//
// AgentSignalsCore for one rule only: the kickoff's handoff goes through its `PromptSanitizer`, the one
// cleaner of every automation text (review-f3 M5).
let package = Package(
  name: "SessionRotation",
  platforms: [.macOS(.v14)],
  products: [
    .library(name: "SessionRotation", targets: ["SessionRotation"]),
  ],
  dependencies: [
    .package(path: "../AgentStateCore"),
    .package(path: "../SessionAllocation"),
    .package(path: "../AgentSignalsCore"),
  ],
  targets: [
    .target(
      name: "SessionRotation",
      dependencies: [
        .product(name: "AgentStateCore", package: "AgentStateCore"),
        .product(name: "SessionAllocation", package: "SessionAllocation"),
        .product(name: "AgentSignalsCore", package: "AgentSignalsCore"),
      ]),
    .testTarget(
      name: "SessionRotationTests",
      dependencies: [
        "SessionRotation",
        .product(name: "AgentStateCore", package: "AgentStateCore"),
        .product(name: "SessionAllocation", package: "SessionAllocation"),
        .product(name: "AgentSignalsCore", package: "AgentSignalsCore"),
      ]),
  ]
)
