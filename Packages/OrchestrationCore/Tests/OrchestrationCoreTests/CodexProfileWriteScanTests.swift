import Foundation
import XCTest

/// I5 (plan A13): Corc writes exactly one file in a user's `CODEX_HOME`, and only `CodexMessageToolsProfileStore` writes
/// it. A pin of the source text, so a new writer has to pass here. It proves no behavior (`CodexProfileLaunchTests` lists a
/// fake home after a launch). Line comments are removed first.
final class CodexProfileWriteScanTests: XCTestCase {
  private static let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // OrchestrationCoreTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // OrchestrationCore
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root

  private static let store = "Packages/OrchestrationCore/Sources/OrchestrationCore/CodexMessageToolsProfileStore.swift"
  private static let storeRecord = "Packages/OrchestrationCore/Sources/OrchestrationCore/CodexMessageToolsProfileStore+Record.swift"
  private static let profile = "Packages/OrchestrationCore/Sources/OrchestrationCore/CodexMessageToolsProfile.swift"

  /// What names a Codex folder.
  private static let namesACodexHome = #"codexHome|codexHomes|CODEX_HOME|codexTestHome|codexHomeByWorkspace|\.codex\b"#
  /// What changes a file. A PTY write (`writer.write(bytes`) is no such call.
  private static let writesAFile =
    #"\.write\(to:|\.write\(toFile:|createFile\(|createDirectory\(|moveItem\(|copyItem\(|removeItem\(|replaceItem\("#
    + #"|\bunlink\(|\brename\(|renamex_np\(|\blink\(|\bsymlink\(|\bmkdir\(|\bO_CREAT\b|\bO_WRONLY\b|\bO_RDWR\b"#
    + #"|\bftruncate\("#

  /// Each source that names a Codex folder and writes files for another reason, with that reason. A new one must come
  /// here on purpose: it's the place to ask whether it writes in `CODEX_HOME`.
  private static let others: [String: String] = [
    "App/Sources/Snapshot/SnapshotStage.swift": "stands up a snapshot run's own stage home, never a user's",
    "App/Sources/Usage/UsageStore.swift": "its own empty usage folder in Corc's data folder",
    "Packages/OrchestrationCore/Sources/OrchestrationCore/CodexLimitRecorder.swift":
      "its own folder in Corc's data folder; it names Codex's homes only to refuse a folder in one (CX5, D5)",
    "Packages/PlaybookCore/Sources/PlaybookRunner/Adapters/Codex/CodexThreadStore.swift":
      "copies Codex's state to a scratch folder; reads the original",
  ]

  private static func sources() throws -> [(path: String, code: String)] {
    let folders = [root.appendingPathComponent("App/Sources"), root.appendingPathComponent("Packages")]
    var found: [(String, String)] = []
    for folder in folders {
      let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?
        .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" && !$0.path.contains("/.build/") } ?? []
      for file in files {
        let path = String(file.path.dropFirst(root.path.count + 1))
        guard path.hasPrefix("App/") || path.contains("/Sources/") else { continue }
        let code = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
          .map { line in line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? line }.joined(separator: "\n")
        found.append((path, code))
      }
    }
    return found
  }

  private static func findings(in sources: [(path: String, code: String)]) throws -> [String] {
    let home = try NSRegularExpression(pattern: namesACodexHome)
    let write = try NSRegularExpression(pattern: writesAFile)
    return sources.compactMap { path, code in
      let range = NSRange(code.startIndex..., in: code)
      guard home.firstMatch(in: code, range: range) != nil, write.firstMatch(in: code, range: range) != nil else { return nil }
      return [store, storeRecord].contains(path) || others[path] != nil ? nil : path
    }
  }

  /// ⟲ Mutant "a second writer" (I5): a source that names a Codex folder and writes a file is the store, or one of the
  /// reviewed others.
  func testOnlyTheProfileStoreWritesUnderACodexHome() throws {
    let sources = try Self.sources()
    XCTAssertGreaterThan(sources.count, 200, "the sources were not found")
    XCTAssertTrue(sources.contains { $0.path == Self.store }, "the store was not scanned")
    XCTAssertEqual(try Self.findings(in: sources), [])
  }

  /// ⟲ The scan finds each way to write beside a Codex folder, and a read or a PTY write is none.
  func testTheScanFindsAWriterAndNotAReader() throws {
    let writers = [
      #"try data.write(to: URL(fileURLWithPath: codexHome + "/x"))"#,
      #"FileManager.default.createFile(atPath: codexHome + "/x", contents: nil)"#,
      #"let fd = open(codexHome + "/x", O_WRONLY)"#,
      #"unlink(codexHome + "/x")"#,
      #"rename("/tmp/x", codexHome + "/x")"#,
    ]
    for code in writers {
      XCTAssertEqual(try Self.findings(in: [("A.swift", code)]), ["A.swift"], code)
    }
    let readers = [
      #"let data = FileManager.default.contents(atPath: codexHome + "/config.toml")"#,
      #"try writer.write(bytes, within: deadline)"#,
      #"try data.write(to: other)"#,
    ]
    for code in readers {
      XCTAssertEqual(try Self.findings(in: [("A.swift", code)]), [], code)
    }
  }

  /// ⟲ The file's name lives in one place: `CodexMessageToolsProfile`. No other source spells it to write around the store.
  func testTheFilesNameLivesInOnePlace() throws {
    for (path, code) in try Self.sources() where path != Self.profile {
      XCTAssertFalse(code.contains("corc-message-tools"), path)
      XCTAssertFalse(code.contains(".config.toml"), path)
    }
  }

  /// ⟲ The lane's D5: `codex -p x app-server` exits 1 (measured), so no launch of Codex's server takes the profile. Today
  /// that server is the usage probe (`ProbeCommand`), and Playbooks ban it.
  func testNoAppServerLaunchTakesTheProfile() throws {
    let lines = try Self.sources().flatMap { path, code in
      code.components(separatedBy: "\n").filter { $0.contains("\"app-server\"") }.map { (path: path, line: $0) }
    }
    XCTAssertEqual(lines.count, 2, "the usage probe's launch and the Playbooks' ban: \(lines)")
    XCTAssertTrue(lines.contains { $0.line.contains(#"["app-server", "--stdio"]"#) }, "the usage probe's arguments, exactly")
    for (path, line) in lines {
      for word in ["\"-p\"", "\"--profile\"", "CodexMessageToolsProfile"] {
        XCTAssertFalse(line.contains(word), "\(path) names \(word): \(line)")
      }
    }
  }

  /// ⟲ I5: Corc never edits `config.toml`, never passes `-c hooks.*`, never sets `notify`; the plain `config.toml` path is
  /// only read. The store's only target is its own file.
  func testTheStoreWritesOnlyItsOwnFile() throws {
    let code = try XCTUnwrap(try Self.sources().first { $0.path == Self.store }?.code)
    XCTAssertFalse(code.contains("config.toml"), "the store names no other Codex file")
    XCTAssertTrue(code.contains("CodexMessageToolsProfile.path(codexHome: codexHome)"))
  }
}
