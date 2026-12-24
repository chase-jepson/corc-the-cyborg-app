// swift-tools-version: 6.0
import PackageDescription

// SnapshotCore — the headless snapshot harness (docs/qa/snapshot-harness.md): the run spec and its
// strict JSON, the shot plan, the launch-argument contract, the isolation guard that refuses to run
// against the real app's state, the fixture project, and the off-screen window + capture that turn
// real Corc views into PNGs without anything appearing on screen. AppKit/SwiftUI only, no app
// internals. Pure SwiftPM so `swift test` runs it (gate.sh globs Packages/*/).
let package = Package(
  name: "SnapshotCore",
  platforms: [.macOS(.v14)],
  products: [
    .library(name: "SnapshotCore", targets: ["SnapshotCore"]),
  ],
  targets: [
    .target(name: "SnapshotCore"),
    .testTarget(
      name: "SnapshotCoreTests",
      dependencies: ["SnapshotCore"]),
  ]
)
