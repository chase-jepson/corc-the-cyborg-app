// swift-tools-version: 6.0
import PackageDescription

// ThemeCore — the pure half of Corc themes (unpublished plan "themes" §3, §17 A1/A4/A6/A13):
// the four theme IDs, UseAI's palettes, the role table (System = today's exact system inks), the
// terminal and editor palettes, `ThemeResolution.resolve(theme:systemIsDark:editorOverride:)`, and the
// WCAG contrast pairs every named palette must pass. The `ThemeCore` target is Foundation only, so
// SettingsCore can depend on it; `ThemeCoreAppKit` holds the AppKit bridges the editor and terminal
// packages use; `ThemeCoreSwiftUI` the SwiftUI side the app's views draw with (tested by pixels).
// Pure SwiftPM so `swift test` runs it (gate.sh globs Packages/*/).
let package = Package(
  name: "ThemeCore",
  platforms: [.macOS(.v14)],
  products: [
    .library(name: "ThemeCore", targets: ["ThemeCore"]),
    .library(name: "ThemeCoreAppKit", targets: ["ThemeCoreAppKit"]),
    .library(name: "ThemeCoreSwiftUI", targets: ["ThemeCoreSwiftUI"]),
  ],
  targets: [
    .target(name: "ThemeCore"),
    .target(name: "ThemeCoreAppKit", dependencies: ["ThemeCore"]),
    .target(name: "ThemeCoreSwiftUI", dependencies: ["ThemeCore", "ThemeCoreAppKit"]),
    .testTarget(
      name: "ThemeCoreSwiftUITests",
      dependencies: ["ThemeCore", "ThemeCoreSwiftUI"]),
    .testTarget(
      name: "ThemeCoreTests",
      dependencies: ["ThemeCore", "ThemeCoreAppKit"],
      exclude: ["Fixtures"]),
  ]
)
