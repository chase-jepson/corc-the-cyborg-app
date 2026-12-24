// swift-tools-version: 6.0
import PackageDescription

// TerminalCore — the PTY session + owned-process-tree teardown core, extracted BYTE-IDENTICAL from the
// Task 4 terminal proof (Prototypes/FoundationProofs/Terminal/PTYPrototype) so the app and WS-B can
// import it as a real module. Dependency-light: Foundation + Darwin only (no external packages).
let package = Package(
  name: "TerminalCore",
  platforms: [.macOS(.v14)],
  products: [
    .library(name: "TerminalCore", targets: ["TerminalCore"]),
  ],
  targets: [
    .target(name: "TerminalCore"),
    .testTarget(
      name: "TerminalCoreTests",
      dependencies: ["TerminalCore"]),
  ]
)
