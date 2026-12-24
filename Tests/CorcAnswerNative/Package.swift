// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "CorcAnswerNativeChecks",
  platforms: [.macOS(.v14)],
  dependencies: [.package(path: "../../Packages/CorcAvatarCore")],
  targets: [
    .executableTarget(
      name: "CorcAnswerNativeChecks",
      dependencies: [.product(name: "CorcAvatarHost", package: "CorcAvatarCore")],
      path: ".",
      exclude: ["run.sh"],
      sources: ["CorcSelectableAnswer.swift", "CorcSelectableAnswerChecks.swift"],
      swiftSettings: [.unsafeFlags(["-warnings-as-errors"])])
  ])
