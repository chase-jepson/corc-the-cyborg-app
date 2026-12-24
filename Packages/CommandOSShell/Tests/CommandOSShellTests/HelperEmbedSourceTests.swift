import CommandOSShell
import Foundation
import XCTest

/// The App has no test target: pin that `App/project.yml` links the core-three packages and embeds the
/// `commandos-agent` helper at `Contents/Helpers/commandos-agent`, signed ad hoc (core-three I1a #1).
/// Every agent launch names that path in its hooks, status line and MCP server; without the embed each
/// of them would fail. YAML comment lines are removed first, so a comment can't satisfy a pin.
///
/// The embed script itself is RUN here (review-i1a LOW-6), as Xcode runs it (`/bin/sh -c`), with
/// `xcrun`, `lipo` and `codesign` swapped for fakes that record what they were asked: a clean
/// environment for SwiftPM, Release built as release, one build per architecture joined by lipo, and a
/// signed staged copy renamed into place — never a write to the helper in place.
final class HelperEmbedSourceTests: XCTestCase {
  private static let repository = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CommandOSShellTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CommandOSShell
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root

  private static func projectYAML() throws -> String {
    try String(contentsOf: repository.appendingPathComponent("App/project.yml"), encoding: .utf8)
      .components(separatedBy: "\n")
      .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
      .joined(separator: "\n")
  }

  /// The embed script's text: from its name to the next top-level key of the target.
  private static func embedScript() throws -> String {
    let yaml = try projectYAML()
    let start = try XCTUnwrap(yaml.range(of: "- name: Embed commandos-agent"), "no embed script")
    let rest = yaml[start.upperBound...]
    let end = rest.range(of: "\n    info:")?.lowerBound ?? rest.endIndex
    return String(rest[..<end])
  }

  /// The script as the shell gets it: the `script: |` block, its indentation removed.
  private static func embedShellScript() throws -> String {
    let lines = try embedScript().components(separatedBy: "\n")
    let first = try XCTUnwrap(lines.firstIndex { $0.trimmingCharacters(in: .whitespaces) == "script: |" })
    let indent = String(repeating: " ", count: 10)
    let body = lines[(first + 1)...].prefix { $0.isEmpty || $0.hasPrefix(indent) }
    return body.map { String($0.dropFirst(min(indent.count, $0.count))) }.joined(separator: "\n") + "\n"
  }

  /// ⟲ The three new packages are declared and linked into the app.
  func testTheCoreThreePackagesAreLinked() throws {
    let yaml = try Self.projectYAML()
    for package in ["AgentStateCore", "AgentSignalsCore", "AgentBridgeCore"] {
      XCTAssertTrue(yaml.contains("  \(package):\n    path: ../Packages/\(package)\n"), "\(package) is not declared")
      XCTAssertTrue(
        yaml.contains("      - package: \(package)\n        product: \(package)\n"), "\(package) is not linked")
    }
  }

  /// ⟲ The helper is built from AgentBridgeCore's `commandos-agent` product into
  /// `Contents/Helpers/commandos-agent`, signed ad hoc — after the build, before Xcode signs the app. The
  /// helper is the script's declared output: without it an incremental build replaced the helper after
  /// the app was sealed, and `codesign --verify --deep --strict` failed ("nested code is modified").
  func testTheHelperIsEmbeddedInContentsHelpersAndSignedAdHoc() throws {
    let yaml = try Self.projectYAML()
    XCTAssertTrue(yaml.contains("    postBuildScripts:\n      - name: Embed commandos-agent"), "not a post-build script")
    let script = try Self.embedScript()
    XCTAssertTrue(script.contains("set -euo pipefail"), "a failed step must fail the build")
    XCTAssertTrue(script.contains(#"package="$SRCROOT/../Packages/AgentBridgeCore""#))
    XCTAssertTrue(script.contains("--product commandos-agent"))
    XCTAssertTrue(script.contains(#"helpers="$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH/Helpers""#))
    XCTAssertTrue(script.contains(#"/bin/mv -f "$staged" "$helpers/commandos-agent""#))
    XCTAssertFalse(script.contains("ditto"), "never copied over the helper in place")
    XCTAssertTrue(
      script.contains("outputFiles:\n          - $(TARGET_BUILD_DIR)/$(CONTENTS_FOLDER_PATH)/Helpers/commandos-agent\n"),
      "declared, so Xcode signs the app after the helper and again when it changes")
    XCTAssertTrue(yaml.contains("ENABLE_USER_SCRIPT_SANDBOXING: NO"), "the script reads ../Packages and runs SwiftPM")
  }

  // MARK: Running the script with fake tools (LOW-6)

  private struct EmbedRun {
    let root: URL
    let result: BoundedProcessResult

    var helpers: URL {
      root.appendingPathComponent("Build Products/Corc the Cyborg.app/Contents/Helpers", isDirectory: true)
    }
    var helper: URL { helpers.appendingPathComponent("commandos-agent") }

    func text(_ name: String) -> String? {
      try? String(contentsOf: root.appendingPathComponent("tools/\(name)"), encoding: .utf8)
    }

    /// Each `xcrun` call: its arguments, and the environment it got.
    var xcrunCalls: [(arguments: [String], environment: [String: String])] {
      (text("xcrun.log") ?? "").components(separatedBy: "--- call\n").dropFirst().map { call in
        let lines = call.components(separatedBy: "\n")
        let arguments = lines.filter { $0.hasPrefix("ARG ") }.map { String($0.dropFirst(4)) }
        let environment = lines.filter { $0.hasPrefix("ENV ") }.reduce(into: [String: String]()) { found, line in
          let pair = line.dropFirst(4).split(separator: "=", maxSplits: 1).map(String.init)
          if pair.count == 2 { found[pair[0]] = pair[1] }
        }
        return (arguments, environment)
      }
    }

    func lines(_ name: String) -> [String]? {
      text(name).map { $0.components(separatedBy: "\n").filter { !$0.isEmpty } }
    }
  }

  /// Writes the fake tools, runs the script with Xcode's variables plus build settings that must never
  /// reach SwiftPM, and returns what happened. Bounded: the run is killed after 60 s.
  private func runEmbedScript(
    configuration: String, archs: String, existingHelper: String? = nil, file: StaticString = #filePath,
    line: UInt = #line
  ) throws -> EmbedRun {
    let root = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
      .appendingPathComponent("i1a-fix-embed-\(UUID().uuidString)", isDirectory: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    let tools = root.appendingPathComponent("tools", isDirectory: true)
    for folder in [tools, root.appendingPathComponent("Temp"), root.appendingPathComponent("home")] {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    let fakes = [
      // Like SwiftPM's newer build system, the bin path depends on the scratch folder only, not --arch.
      "xcrun": """
        #!/bin/bash
        { echo "--- call"; for a in "$@"; do echo "ARG $a"; done; /usr/bin/env | /usr/bin/sed 's/^/ENV /'; } >> '\(tools.path)/xcrun.log'
        arch=""; scratch=""; show=0; previous=""
        for a in "$@"; do
          [ "$previous" = "--arch" ] && arch="$a"
          [ "$previous" = "--scratch-path" ] && scratch="$a"
          [ "$a" = "--show-bin-path" ] && show=1
          previous="$a"
        done
        bin="$scratch/out/Products/Release"
        if [ "$show" = 1 ]; then echo "$bin"; exit 0; fi
        /bin/mkdir -p "$bin" && printf 'slice-%s' "$arch" > "$bin/commandos-agent"
        """,
      "lipo": """
        #!/bin/bash
        printf '%s\\n' "$@" > '\(tools.path)/lipo.args'
        args=("$@"); out=""
        for ((i = 0; i < ${#args[@]}; i++)); do [ "${args[$i]}" = "-output" ] && out="${args[$((i + 1))]}"; done
        : > "$out"
        for a in "$@"; do
          case "$a" in -create|-output|"$out") ;; *) /bin/cat "$a" >> "$out"; printf '+' >> "$out" ;; esac
        done
        """,
      "codesign": """
        #!/bin/bash
        printf '%s\\n' "$@" > '\(tools.path)/codesign.args'
        """,
    ]
    for (name, text) in fakes {
      let url = tools.appendingPathComponent(name)
      try Data((text + "\n").utf8).write(to: url)
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }
    var script = try Self.embedShellScript()
    for name in ["xcrun", "lipo", "codesign"] {
      let real = "/usr/bin/\(name)"
      XCTAssertTrue(script.contains(real), "the script names \(real)", file: file, line: line)
      script = script.replacingOccurrences(of: real, with: tools.appendingPathComponent(name).path)
    }
    let products = root.appendingPathComponent("Build Products", isDirectory: true)
    if let existingHelper {
      let helpers = products.appendingPathComponent("Corc the Cyborg.app/Contents/Helpers", isDirectory: true)
      try FileManager.default.createDirectory(at: helpers, withIntermediateDirectories: true)
      try Data(existingHelper.utf8).write(to: helpers.appendingPathComponent("commandos-agent"))
      try FileManager.default.linkItem(
        at: helpers.appendingPathComponent("commandos-agent"), to: root.appendingPathComponent("held-open"))
    }
    let environment = [
      "CONFIGURATION": configuration, "ARCHS": archs, "SRCROOT": root.appendingPathComponent("App").path,
      "TARGET_TEMP_DIR": root.appendingPathComponent("Temp").path, "TARGET_BUILD_DIR": products.path,
      "CONTENTS_FOLDER_PATH": "Corc the Cyborg.app/Contents", "HOME": root.appendingPathComponent("home").path,
      "DEVELOPER_DIR": "/Applications/Xcode.app/Contents/Developer", "TMPDIR": root.path, "PATH": "/usr/bin:/bin",
      // Xcode build settings that must never reach `swift build`.
      "SDKROOT": "/poison/sdk", "SWIFT_EXEC": "/poison/swiftc", "OTHER_SWIFT_FLAGS": "-poison", "CC": "/poison/cc",
    ]
    let result = BoundedProcess().runBlocking(
      BoundedProcessSpec(
        executableURL: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script], environment: environment,
        workingDirectory: root, standardInput: Data(), inputEnd: .afterInput, timeout: 60, killGrace: 1,
        stdoutLimit: 1 << 20, stderrLimit: 1 << 20),
      control: BoundedProcessControl(), hooks: BoundedProcessHooks())
    XCTAssertNil(result.stop, "the script ran past its deadline", file: file, line: line)
    return EmbedRun(root: root, result: result)
  }

  /// ⟲ (the reviewer's M15 and M15b) SwiftPM gets a clean environment — none of Xcode's build settings —
  /// and a Release build is built as release, once per architecture, joined by lipo, signed as a staged
  /// copy and renamed into place.
  func testAUniversalReleaseBuildsEachArchitectureCleanAndRenamesASignedCopy() throws {
    let run = try runEmbedScript(configuration: "Release", archs: "arm64 x86_64")
    XCTAssertEqual(run.result.exitStatus, 0, String(decoding: run.result.stderr, as: UTF8.self))
    let calls = run.xcrunCalls
    XCTAssertEqual(calls.count, 4, "a build and a bin path per architecture")
    for call in calls {
      let configuration = call.arguments.firstIndex(of: "--configuration").map { call.arguments[$0 + 1] }
      XCTAssertEqual(configuration, "release", "\(call.arguments)")
      for poison in ["SDKROOT", "SWIFT_EXEC", "OTHER_SWIFT_FLAGS", "CC", "CONFIGURATION", "ARCHS", "TARGET_BUILD_DIR"] {
        XCTAssertNil(call.environment[poison], "\(poison) reached swift build")
      }
      XCTAssertEqual(call.environment["PATH"], "/usr/bin:/bin:/usr/sbin:/sbin")
      XCTAssertEqual(call.environment["DEVELOPER_DIR"], "/Applications/Xcode.app/Contents/Developer")
      XCTAssertEqual(Array(call.arguments.prefix(2)), ["swift", "build"])
    }
    let arches = calls.compactMap { call in call.arguments.firstIndex(of: "--arch").map { call.arguments[$0 + 1] } }
    XCTAssertEqual(arches, ["arm64", "arm64", "x86_64", "x86_64"])
    let scratches = calls.compactMap { call in
      call.arguments.firstIndex(of: "--scratch-path").map { call.arguments[$0 + 1] }
    }
    let scratch = run.root.appendingPathComponent("Temp/commandos-agent-build").path
    XCTAssertEqual(scratches, ["\(scratch)/arm64", "\(scratch)/arm64", "\(scratch)/x86_64", "\(scratch)/x86_64"], "a scratch per architecture")
    let lipo = try XCTUnwrap(run.lines("lipo.args"), "lipo joins the slices")
    XCTAssertEqual(
      Array(lipo.prefix(3)),
      ["-create", "\(scratch)/arm64/out/Products/Release/commandos-agent",
       "\(scratch)/x86_64/out/Products/Release/commandos-agent"])
    XCTAssertEqual(lipo.dropLast().last, "-output")
    let staged = try XCTUnwrap(lipo.last)
    XCTAssertTrue(staged.hasPrefix(run.helpers.appendingPathComponent(".commandos-agent.").path), staged)
    XCTAssertEqual(
      run.lines("codesign.args"),
      ["--force", "--sign", "-", "--timestamp=none", "--identifier", "commandos-agent", staged], "the staged copy is signed")
    XCTAssertEqual(try String(contentsOf: run.helper, encoding: .utf8), "slice-arm64+slice-x86_64+")
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: run.helpers.path), ["commandos-agent"], "no staged copy left")
  }

  /// ⟲ A Debug build of one architecture copies its one slice, built as debug — no lipo — and replaces
  /// an existing helper by rename: the old file (a running hook may hold it) is never written.
  func testADebugBuildOfOneArchitectureReplacesTheHelperByRename() throws {
    let run = try runEmbedScript(configuration: "Debug", archs: "arm64", existingHelper: "old helper")
    XCTAssertEqual(run.result.exitStatus, 0, String(decoding: run.result.stderr, as: UTF8.self))
    let configurations = run.xcrunCalls.map { call in
      call.arguments.firstIndex(of: "--configuration").map { call.arguments[$0 + 1] }
    }
    XCTAssertEqual(configurations, ["debug", "debug"])
    XCTAssertNil(run.text("lipo.args"), "one slice needs no lipo")
    XCTAssertEqual(try String(contentsOf: run.helper, encoding: .utf8), "slice-arm64")
    XCTAssertEqual(
      try String(contentsOf: run.root.appendingPathComponent("held-open"), encoding: .utf8), "old helper",
      "the old helper's file was replaced, not written")
  }

  /// No architecture to build for fails the build, and writes no helper.
  func testNoArchitectureFailsTheBuild() throws {
    let run = try runEmbedScript(configuration: "Debug", archs: "")
    XCTAssertNotEqual(run.result.exitStatus, 0)
    XCTAssertFalse(FileManager.default.fileExists(atPath: run.helper.path))
  }
}
