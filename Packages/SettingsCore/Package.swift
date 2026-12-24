// swift-tools-version: 6.0
import PackageDescription

// SettingsCore — the typed model behind the Settings window (unpublished plan "settings-and-help"
// §3, amendments A2/A4/A5): every v1 `commandos.settings.*` key, its default, clamp or validation, the
// reset list, and the one observable store the app reads and writes them through. Depends on
// SessionAllocation (the existing `Provider` type) and ThemeCore (Foundation-only: the theme IDs).
// Pure SwiftPM so `swift test` runs it (gate.sh globs Packages/*/).
let package = Package(
  name: "SettingsCore",
  platforms: [.macOS(.v14)],
  products: [
    .library(name: "SettingsCore", targets: ["SettingsCore"]),
  ],
  dependencies: [
    .package(path: "../SessionAllocation"),
    .package(path: "../ThemeCore"),
  ],
  targets: [
    .target(
      name: "SettingsCore",
      dependencies: ["SessionAllocation", "ThemeCore"]),
    .testTarget(
      name: "SettingsCoreTests",
      dependencies: ["SettingsCore", "SessionAllocation", "ThemeCore"],
      // A shape-only Codex `models_cache.json` (PP7): the real key structure, every value synthetic.
      resources: [.copy("Fixtures")]),
  ]
)
