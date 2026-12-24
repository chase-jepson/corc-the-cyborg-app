// swift-tools-version: 6.0
import PackageDescription

// CorcAvatarCore — the Corc avatar (step 6, unpublished plan "step6-corc" §4.6). V0 ships the vendored
// runtime only: the five design files under `Runtime/` plus their MANIFEST.json, copied into the package's
// resource bundle (the HelpCore precedent). Scripts/vendor-corc.sh imports them; Scripts/check-corc-pin.sh
// keeps them equal to the manifest. `Host/` holds our own page and bridge (M1): the director, the verified
// assets, the scheme handler and the web host. `Sounds/` holds Corc's sound seam and cue policy (SFX1); its
// tones in `Sounds/Audio/` (made by Scripts/make-corc-sounds.swift) are copied into the same resource bundle.
let package = Package(
  name: "CorcAvatarCore",
  platforms: [.macOS(.v14)],
  products: [
    .library(name: "CorcAvatarHost", targets: ["CorcAvatarHost"]),
  ],
  targets: [
    .target(
      name: "CorcAvatarHost",
      exclude: ["Sounds/README.md"],
      resources: [.copy("Runtime"), .copy("Host"), .copy("Sounds/Audio")]),
    .testTarget(
      name: "CorcAvatarHostTests",
      dependencies: ["CorcAvatarHost"],
      resources: [.copy("Fixtures")]),
  ]
)
