import Foundation
import XCTest

/// Step 6 (RN1b, review-rn1b F2): the app is "Corc" in what users read. This guard reads App/Sources and the
/// Sources folder of EVERY package (found by listing Packages/, so a new package is covered with no edit).
/// Any line that is not a comment and holds the standalone word CommandOS (not part of an identifier such
/// as CommandOSDataFolder) must be on the exact list below: the wire, internal, data and RN2 names the plan
/// keeps (unpublished plan "step6-corc", 4.1). The list holds whole trimmed lines, so a kept line
/// that changes at all fails here until someone reviews it.
final class OldAppNameGuardTests: XCTestCase {
  /// (file path from the repository root, whole trimmed line).
  private static let keptLines: [(path: String, line: String)] = [
    (#"App/Sources/Orchestration/AgentLauncher.swift"#,
     #"let codexLookupQueue = DispatchQueue(label: "CommandOS.codex-conversation-lookup", qos: .utility)"#),
    (#"App/Sources/Orchestration/AgentLauncher.swift"#,
     #"let descriptorQueue = DispatchQueue(label: "CommandOS.saved-agent-sessions")"#),
    (#"App/Sources/Orchestration/AgentLauncher.swift"#,
     #"let exitCheckQueue = DispatchQueue(label: "CommandOS.own-copy-exit-check", qos: .utility)"#),
    (#"App/Sources/Orchestration/Signals/AgentSignalsService.swift"#,
     #"private let queue = DispatchQueue(label: "CommandOS.agent-signals", qos: .utility)"#),
    (#"App/Sources/Sessions/SessionsLane.swift"#,
     #"static let ownCopyStartedFromAgentsSheet = Notification.Name("CommandOS.ownCopyStartedFromAgentsSheet")"#),
    (#"Packages/AgentSignalsCore/Sources/AgentSignalsCore/Codex/CodexThreadFiles.swift"#,
     #"label: String = "CommandOS.codex-thread-files""#),
    (#"Packages/AgentSignalsCore/Sources/AgentSignalsCore/Debug/PtyTap.swift"#,
     #"let queue = DispatchQueue(label: "CommandOS.pty-tap", qos: .utility)"#),
    (#"Packages/AgentSignalsCore/Sources/AgentSignalsCore/Monitor/MonitorInjectionPane.swift"#,
     #"queue = DispatchQueue(label: "CommandOS.pane-write.\(monitor.paneID.uuidString)", qos: .userInitiated)"#),
    // The words an older build typed, which every reader still accepts (`CorcWords`): the one place they live.
    (#"Packages/AgentSignalsCore/Sources/AgentSignalsCore/Markers/CorcWords.swift"#,
     #"public static let start = Family(current: "Corc", legacy: "CommandOS")"#),
    (#"Packages/AgentSignalsCore/Sources/AgentSignalsCore/Markers/CorcWords.swift"#,
     #"public static let messagePreface = Family(current: "Corc message ", legacy: "CommandOS message ")"#),
    (#"Packages/AgentSignalsCore/Sources/AgentSignalsCore/Markers/CorcWords.swift"#,
     #"public static let bodyFrame = Family(current: "Corc body ", legacy: "CommandOS body ")"#),
    (#"Packages/AgentSignalsCore/Sources/AgentSignalsCore/Markers/CorcWords.swift"#,
     #"public static let rotation = Family(current: "Corc rotation ", legacy: "CommandOS rotation ")"#),
    // The old data folder's name (plan §4.2): where the data is before the rename, and the link after it.
    (#"Packages/CommandOSShell/Sources/CommandOSShell/CommandOSDataFolder.swift"#,
     #"public static let oldFolderName = "CommandOS""#),
    (#"Packages/OrchestrationCore/Sources/OrchestrationCore/AgentPaneProcesses.swift"#,
     #"private let refreshQueue = DispatchQueue(label: "CommandOS.agent-pane-processes", qos: .utility)"#),
    (#"Packages/OrchestrationCore/Sources/OrchestrationCore/Rotation/RotationTurnWatch.swift"#,
     #"private let replyQueue = DispatchQueue(label: "CommandOS.rotation-replies", qos: .utility)"#),
    (#"Packages/WorktreeCore/Sources/WorktreeCore/WorktreeLocker.swift"#,
     #"private static let reasonPrefix = "CommandOS agent ""#),
  ]

  private static let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CommandOSShellTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CommandOSShell
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root

  private static func sourceFolders() throws -> [URL] {
    let packages = root.appendingPathComponent("Packages")
    let names = try FileManager.default.contentsOfDirectory(atPath: packages.path).sorted()
    let folders = names.map { packages.appendingPathComponent($0).appendingPathComponent("Sources") }
    return [root.appendingPathComponent("App/Sources")]
      + folders.filter { FileManager.default.fileExists(atPath: $0.path) }
  }

  func testOnlyKeptLinesNameTheOldApp() throws {
    let word = try NSRegularExpression(pattern: "(?<![A-Za-z0-9_])CommandOS(?![A-Za-z0-9_])")
    let kept = Set(Self.keptLines.map { "\($0.path)\u{0}\($0.line)" })
    var seenKept = Set<String>()
    var offenders: [String] = []
    var scanned = 0
    for folder in try Self.sourceFolders() {
      guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) else {
        return XCTFail("No sources at \(folder.path)")
      }
      for case let file as URL in walker where file.pathExtension == "swift" {
        scanned += 1
        let path = String(file.path.dropFirst(Self.root.path.count + 1))
        let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
        for (index, raw) in lines.enumerated() {
          let line = raw.trimmingCharacters(in: .whitespaces)
          if line.hasPrefix("//") || line.hasPrefix("*") || line.hasPrefix("/*") { continue }
          guard word.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) != nil else { continue }
          let key = "\(path)\u{0}\(line)"
          if kept.contains(key) { seenKept.insert(key) } else { offenders.append("\(path):\(index + 1): \(line.prefix(100))") }
        }
      }
    }
    XCTAssertGreaterThan(scanned, 300, "the source folders were not found")
    XCTAssertTrue(offenders.isEmpty, "A line names the old app. Use Corc, or review it onto the kept list:\n\(offenders.joined(separator: "\n"))")
    XCTAssertEqual(seenKept, kept, "A kept line is gone or changed: remove it from the list, or restore it")
  }
}
