// swift-tools-version: 6.0
import PackageDescription

// TerminalTheming — the one place Corc sets how a SwiftTerm view looks (themes plan §3, §7, A13;
// settings plan SH2, A6/A7): `TerminalThemeApplier` applies a ThemeCore `TerminalPalette` to a real
// `TerminalView`, or restores the view's own defaults for System dark, and says which `OSC 10/11` colors
// that view will report. `TerminalPreferences` follows Settings ▸ Terminal (font, size, scrollback,
// Option key) for new panes and live ones. Tested against real SwiftTerm views off screen (pixels at
// 1x, the view's own query answers, its resize callbacks). It also holds `StagedPaneTerminal`, the headless
// SwiftTerm terminal that answers a staged successor pane's cursor report (core-three A6a), and
// `TerminalScreenRows`, the one reading of a pane's rows (each up to the terminal's width) that the App's
// screen checks and SwiftTermContract's replays share. SwiftTerm is the vendored copy the app builds
// (Vendor/SwiftTerm).
let package = Package(
  name: "TerminalTheming",
  platforms: [.macOS(.v14)],
  products: [
    .library(name: "TerminalTheming", targets: ["TerminalTheming"]),
  ],
  dependencies: [
    .package(path: "../ThemeCore"),
    .package(path: "../TerminalCore"),
    .package(path: "../SettingsCore"),
    .package(path: "../../Vendor/SwiftTerm"),
  ],
  targets: [
    .target(
      name: "TerminalTheming",
      dependencies: [
        .product(name: "ThemeCore", package: "ThemeCore"),
        .product(name: "ThemeCoreAppKit", package: "ThemeCore"),
        .product(name: "TerminalCore", package: "TerminalCore"),
        .product(name: "SettingsCore", package: "SettingsCore"),
        .product(name: "SwiftTerm", package: "SwiftTerm"),
      ]),
    .testTarget(
      name: "TerminalThemingTests",
      dependencies: [
        "TerminalTheming",
        .product(name: "ThemeCore", package: "ThemeCore"),
        .product(name: "TerminalCore", package: "TerminalCore"),
        .product(name: "SettingsCore", package: "SettingsCore"),
        .product(name: "SwiftTerm", package: "SwiftTerm"),
      ]),
  ]
)
