// swift-tools-version: 6.0
import PackageDescription

// FileWorkspaceCore — WS-C's pure logic: the file-tree model + enumeration, an FS-watching seam, and
// the editor buffer built on DocumentCore's DocumentSnapshot (byte-lossless source of truth) +
// DocumentReconciler (external-change detection on save). No SwiftUI — the App/Sources/Files views
// (Phase 2) consume this package. Pure SwiftPM so `swift test` runs it directly, mirroring
// SessionAllocation/SessionRotation.
let package = Package(
  name: "FileWorkspaceCore",
  platforms: [.macOS(.v14)],
  products: [
    .library(name: "FileWorkspaceCore", targets: ["FileWorkspaceCore"]),
  ],
  dependencies: [
    .package(path: "../DocumentCore"),
    .package(path: "../ThemeCore"),
  ],
  targets: [
    .target(
      name: "FileWorkspaceCore",
      dependencies: [
        "DocumentCore",
        .product(name: "ThemeCore", package: "ThemeCore"),
        .product(name: "ThemeCoreAppKit", package: "ThemeCore"),
      ]),
    .testTarget(
      name: "FileWorkspaceCoreTests",
      dependencies: [
        "FileWorkspaceCore",
        .product(name: "ThemeCore", package: "ThemeCore"),
        .product(name: "ThemeCoreAppKit", package: "ThemeCore"),
      ]),
  ]
)
