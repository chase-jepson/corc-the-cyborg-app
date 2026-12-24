// swift-tools-version: 6.0
import PackageDescription

// DocumentCore — the dependency-light, byte-lossless file-model core for the editor (WS-C), extracted
// from the Task 7 rendered-Markdown proof. TextKitOffsetBridge remains byte-identical to the proof.
// DocumentReconciler handles production file reconciliation. DocumentSnapshot omits the proof-only
// swift-markdown scaffolding (see its header note). Foundation + CryptoKit only —
// no external packages, and notably NOT MarkdownEngine. The rendered-markdown view (which needs
// MarkdownEngine) is a deferred fast-follow; the MVP treats .md as plain text.
let package = Package(
  name: "DocumentCore",
  platforms: [.macOS(.v14)],
  products: [
    .library(name: "DocumentCore", targets: ["DocumentCore"]),
  ],
  targets: [
    .target(name: "DocumentCore"),
    .testTarget(
      name: "DocumentCoreTests",
      dependencies: ["DocumentCore"]),
  ]
)
