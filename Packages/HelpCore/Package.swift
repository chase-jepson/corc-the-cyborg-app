// swift-tools-version: 6.0
import PackageDescription

// HelpCore — the in-app Help content (unpublished plan "settings-and-help" §3/§5, amendments
// A14/A15). Topics are Markdown files copied into the package's resource bundle under `Topics/`. SH0
// ships one placeholder topic and a title reader; SH4 adds the parser, search, `ShortcutCatalog` and
// every topic. Pure SwiftPM so `swift test` runs it (gate.sh globs Packages/*/).
let package = Package(
  name: "HelpCore",
  platforms: [.macOS(.v14)],
  products: [
    .library(name: "HelpCore", targets: ["HelpCore"]),
  ],
  targets: [
    .target(
      name: "HelpCore",
      resources: [.copy("Topics")]),
    .testTarget(
      name: "HelpCoreTests",
      dependencies: ["HelpCore"]),
  ]
)
