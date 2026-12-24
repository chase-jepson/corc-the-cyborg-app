// swift-tools-version: 6.0
import PackageDescription

// WorktreeCore — the testable core of "agent per worktree" (Phase 3, S1a):
// real-path identity, branch/folder naming, the sibling `<repo>.worktrees/` location, and the
// preflight → `worktree add` → rollback creator. Every git argument array still comes from
// GitPanelCore's `GitCommand`, and every git call goes through its `GitCommandRunning` (whose real
// runner strips ambient GIT_* env). App/Sources/Worktrees (S1b) stays UI-only and imports this.
//
// Pure SwiftPM so `swift test` runs it with no xcodegen/xcodeproj — gate.sh globs Packages/*/.
// CommandOSShell supplies `ProcessLaunchEnvironment` for the production initializer, which builds
// the real git runner in the C locale.
let package = Package(
  name: "WorktreeCore",
  platforms: [.macOS(.v14)],
  products: [
    .library(name: "WorktreeCore", targets: ["WorktreeCore"]),
  ],
  dependencies: [
    .package(path: "../GitPanelCore"),
    .package(path: "../CommandOSShell"),
  ],
  targets: [
    .target(name: "WorktreeCore", dependencies: ["GitPanelCore", "CommandOSShell"]),
    .testTarget(
      name: "WorktreeCoreTests",
      dependencies: ["WorktreeCore", "GitPanelCore", "CommandOSShell"]),
  ]
)
