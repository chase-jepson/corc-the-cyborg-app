// swift-tools-version: 6.0
import PackageDescription

// UsageCore — the tested offline core of the live usage view and routing advice
// (unpublished plan "usage-routing", lane S1). It parses what each provider's own CLI reports
// (Claude `get_usage`, Codex `account/rateLimits/read` + rollout `token_count`), classifies how
// honest a reading still is, schedules polls, tracks alert thresholds, maps readings into
// SessionAllocation's `QuotaFacts`, builds the probe command lines, and runs one bounded probe.
//
// It reads no credentials and never calls a provider endpoint itself — the CLIs do that. Only
// `ProcessProbeRunner` starts a process, through CommandOSShell's `BoundedProcess` spawn core. Its one
// network request is the Codex update check's (`CodexUpdate/`): a public package index, at most once a day.
// OrchestrationCore supplies `BillingEnvironment`, the API-key names every probe drops (PP2a). Pure
// SwiftPM so `swift test` runs it (gate.sh globs Packages/*/).
let package = Package(
  name: "UsageCore",
  platforms: [.macOS(.v14)],
  products: [
    .library(name: "UsageCore", targets: ["UsageCore"]),
  ],
  dependencies: [
    .package(path: "../SessionAllocation"),
    .package(path: "../CommandOSShell"),
    .package(path: "../OrchestrationCore"),
  ],
  targets: [
    .target(name: "UsageCore", dependencies: ["SessionAllocation", "CommandOSShell", "OrchestrationCore"]),
    .testTarget(
      name: "UsageCoreTests",
      dependencies: ["UsageCore", "SessionAllocation"],
      resources: [.copy("Fixtures")]),
  ]
)
