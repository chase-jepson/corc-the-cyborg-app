// swift-tools-version: 6.0
import PackageDescription

// SessionMessaging v1 — durable messages between the agents of one project (core-three plan §3.9, §5,
// session S2): the message ledger on AgentStateCore's journal, the address book, the delivery planner,
// the wire text and the loop guard. Pure logic plus the ledger file: no AppKit, no PTY, no sockets.
// The App's messaging service (F2) types each delivery through its one injector and feeds back what the
// recipient recorded.
//
// Pure SwiftPM so `swift test` runs it (gate.sh globs Packages/*/).
let package = Package(
  name: "SessionMessaging",
  platforms: [.macOS(.v14)],
  products: [
    .library(name: "SessionMessaging", targets: ["SessionMessaging"]),
  ],
  dependencies: [
    .package(path: "../AgentStateCore"),
  ],
  targets: [
    .target(name: "SessionMessaging", dependencies: ["AgentStateCore"]),
    .testTarget(
      name: "SessionMessagingTests",
      dependencies: ["SessionMessaging", "AgentStateCore"]),
  ]
)
