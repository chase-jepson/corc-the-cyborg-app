// swift-tools-version: 6.0
import PackageDescription

// CommandOSShell — the integration CONTRACT the dev-cockpit app shell (WS-A) and the feature lanes
// (WS-B session panes, WS-C file workspace, WS-D git panel, WS-E orchestration) share. It holds the
// seam protocols and the shared values — no app internals, no lane internals — so each lane
// implements its conformer against a stable module boundary. It also holds `BoundedProcess`, the one
// bounded spawn core that the usage probes and the Playbooks runner share (Playbooks plan A6). Pure
// SwiftPM, no local dependencies.
let package = Package(
  name: "CommandOSShell",
  platforms: [.macOS(.v14)],
  products: [
    .library(name: "CommandOSShell", targets: ["CommandOSShell"]),
  ],
  targets: [
    .target(name: "CommandOSShell"),
    .testTarget(
      name: "CommandOSShellTests",
      dependencies: ["CommandOSShell"]),
  ]
)
