// swift-tools-version: 6.0
import PackageDescription

// CorcAnswerCore — Corc's answers to typed questions (step 6 K1, unpublished plan "step6-corc" §4.5,
// §4.5b, T7). One question at a time: pick an account (a ready Claude account first, then Codex), ground the
// question on the Help (a term-overlap ranking over HelpCore's sections) and a counts-only state summary, run ONE
// headless call in a `BoundedProcess` from an empty work folder, and read the reply as untrusted text. With no
// model, a Codex version with no checked list, or a failed call, it answers from the local Help lookup.
//
// The Claude leg is the zero-tool form P0 proved, checked by PlaybookRunner's `ClaudeInitAttestation` before any
// reply line is read. The Codex leg is the audit's full fence through PlaybookRunner's one public seam
// (`CorcCodexFence`), behind the audit's own gate, with Corc's own version-pinned tool lists (`CorcCodexToolLists/`,
// never the audit's). Live state comes in as small value types defined here, which the App fills (README). No App,
// SwiftUI or AppKit. Pure SwiftPM so `swift test` runs it (gate.sh globs Packages/*/).
let package = Package(
  name: "CorcAnswerCore",
  platforms: [.macOS(.v14)],
  products: [
    .library(name: "CorcAnswerCore", targets: ["CorcAnswerCore"]),
  ],
  dependencies: [
    .package(path: "../PlaybookCore"),
    .package(path: "../CommandOSShell"),
    .package(path: "../HelpCore"),
    .package(path: "../SessionAllocation"),
  ],
  targets: [
    .target(
      name: "CorcAnswerCore",
      dependencies: [
        .product(name: "PlaybookRunner", package: "PlaybookCore"),
        .product(name: "CommandOSShell", package: "CommandOSShell"),
        .product(name: "HelpCore", package: "HelpCore"),
        .product(name: "SessionAllocation", package: "SessionAllocation"),
      ],
      resources: [.copy("CorcCodexToolLists")]),
    .testTarget(
      name: "CorcAnswerCoreTests",
      dependencies: [
        "CorcAnswerCore",
        .product(name: "PlaybookRunner", package: "PlaybookCore"),
        .product(name: "PlaybookCore", package: "PlaybookCore"),
        .product(name: "CommandOSShell", package: "CommandOSShell"),
        .product(name: "HelpCore", package: "HelpCore"),
        .product(name: "SessionAllocation", package: "SessionAllocation"),
      ]),
  ]
)
