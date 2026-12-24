import Darwin
import Foundation
import XCTest
@testable import CommandOSShell

/// RN2 #10: the rehearsal of the rename's first start, through the App's own launch-path code (the flags read
/// as the App reads them, `DataFolderLaunchPlan.debug`, `DataFolderLaunch.resolve`, then `switchThemeOnce`) with
/// `--corc-migration-root` on a fake Application Support folder and `--corc-defaults-suite` on a suite of the
/// test's own. The tree mirrors the data folder of plan §3.3. Never this Mac's folder or defaults.
final class DataFolderRehearsalTests: XCTestCase {
  private var support: FakeApplicationSupport!
  /// Stands in for this Mac's Application Support folder: it must stay empty.
  private var thisMac: URL!
  private var suitePath: String!

  override func setUpWithError() throws {
    support = try FakeApplicationSupport()
    thisMac = support.base.appendingPathComponent("this-mac/Application Support", isDirectory: true)
    try FileManager.default.createDirectory(at: thisMac, withIntermediateDirectories: true)
    let prefs = support.base.appendingPathComponent("prefs", isDirectory: true)
    try FileManager.default.createDirectory(at: prefs, withIntermediateDirectories: true)
    suitePath = prefs.appendingPathComponent("rehearsal").path
  }

  override func tearDown() {
    UserDefaults(suiteName: suitePath)?.removePersistentDomain(forName: suitePath)
    support.remove()
  }

  /// The launch arguments of the rehearsal's Debug copy.
  private var arguments: [String] {
    [
      "/private/tmp/rn2/Corc the Cyborg.app/Contents/MacOS/Corc the Cyborg", "-ApplePersistenceIgnoreState", "YES",
      DataFolderRehearsalFlags.migrationRoot, support.root.path, DataFolderRehearsalFlags.defaultsSuite, suitePath,
    ]
  }

  /// One start of the rehearsal's app: the plan from the flags, the move, the theme switch.
  private func start(
    defaults: UserDefaults, otherAppRunning: Bool = false
  ) throws -> (outcome: DataFolderOutcome, slot: DataFolderSlot, theme: DataFolderThemeStep) {
    let root = try DataFolderRehearsalFlags.migrationRoot(in: arguments).get()
    let suite = try DataFolderRehearsalFlags.defaultsSuite(in: arguments).get()
    XCTAssertEqual(suite, suitePath)
    let plan = try DataFolderLaunchPlan.debug(
      thisMac: thisMac, isSnapshot: false, override: try CommandOSDataFolder.override(in: arguments).get(),
      migrationRoot: root, hasOwnDefaults: suite != nil
    ).get()
    let (outcome, slot) = support.launch(plan, otherAppRunning: otherAppRunning)
    // The App's decide, less the settings store (SettingsCore): TH1's ThemeSwitchOnce sets Corc on `false`.
    let theme = DataFolderLaunch.switchThemeOnce(plan, outcome: outcome) { themeSwitched in
      guard !themeSwitched else { return false }
      defaults.set("corc", forKey: Self.themeKey)
      return true
    }
    return (outcome, slot, theme)
  }

  private static let themeKey = "commandos.settings.general.appTheme"

  /// ⟲ The first start moves the whole tree, byte for byte with its modes, leaves the relative link, writes the
  /// record and switches the theme in the rehearsal's suite once; later starts change nothing; a start while
  /// another copy runs moves nothing. This Mac's stand-in folder is never touched.
  func testTheRehearsalMovesTheTreeOnceAndSwitchesTheThemeOnce() throws {
    try RehearsalTree.make(at: support.old)
    let before = try TreeHash(support.old)
    XCTAssertGreaterThan(before.lines.count, 30, "the tree is too small to stand for §3.3")
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suitePath))
    defaults.set("claudeDark", forKey: Self.themeKey)

    // Another copy is open: nothing moves, nothing switches.
    let blocked = try start(defaults: defaults, otherAppRunning: true)
    XCTAssertEqual(blocked.outcome.row, .deferred(.otherAppRunning))
    XCTAssertEqual(blocked.slot.url, support.old)
    XCTAssertEqual(blocked.theme, .noRecord)
    XCTAssertEqual(try TreeHash(support.old), before)
    XCTAssertEqual(support.entry(support.new), .absent)
    XCTAssertEqual(defaults.string(forKey: Self.themeKey), "claudeDark")

    // The first start with no other copy: the move.
    let first = try start(defaults: defaults)
    XCTAssertEqual(first.outcome.row, .migrate)
    XCTAssertEqual(first.outcome.warnings, [])
    XCTAssertEqual(first.slot.url, support.new)
    XCTAssertEqual(try TreeHash(support.new, excluding: [DataFolderMigrationRecord.folderName]), before)
    XCTAssertEqual(support.entry(support.old), .link(target: CommandOSDataFolder.renamedFolderName))
    XCTAssertEqual(
      try Data(contentsOf: support.old.appendingPathComponent("agent-sessions.json")),
      try Data(contentsOf: support.new.appendingPathComponent("agent-sessions.json")), "the link does not resolve")
    XCTAssertEqual(first.theme, .switched)
    XCTAssertEqual(defaults.string(forKey: Self.themeKey), "corc")
    let record = try XCTUnwrap(DataFolderMigrationRecord.read(inDataFolder: support.new))
    XCTAssertEqual(record.from, support.old.path)
    XCTAssertEqual(record.to, support.new.path)
    XCTAssertEqual(record.appCommit, "abc1234")
    XCTAssertTrue(record.themeSwitched)

    // Chase picks another theme; the next starts keep it and change nothing on disk.
    defaults.set("system", forKey: Self.themeKey)
    let moved = try TreeHash(support.new)
    for _ in 0..<2 {
      let later = try start(defaults: defaults)
      XCTAssertEqual(later.outcome.row, .alreadyMoved)
      XCTAssertEqual(later.slot.url, support.new)
      XCTAssertEqual(later.theme, .alreadySwitched)
      XCTAssertEqual(defaults.string(forKey: Self.themeKey), "system")
      XCTAssertEqual(try TreeHash(support.new), moved)
      XCTAssertEqual(support.entry(support.old), .link(target: CommandOSDataFolder.renamedFolderName))
    }
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: thisMac.path), [])
  }
}

/// A data folder as plan §3.3 lists it: an agent's journal, signals, handoffs (a kickoff naming an absolute
/// path) and replies; a project's message ledger; `run/` with the lock and a live socket file; playbook state,
/// the scheduler lock, a ledger and a run; the usage probes' empty folder; saved sessions; a Debug PTY tap.
/// Folders 0700, files 0600, as the app makes them.
enum RehearsalTree {
  static func make(at folder: URL) throws {
    try DataFolderFixture.make(at: folder, marker: "rehearsal")
    let agent = "agents/6c1f0e2a-77b4-4d0c-9a51-3f2b8d9e4c10"
    let files: [(String, String)] = [
      ("\(agent)/journal/lineage.log", "{\"generation\":1,\"current\":true}\n{\"generation\":2,\"rotation\":\"done\"}\n"),
      ("\(agent)/signals.jsonl", "{\"turn\":\"end\",\"context\":61}\n"),
      ("\(agent)/signals.1.jsonl", "{\"turn\":\"start\"}\n"),
      ("\(agent)/handoffs/2-20261008-141503-120.md", "# Handoff\nNext: run the tests.\n"),
      ("\(agent)/handoffs/2-20261008-141503-120-kickoff.md", "Read this file first: /private/tmp/rn2/handoff.md\n"),
      ("\(agent)/agent.lock", ""),
      ("messages/1a2b3c4d5e6f7a8b/ledger.log", "{\"id\":\"7F3A91C2D04B6E18\",\"state\":\"delivered\"}\n"),
      ("playbooks/scheduler.lock", ""),
      ("playbooks/held-runs.json", "{\"held\":[]}"),
      ("playbooks/repo-9f8e7d6c/security-audit/ledger.json", "{\"findings\":[{\"id\":\"F-1\"}]}"),
      ("playbooks/repo-9f8e7d6c/security-audit/runs/1028-0800-a1b2/run.json", "{\"outcome\":\"ok\"}"),
      ("playbooks/repo-9f8e7d6c/security-audit/runs/1028-0800-a1b2/report.md", "# Report\n"),
      ("debug/pty-tap/6c1f0e2a-2.tap", String(repeating: "\u{1B}[0m prompt ", count: 64)),
    ]
    for (path, text) in files {
      let file = folder.appendingPathComponent(path)
      try makeFolders(under: folder, to: file.deletingLastPathComponent())
      try Data(text.utf8).write(to: file)
      guard chmod(file.path, 0o600) == 0 else { throw POSIXError(.EPERM) }
    }
    try makeFolders(under: folder, to: folder.appendingPathComponent("\(agent)/replies"))
    try bindSocket(at: folder.appendingPathComponent("run/agent.sock"))
  }

  private static func makeFolders(under base: URL, to folder: URL) throws {
    var path = base
    for component in folder.path.dropFirst(base.path.count).split(separator: "/") {
      path = path.appendingPathComponent(String(component), isDirectory: true)
      try DataFolderFixture.makeFolder(path)
    }
  }

  /// A socket file, as a crash leaves `run/agent.sock`: bound, then closed.
  private static func bindSocket(at file: URL) throws {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw POSIXError(.EIO) }
    defer { close(fd) }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let path = Array(file.path.utf8)
    guard path.count < MemoryLayout.size(ofValue: address.sun_path) else { throw POSIXError(.ENAMETOOLONG) }
    withUnsafeMutableBytes(of: &address.sun_path) { bytes in
      bytes.copyBytes(from: path)
    }
    let bound = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    guard bound == 0 else { throw POSIXError(.EADDRINUSE) }
  }
}
