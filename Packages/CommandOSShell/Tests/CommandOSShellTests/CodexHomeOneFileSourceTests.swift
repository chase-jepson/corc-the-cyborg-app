import Foundation
import XCTest

/// I5 (CT-111): Corc writes exactly one file in a user's `CODEX_HOME`, and `CodexMessageToolsProfileStore` is what writes it.
/// A scan, because a behavior test only sees the paths it runs: every source that names a Codex home and calls a file-writing API
/// is on this list, with what it writes. A new one fails here, and a reader decides. `CodexProfileLaunchTests` lists a fake home.
final class CodexHomeOneFileSourceTests: XCTestCase {
  private static let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CommandOSShellTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CommandOSShell
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root

  private static let namesACodexHome = #"codexHome|CODEX_HOME|"\.codex"|/\.codex"#
  private static let writesAFile =
    #"\.write\(|createFile\(|createDirectory\(|moveItem\(|copyItem\(|removeItem\(|renamex_np\(|\brename\(|trashItem\(|ftruncate\(|"#
    + #"FileReplacement|O_CREAT|O_WRONLY|O_RDWR|\bunlink\(|\bmkdir\(|\bsymlink\("#

  /// Each source that does both, and where its writes go. None but the first two write in a Codex home.
  private static let known: [String: String] = [
    "Packages/OrchestrationCore/Sources/OrchestrationCore/CodexMessageToolsProfileStore.swift": "the one file",
    "Packages/OrchestrationCore/Sources/OrchestrationCore/CodexMessageToolsProfileStore+Record.swift": "the record, in Corc's data folder",
    "Packages/OrchestrationCore/Sources/OrchestrationCore/CodexLimitRecorder.swift": "Corc's data folder; refuses a Codex folder",
    "Packages/PlaybookCore/Sources/PlaybookRunner/Adapters/Codex/CodexThreadStore.swift": "its own scratch copy",
    "App/Sources/Snapshot/SnapshotStage.swift": "the snapshot's stand-in folder",
    "App/Sources/Usage/UsageStore.swift": "Corc's usage cache",
  ]

  private func sources() -> [(path: String, code: String)] {
    let folders = ["App/Sources"] + ((try? FileManager.default.contentsOfDirectory(atPath: Self.root.appendingPathComponent("Packages").path)) ?? [])
      .map { "Packages/\($0)/Sources" }
    return folders.flatMap { folder -> [(path: String, code: String)] in
      let files = FileManager.default.enumerator(at: Self.root.appendingPathComponent(folder), includingPropertiesForKeys: nil)?
        .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
      return files.compactMap { url in
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let code = text.components(separatedBy: "\n")
          .map { line in line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? line }
          .joined(separator: "\n")
        return (String(url.path.dropFirst(Self.root.path.count + 1)), code)
      }
    }
  }

  private func found(_ pattern: String, in code: String) -> Bool {
    code.range(of: pattern, options: .regularExpression) != nil
  }

  /// ⟲ I5: only these sources both name a Codex home and write files.
  func testOnlyTheProfileStoreWritesInACodexHome() {
    let all = sources()
    XCTAssertGreaterThan(all.count, 200, "the sources were not found")
    let writers = all.filter { found(Self.namesACodexHome, in: $0.code) && found(Self.writesAFile, in: $0.code) }.map(\.path)
    XCTAssertEqual(Set(writers), Set(Self.known.keys), "a new source writes files and names a Codex home: read it, then list it")
  }

  /// ⟲ I5: no pane's launch hands Codex `hooks` or `notify` settings by `-c`, whatever the file is called: the launch's own arguments
  /// live in `AutomationLaunchArguments`. A playbook's audit run is another path, and turns them off for its own child (R26, a non-goal here).
  func testNoPaneLaunchPassesHooksOrNotifyToCodex() {
    let launchSources = sources().filter { !$0.path.hasPrefix("Packages/PlaybookCore/") }
    XCTAssertGreaterThan(launchSources.count, 200)
    XCTAssertTrue(launchSources.contains { $0.path.hasSuffix("AutomationLaunchArguments.swift") }, "the launch's arguments were not scanned")
    for (path, code) in launchSources {
      XCTAssertFalse(found(#""hooks\.|"notify="#, in: code), path)
    }
  }
}
