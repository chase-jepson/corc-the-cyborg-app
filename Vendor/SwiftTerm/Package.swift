// swift-tools-version:5.9
import PackageDescription

// SwiftTerm, vendored (README.md): upstream's `SwiftTerm` library target exactly as its own manifest declares it
// on macOS (same path, resources, platforms and Swift 5 mode). Upstream's executables (Termcast, SwiftTermFuzz),
// tests and benchmarks are not vendored, so neither are their package dependencies.
let package = Package(
    name: "SwiftTerm",
    platforms: [
        .iOS(.v14),
        .macOS(.v11),
        .tvOS(.v13),
        .visionOS(.v1)
    ],
    products: [
        .library(name: "SwiftTerm", targets: ["SwiftTerm"]),
    ],
    targets: [
        .target(
            name: "SwiftTerm",
            path: "Sources/SwiftTerm",
            exclude: ["Mac/README.md"],
            resources: [
                .process("Apple/Metal/Shaders.metal")
            ]
        ),
    ],
    swiftLanguageVersions: [.v5]
)
