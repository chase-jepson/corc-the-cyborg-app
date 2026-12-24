// swift-tools-version: 6.0
import PackageDescription

// GitPanelCore — WS-D's testable core: porcelain-v2 status parsing, unified-diff hunk parsing,
// git argument-array construction, status-to-sections grouping, and the `git` execution runner
// (Process, shelled through the shared ProcessLaunchEnvironment). App/Sources/Git (phase 2) stays
// SwiftUI-only — the GitPanelProviding conformer and views — and imports this for everything else,
// except the layout-only `UI/` header views, which live here so their fit in the rail is tested.
//
// Pure SwiftPM so `swift test` runs it with no xcodegen/xcodeproj, mirroring SessionRotation/
// SessionMessaging/SessionAllocation — gate.sh globs Packages/*/ and runs it automatically. Depends
// on CommandOSShell for `ProcessLaunchEnvironment` (the shared real-login-environment contract) —
// a read-only dependency on the seam package, not a lane-owned file.
let package = Package(
  name: "GitPanelCore",
  platforms: [.macOS(.v14)],
  products: [
    .library(name: "GitPanelCore", targets: ["GitPanelCore"]),
  ],
  dependencies: [
    .package(path: "../CommandOSShell"),
  ],
  targets: [
    .target(name: "GitPanelCore", dependencies: ["CommandOSShell"]),
    .testTarget(
      name: "GitPanelCoreTests",
      dependencies: ["GitPanelCore"]),
  ]
)
