// swift-tools-version: 6.0
import PackageDescription

// ProjectMoveCore — the re-key of path-keyed state when the code folder moves (step 6 plan §4.12, MV1):
// the plan, computed from what is STORED before anything moves and saved with its SHA-256; the run, which
// recomputes the plan, refuses on a different hash, backs up and rewrites each file atomically and records
// every step; and the residue scan. The App's headless mode (MV2) runs it; Chase's script (RN3) runs that.
//
// It depends on the packages that OWN the keys and calls them, never a hand copy: `ProjectKey` and the
// data layout's locks (AgentStateCore), `PlaybookDataFolder.projectKey(for:)`, the playbook record types and
// stores (PlaybookCore), and the saved-sessions schema owner `AgentSessionDescriptorStore` (SessionPaneCore).
// CommandOSShell (`ProjectContext`, `BoundedProcess`, the data folder's names) and WorktreeCore (`WorktreeLocation`)
// are already in their graphs. FileWorkspaceCore owns the remembered tabs' stored form (`RememberedTabs`), which
// MV2's headless mode re-keys in the App's defaults. SessionAllocation is for the tests' fixtures only.
//
// Pure SwiftPM so `swift test` runs it (gate.sh globs Packages/*/).
let package = Package(
  name: "ProjectMoveCore",
  platforms: [.macOS(.v14)],
  products: [
    .library(name: "ProjectMoveCore", targets: ["ProjectMoveCore"]),
  ],
  dependencies: [
    .package(path: "../AgentStateCore"),
    .package(path: "../PlaybookCore"),
    .package(path: "../SessionPaneCore"),
    .package(path: "../CommandOSShell"),
    .package(path: "../WorktreeCore"),
    .package(path: "../FileWorkspaceCore"),
    .package(path: "../SessionAllocation"),
  ],
  targets: [
    .target(
      name: "ProjectMoveCore",
      dependencies: [
        .product(name: "AgentStateCore", package: "AgentStateCore"),
        .product(name: "PlaybookCore", package: "PlaybookCore"),
        .product(name: "PlaybookRunner", package: "PlaybookCore"),
        .product(name: "SessionPaneCore", package: "SessionPaneCore"),
        .product(name: "CommandOSShell", package: "CommandOSShell"),
        .product(name: "WorktreeCore", package: "WorktreeCore"),
        .product(name: "FileWorkspaceCore", package: "FileWorkspaceCore"),
      ]),
    .testTarget(
      name: "ProjectMoveCoreTests",
      dependencies: [
        "ProjectMoveCore",
        .product(name: "AgentStateCore", package: "AgentStateCore"),
        .product(name: "PlaybookCore", package: "PlaybookCore"),
        .product(name: "PlaybookRunner", package: "PlaybookCore"),
        .product(name: "SessionPaneCore", package: "SessionPaneCore"),
        .product(name: "CommandOSShell", package: "CommandOSShell"),
        .product(name: "WorktreeCore", package: "WorktreeCore"),
        .product(name: "FileWorkspaceCore", package: "FileWorkspaceCore"),
        .product(name: "SessionAllocation", package: "SessionAllocation"),
      ]),
  ]
)
