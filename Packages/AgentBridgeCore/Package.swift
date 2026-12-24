// swift-tools-version: 6.0
import PackageDescription

// AgentBridgeCore — the `commandos-agent` helper and the app's bridge socket (core-three plan §3.1,
// §3.3, §3.9, §3.12, session S5). One helper binary, embedded in the app at
// Contents/Helpers/commandos-agent (I1a), with three subcommands:
//
//   hook        Claude's hook command: one projected line appended to the agent's signals.jsonl;
//               empty stdout and exit 0 on every path, a 200 ms deadline, no lock (I24).
//   statusline  Claude's status line: spool a projection, then execve the user's own status-line
//               command with the same stdin (A5, PF5).
//   mcp         the `commandos` stdio MCP server; tool calls go over the bridge socket, where the app
//               proves the caller from the socket peer's process tree (A12).
//
// The library holds all of it (tested here). The executable only passes in AgentSignalsCore's spool
// line builders: AgentSignalsCore owns the line format on both sides (writer and reader).
// `bridge-probe` is a test helper, not a product: a second Corc, a stand-in helper, a stand-in
// pane root.
//
// Pure SwiftPM so `swift test` runs it (gate.sh globs Packages/*/).
let package = Package(
  name: "AgentBridgeCore",
  platforms: [.macOS(.v14)],
  products: [
    .library(name: "AgentBridgeCore", targets: ["AgentBridgeCore"]),
    .executable(name: "commandos-agent", targets: ["commandos-agent"]),
  ],
  dependencies: [
    .package(path: "../AgentStateCore"),
    .package(path: "../AgentSignalsCore"),
    .package(path: "../SessionAllocation"),
  ],
  targets: [
    .target(name: "AgentBridgeCore", dependencies: ["AgentStateCore"]),
    .executableTarget(name: "commandos-agent", dependencies: ["AgentBridgeCore", "AgentSignalsCore"]),
    .executableTarget(name: "bridge-probe", dependencies: ["AgentBridgeCore", "AgentStateCore"]),
    .testTarget(
      name: "AgentBridgeCoreTests",
      dependencies: [
        "AgentBridgeCore", "AgentStateCore", "AgentSignalsCore", "SessionAllocation", "bridge-probe", "commandos-agent",
      ],
      resources: [.copy("Fixtures")]),
  ]
)
