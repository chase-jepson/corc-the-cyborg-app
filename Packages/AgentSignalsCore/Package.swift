// swift-tools-version: 6.0
import PackageDescription

// AgentSignalsCore — the tested offline core of how Corc reads a live agent pane
// (unpublished plan "core-three" §3.3–§3.5, §3.11; session S1). It tails the CLI's own files
// (Claude transcript, Codex rollout) and the per-agent `signals.jsonl` spool (hook and status-line
// projections), turns them into provider-neutral signals, folds them into a context reading and a
// positive at-prompt input state, and plans every automation write as a sanitized paste plus a
// guarded Enter. Every verdict carries a plain reason; anything unknown fails closed.
//
// Pure SwiftPM: no AppKit, no process spawning, no network. It reads files only (the tailer). It
// does not import UsageCore: the few Codex rollout shapes it needs are decoded here. The C0b live probe
// proved the Codex turn records; Codex writes stay behind their own gate (A20). Contract evidence: C0
// and C0b (docs/evidence/core3-contract-probe-2026-10-07.md); test fixtures are their redacted copies.
let package = Package(
  name: "AgentSignalsCore",
  platforms: [.macOS(.v14)],
  products: [
    .library(name: "AgentSignalsCore", targets: ["AgentSignalsCore"]),
  ],
  dependencies: [
    .package(path: "../SessionAllocation"),
  ],
  targets: [
    .target(name: "AgentSignalsCore", dependencies: ["SessionAllocation"]),
    .testTarget(
      name: "AgentSignalsCoreTests",
      dependencies: ["AgentSignalsCore", "SessionAllocation"],
      resources: [.copy("Fixtures")]),
  ]
)
