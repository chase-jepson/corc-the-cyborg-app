import Foundation
import XCTest

/// lane-prec: the Debug PTY tap is Debug only and off without its flag. Its logic (`PtyTap`, the PTY
/// session's write observer, the runner's look tap) is tested in AgentSignalsCore and TerminalCore, its
/// replay in SwiftTermContract; these pin the App's glue and that a Release build has none of it.
/// Comments are removed first.
final class DebugPtyTapSourceTests: XCTestCase {
  private static let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CommandOSShellTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CommandOSShell
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root

  private static let taps = "App/Sources/Orchestration/Debug/PtyTaps.swift"
  private static let tap = "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Debug/PtyTap.swift"
  private static let store = "App/Sources/Sessions/TerminalViewStore.swift"
  private static let names = ["PtyTap", "setWriteObserver", "lookTap", "commandos-debug-pty-tap"]

  private static func code(_ path: String) throws -> String {
    ToolbarSourcePin.withoutComments(try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8))
  }

  private static func lines(_ code: String) -> [String] {
    code.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
  }

  private static func sources(in folder: String) throws -> [(path: String, code: String)] {
    let files = try XCTUnwrap(FileManager.default.enumerator(at: root.appendingPathComponent(folder), includingPropertiesForKeys: nil))
    return try files.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }.map { file in
      let path = String(file.path.dropFirst(root.path.count + 1))
      return (path, try code(path))
    }
  }

  /// `code` as a Release build compiles it, for a name search: every `#if DEBUG … #endif` block is taken
  /// out, but its `#else` part stays (that IS Release code). Blocks nest by `#if` / `#endif` count.
  static func releaseCode(_ code: String) -> String {
    var kept: [Substring] = []
    var depth = 0  // `#if`s open inside the DEBUG block being skipped (0 = none open)
    var isSkipping = false
    for line in code.split(separator: "\n", omittingEmptySubsequences: false) {
      let text = line.trimmingCharacters(in: .whitespaces)
      if !isSkipping {
        if text == "#if DEBUG" || text.hasPrefix("#if DEBUG ") {
          isSkipping = true
          depth = 0
        } else {
          kept.append(line)
        }
        continue
      }
      if text.hasPrefix("#if") {
        depth += 1
      } else if text.hasPrefix("#endif") {
        if depth == 0 { isSkipping = false } else { depth -= 1 }
      } else if text.hasPrefix("#else") || text.hasPrefix("#elseif"), depth == 0 {
        isSkipping = false
      }
    }
    return kept.joined(separator: "\n")
  }

  /// ⟲ The Release text keeps an `#else` part, drops a DEBUG block (nested `#if`s inside it included), and
  /// keeps what follows.
  func testReleaseCodeKeepsTheElsePart() {
    let code = """
      let a = 1
      #if DEBUG
      let debugOnly = PtyTap()
      #if os(macOS)
      let nested = 1
      #endif
      let debugAfterNested = 9
      #else
      let releaseElse = 2
      #endif
      let b = 3
      #if DEBUG
      let onlyDebug = 4
      #endif
      let c = 5
      """
    let release = Self.releaseCode(code)
    XCTAssertTrue(release.contains("let releaseElse = 2"))
    XCTAssertTrue(release.contains("let a = 1") && release.contains("let b = 3") && release.contains("let c = 5"))
    XCTAssertFalse(release.contains("debugOnly") || release.contains("nested") || release.contains("debugAfterNested") || release.contains("onlyDebug"))
  }

  /// ⟲ The tap's two files are Debug only from their first line to their last, and outside `#if DEBUG` no
  /// App, AgentSignalsCore or TerminalCore source names the tap; the hook list (which `check-debug-hooks.sh`
  /// looks for in a Release app) has every name.
  func testTheTapIsDebugOnly() throws {
    for path in [Self.taps, Self.tap] {
      let lines = Self.lines(try Self.code(path))
      XCTAssertEqual(lines.first, "#if DEBUG", path)
      XCTAssertEqual(lines.last, "#endif", path)
    }
    let sources = try Self.sources(in: "App/Sources") + Self.sources(in: "Packages/AgentSignalsCore/Sources")
      + Self.sources(in: "Packages/TerminalCore/Sources")
    XCTAssertGreaterThan(sources.count, 150, "the sources were not found")
    for (path, code) in sources {
      let release = Self.releaseCode(code)
      for name in Self.names { XCTAssertFalse(release.contains(name), "\(path) names \(name) outside #if DEBUG") }
    }
    let list = try String(contentsOf: Self.root.appendingPathComponent("Scripts/debug-hook-names.txt"), encoding: .utf8)
      .components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
    for name in Self.names { XCTAssertTrue(list.contains(name), "debug-hook-names.txt misses \(name)") }
  }

  /// ⟲ Off without the flag: the one switch is the launch argument, a tap starts only for an agent pane
  /// with it on, and it writes only under the data folder's `debug/pty-tap`.
  func testTheFlagIsTheOnlySwitchAndTheDataFolderTheOnlyPlace() throws {
    let taps = try Self.code(Self.taps)
    XCTAssertTrue(taps.contains("static let shared = PtyTaps(isOn: PtyTap.isOn(ProcessInfo.processInfo.arguments))"))
    XCTAssertTrue(taps.contains("guard isOn, pane.metadata.kind == .agent else { return nil }"))
    XCTAssertTrue(taps.contains("let file = PtyTap.folder(in: CommandOSDataFolder.url)"))
    XCTAssertEqual(taps.components(separatedBy: "tap.openLater(at:").count - 1, 1, "one file, under the data folder, opened off the main thread")
    XCTAssertFalse(taps.contains("tap.open(at:") || taps.contains("tap.close()"), "no tap call waits on the main thread")
    let tap = try Self.code(Self.tap)
    XCTAssertTrue(tap.contains("public static func isOn(_ arguments: [String]) -> Bool { arguments.contains(argument) }"))
    XCTAssertTrue(tap.contains(#"dataFolder.appendingPathComponent("debug", isDirectory: true).appendingPathComponent("pty-tap", isDirectory: true)"#))
  }

  /// ⟲ The view's tap starts in `attach`, before the pane's frames come (so it holds the view's whole
  /// history); each frame is recorded in the read thread's sink before the hop, and as fed after the view
  /// took it; the tap ends with the view. The agent names the file when its pane is watched, and the
  /// injector hands the tap to the runner.
  func testTheViewAndTheInjectorFeedTheTap() throws {
    let store = try Self.code(Self.store)
    let made = try XCTUnwrap(store.range(of: "_ = PtyTaps.shared.start(pane, columns: terminal.cols, rows: terminal.rows)"))
    let attached = try XCTUnwrap(store.range(of: "coordinator.attach(to: view, answeredThrough: firstReplays.take(pane.id))"))
    XCTAssertLessThan(made.lowerBound, attached.lowerBound, "the tap starts before the view attaches")
    let attach = try XCTUnwrap(store.range(of: "func attach(to view: TerminalView, answeredThrough: UInt64? = nil) {"))
    let body = String(store[attach.upperBound...])
    let start = try XCTUnwrap(body.range(of: "let tap = PtyTaps.shared.tap(for: pane.id)"))
    let focus = try XCTUnwrap(body.range(of: "pane.focus { frame in"))
    let out = try XCTUnwrap(body.range(of: "tap?.record(Self.tapped(frame))"))
    let hop = try XCTUnwrap(body.range(of: "DispatchQueue.main.async {"))
    let feed = try XCTUnwrap(body.range(of: "self?.feed(bytes, isAnswered: isAnswered)"))
    let fed = try XCTUnwrap(body.range(of: "tap?.record(Self.tappedFeed(frame.sequence))"))
    XCTAssertEqual(
      [start, focus, out, hop, feed, fed].map(\.lowerBound), [start, focus, out, hop, feed, fed].map(\.lowerBound).sorted())
    XCTAssertTrue(store.contains("PtyTaps.shared.end(pane)"))
    let service = try Self.code("App/Sources/Orchestration/Signals/AgentSignalsService.swift")
    XCTAssertTrue(service.contains("PtyTaps.shared.name(pane.id, agent: agent)"))
    let injector = try Self.code("App/Sources/Orchestration/Signals/PaneInjector.swift")
    XCTAssertTrue(injector.contains("runner.lookTap = PtyTaps.shared.tap(for: pane)"))
  }
}
