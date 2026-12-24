// swift-tools-version: 6.0
import PackageDescription

// Session Allocation v0 — configurable smart allocation of work across subscriptions so a plan does
// not halt on one account's limit while others sit idle (real product code; requirements AP-4 smart
// allocation + AP-8 cross-provider execution/failover).
//
// This package builds the OFFLINE core: a per-account quota model with an honest freshness stamp, and
// a pure allocation decision `allocate(task, facts) -> outcome`. Live usage polling
// (account/rateLimits/read), UI, and session launching are LATER increments (they spend / need a
// Chase decision). Pure SwiftPM so `swift test` runs it directly, mirroring SessionRotation.
let package = Package(
  name: "SessionAllocation",
  platforms: [.macOS(.v14)],
  products: [
    .library(name: "SessionAllocation", targets: ["SessionAllocation"]),
  ],
  targets: [
    .target(name: "SessionAllocation"),
    .testTarget(
      name: "SessionAllocationTests",
      dependencies: ["SessionAllocation"]),
  ]
)
