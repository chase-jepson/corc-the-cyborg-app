// swift-tools-version: 6.0
import PackageDescription

// TH4a probe (themes plan A3): runs a real agent CLI in a PTY whose answers come from SwiftTerm's own
// headless `Terminal` engine (DA1, CPR, XTVERSION, OSC 10/11 like the app's view), and logs every byte.
let package = Package(
  name: "ThemeProbe",
  platforms: [.macOS(.v14)],
  dependencies: [
    .package(url: "https://github.com/migueldeicaza/SwiftTerm", exact: "1.18.0"),
  ],
  targets: [
    .executableTarget(
      name: "ThemeProbe",
      dependencies: [.product(name: "SwiftTerm", package: "SwiftTerm")],
      swiftSettings: [.swiftLanguageMode(.v5)]),
  ]
)
