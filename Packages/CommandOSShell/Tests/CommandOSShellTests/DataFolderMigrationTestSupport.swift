import CryptoKit
import Darwin
import Foundation
import XCTest
@testable import CommandOSShell

/// A fake Application Support folder under /private/tmp. Every data-folder test runs here: nothing reads,
/// locks, renames, links or makes anything under the real `~/Library/Application Support`.
final class FakeApplicationSupport {
  let base: URL
  /// The fake Application Support folder (with its space, like the real one).
  let root: URL

  init() throws {
    base = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
      .appendingPathComponent("r1-data-folder-\(UUID().uuidString.prefix(8))", isDirectory: true)
    root = base.appendingPathComponent("Application Support", isDirectory: true)
    try FileManager.default.createDirectory(at: Self.checked(root), withIntermediateDirectories: true)
  }

  /// Stops the test run unless `root` is a fake folder of this kind: the one gate every migration and slot a
  /// test makes goes through (the source scan forbids making one anywhere else).
  static func checked(_ root: URL) -> URL {
    precondition(isFakeRoot(root), "a data-folder test left /private/tmp: \(root.path)")
    return root
  }

  /// `root`, with every link resolved, is inside a fake folder (review-r1 LOW-3): a link under one cannot lead
  /// a test out. `realpath`, not `resolvingSymlinksInPath()`: that drops `/private` from paths that exist.
  static func isFakeRoot(_ root: URL) -> Bool {
    guard !root.path.split(separator: "/").contains(".."), let real = resolved(root.path) else { return false }
    return real.hasPrefix("/private/tmp/r1-data-folder-")
  }

  /// `path` with its longest existing part resolved by `realpath` and the rest (not made yet) kept as written.
  private static func resolved(_ path: String) -> String? {
    var existing = path
    var rest: [String] = []
    while existing != "/", !existing.isEmpty {
      if let real = realpath(existing, nil) {
        defer { free(real) }
        return ([String(cString: real)] + rest.reversed()).joined(separator: "/")
      }
      rest.append((existing as NSString).lastPathComponent)
      existing = (existing as NSString).deletingLastPathComponent
    }
    return nil
  }

  var old: URL { CommandOSDataFolder.url(inApplicationSupport: root) }
  var new: URL { CommandOSDataFolder.renamedURL(inApplicationSupport: root) }

  func entry(_ url: URL) -> DataFolderEntry { LiveDataFolderFileSystem().entry(at: url.path) }

  /// A migration on `root` (this fake folder unless a test names another one under `base`).
  func migration(
    _ kind: DataFolderLaunchKind = .migrating, root: URL? = nil, otherAppRunning: Bool = false,
    fileSystem: any DataFolderFileSystem = LiveDataFolderFileSystem(), now: @escaping @Sendable () -> Date = { fixedTime }
  ) -> DataFolderMigration {
    DataFolderMigration(
      applicationSupport: Self.checked(root ?? self.root), kind: kind, otherAppRunning: otherAppRunning,
      appCommit: "abc1234", fileSystem: fileSystem, now: now)
  }

  /// This fake folder's data-folder slot: `CommandOSDataFolder.url`'s code, on a folder of the test's own.
  func slot() -> DataFolderSlot {
    DataFolderSlot(applicationSupport: Self.checked(root), fileSystem: LiveDataFolderFileSystem())
  }

  /// The App's launch path (`DataFolderLaunch.resolve`) for `plan`, whose folder must be a fake one, installing
  /// into `slot` (a slot of this fake folder by default).
  func launch(
    _ plan: DataFolderLaunchPlan, into slot: DataFolderSlot? = nil, otherAppRunning: Bool = false,
    fileSystem: any DataFolderFileSystem = LiveDataFolderFileSystem()
  ) -> (outcome: DataFolderOutcome, slot: DataFolderSlot) {
    _ = Self.checked(plan.applicationSupport)
    let slot = slot ?? self.slot()
    let outcome = DataFolderLaunch.resolve(
      plan, otherAppRunning: otherAppRunning, appCommit: "abc1234", install: { slot.install($0) },
      fileSystem: fileSystem, now: { fixedTime })
    return (outcome, slot)
  }

  func remove() {
    try? FileManager.default.removeItem(at: base)
  }
}

/// A whole second, so the record's ISO 8601 time reads back equal.
let fixedTime = Date(timeIntervalSince1970: 1_793_000_000)

/// Data folders as §3.3 has them: agents, messages, run (with the lock file), playbooks, usage-probe, saved
/// sessions, debug taps, handoffs, an empty folder and a relative link inside. Folders 0700, files 0600.
enum DataFolderFixture {
  /// How many entries `make` writes under the folder (folders, files and the link).
  static let entryCount = 25

  static func make(at folder: URL, marker: String) throws {
    try makeFolder(folder)
    let files: [(String, Data)] = [
      ("agent-sessions.json", Data(#"{"schema":5,"sessions":["\#(marker)"]}"#.utf8)),
      ("agents/a1b2c3/journal.jsonl", Data("{\"turn\":1,\"marker\":\"\(marker)\"}\n".utf8)),
      ("agents/a1b2c3/agent.lock", Data()),
      ("messages/0123456789abcdef/ledger.jsonl", Data("{\"id\":\"m1\",\"from\":\"\(marker)\"}\n".utf8)),
      ("messages/0123456789abcdef/ledger.lock", Data()),
      ("run/agent.lock", Data()),
      ("playbooks/state.json", Data(#"{"playbooks":[],"marker":"\#(marker)"}"#.utf8)),
      ("playbooks/repo-1234abcd/nightly/runs/r1/run.json", Data(#"{"run":"r1"}"#.utf8)),
      ("debug/pty-tap/a1b2c3-1.tap", Data((0..<4_096).map { UInt8(truncatingIfNeeded: $0 * 7) })),
      ("handoffs/a1b2c3-kickoff.md", Data("Read this file first: /private/tmp/handoffs/\(marker).md\n".utf8)),
    ]
    for (path, data) in files {
      let file = folder.appendingPathComponent(path)
      try makeFolders(from: folder, to: file.deletingLastPathComponent())
      try data.write(to: file)
      guard chmod(file.path, 0o600) == 0 else { throw POSIXError(.EPERM) }
    }
    try makeFolder(folder.appendingPathComponent("usage-probe"))
    guard symlink("a1b2c3-kickoff.md", folder.appendingPathComponent("handoffs/latest").path) == 0 else {
      throw POSIXError(.EEXIST)
    }
  }

  static func makeFolder(_ folder: URL) throws {
    if mkdir(folder.path, 0o700) != 0, errno != EEXIST { throw POSIXError(.EIO) }
    guard chmod(folder.path, 0o700) == 0 else { throw POSIXError(.EPERM) }
  }

  private static func makeFolders(from base: URL, to folder: URL) throws {
    let below = folder.path.dropFirst(base.path.count).split(separator: "/")
    var path = base
    for component in below {
      path = path.appendingPathComponent(String(component), isDirectory: true)
      try makeFolder(path)
    }
  }
}

/// Every entry under a real folder by `lstat` — path, kind, mode, and its bytes' hash or its link target —
/// in path order. Two equal trees hold the same bytes in the same places.
struct TreeHash: Equatable, CustomStringConvertible {
  let lines: [String]

  /// `excluding`: top-level names to leave out (the record's `migration` folder).
  init(_ folder: URL, excluding: Set<String> = []) throws {
    var info = stat()
    guard lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
      throw POSIXError(.ENOTDIR)
    }
    var lines = ["./ dir \(String(info.st_mode & 0o7777, radix: 8))"]
    try Self.walk(folder, relative: "", excluding: excluding, into: &lines)
    self.lines = lines
  }

  var digest: String {
    SHA256.hash(data: Data(lines.joined(separator: "\n").utf8)).map { String(format: "%02x", $0) }.joined()
  }

  var description: String { "\(lines.count) entries, \(digest.prefix(12))" }

  private static func walk(_ folder: URL, relative: String, excluding: Set<String>, into lines: inout [String]) throws {
    let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    for name in names where !(relative.isEmpty && excluding.contains(name)) {
      let url = folder.appendingPathComponent(name)
      let path = relative + name
      var info = stat()
      guard lstat(url.path, &info) == 0 else { throw POSIXError(.EIO) }
      let mode = String(info.st_mode & 0o7777, radix: 8)
      switch info.st_mode & S_IFMT {
      case S_IFDIR:
        lines.append("\(path)/ dir \(mode)")
        try walk(url, relative: path + "/", excluding: [], into: &lines)
      case S_IFLNK:
        lines.append("\(path) link -> \(try FileManager.default.destinationOfSymbolicLink(atPath: url.path))")
      case S_IFREG:
        let bytes = try Data(contentsOf: url)
        let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        lines.append("\(path) file \(mode) \(bytes.count) \(hash)")
      default:
        lines.append("\(path) other \(mode)")
      }
    }
  }
}

/// The real file system with faults put in by name (plan R1 #4), and a log of every call.
///
/// `failing`: that call fails with the code and changes nothing. `crash(before:)` / `crash(after:)`: the
/// process "dies" there — from that call on (or after it ran), nothing reaches the disk, as after a real
/// crash. A test then runs a fresh migration on the real file system: the next launch. `failingAfter`: the
/// FIRST such call runs for real, then reports the code (a write whose trailing flush failed). `before` and `after`:
/// a hook that runs just before (or after) the FIRST call of that kind — another process acting in a gap.
final class FaultyDataFolderFileSystem: DataFolderFileSystem, @unchecked Sendable {
  enum Call: Equatable, Sendable {
    case entry
    case tryLock
    case rename
    case flush
    case link
    case writeFile
    case readFile
    case removeFile
    case removeFolder
  }

  typealias Hook = @Sendable () -> Void

  enum Crash: Equatable {
    case before(Call)
    case after(Call)
  }

  private let live = LiveDataFolderFileSystem()
  private let lock = NSLock()
  private let failures: [Call: Int32]
  private var failuresAfter: [Call: Int32]
  private let crash: Crash?
  private var beforeHooks: [Call: Hook]
  private var afterHooks: [Call: Hook]
  private var log: [Call] = []
  private var hasCrashed = false

  init(
    failing failures: [Call: Int32] = [:], failingAfter: [Call: Int32] = [:], crash: Crash? = nil,
    before: [Call: Hook] = [:], after: [Call: Hook] = [:]
  ) {
    self.failures = failures
    failuresAfter = failingAfter
    self.crash = crash
    beforeHooks = before
    afterHooks = after
  }

  var calls: [Call] { lock.withLock { log } }
  var crashed: Bool { lock.withLock { hasCrashed } }

  /// nil: run the real call (after its `before` hook). Otherwise the code it fails with, having changed nothing.
  private func fault(_ call: Call) -> Int32? {
    let (code, hook) = lock.withLock { () -> (Int32?, Hook?) in
      log.append(call)
      if hasCrashed { return (EIO, nil) }
      if crash == .before(call) {
        hasCrashed = true
        return (EIO, nil)
      }
      if let code = failures[call] { return (code, nil) }
      return (nil, beforeHooks.removeValue(forKey: call))
    }
    hook?()
    return code
  }

  /// After a real call: its `after` hook; a crash right after it stops everything that follows.
  private func ran(_ call: Call) {
    let hook = lock.withLock { () -> Hook? in
      if crash == .after(call) { hasCrashed = true }
      return afterHooks.removeValue(forKey: call)
    }
    hook?()
  }

  /// After a real call that changed the disk: the code it reports anyway, once.
  private func failedAfter(_ call: Call) throws(DataFolderIOError) {
    if let code = lock.withLock({ failuresAfter.removeValue(forKey: call) }) { throw DataFolderIOError(code: code) }
  }

  func entry(at path: String) -> DataFolderEntry {
    if let code = fault(.entry) { return .unreadable(code: code) }
    defer { ran(.entry) }
    return live.entry(at: path)
  }

  func tryLock(_ lockFile: String) -> DataFolderLockAttempt {
    if let code = fault(.tryLock) { return .failed(code: code) }
    defer { ran(.tryLock) }
    return live.tryLock(lockFile)
  }

  func renameExclusive(from: String, to: String) throws(DataFolderIOError) {
    if let code = fault(.rename) { throw DataFolderIOError(code: code) }
    defer { ran(.rename) }
    try live.renameExclusive(from: from, to: to)
  }

  func flushFolder(_ folder: String) throws(DataFolderIOError) {
    if let code = fault(.flush) { throw DataFolderIOError(code: code) }
    defer { ran(.flush) }
    try live.flushFolder(folder)
  }

  func makeLink(at path: String, target: String) throws(DataFolderIOError) {
    if let code = fault(.link) { throw DataFolderIOError(code: code) }
    defer { ran(.link) }
    try live.makeLink(at: path, target: target)
  }

  func writeFile(_ data: Data, named name: String, inFolder folder: String) throws(DataFolderIOError) {
    if let code = fault(.writeFile) { throw DataFolderIOError(code: code) }
    defer { ran(.writeFile) }
    try live.writeFile(data, named: name, inFolder: folder)
    try failedAfter(.writeFile)
  }

  func readFile(at path: String) throws(DataFolderIOError) -> Data? {
    if let code = fault(.readFile) { throw DataFolderIOError(code: code) }
    defer { ran(.readFile) }
    return try live.readFile(at: path)
  }

  func removeFile(at path: String) throws(DataFolderIOError) {
    if let code = fault(.removeFile) { throw DataFolderIOError(code: code) }
    defer { ran(.removeFile) }
    try live.removeFile(at: path)
  }

  func removeEmptyFolder(at path: String) throws(DataFolderIOError) {
    if let code = fault(.removeFolder) { throw DataFolderIOError(code: code) }
    defer { ran(.removeFolder) }
    try live.removeEmptyFolder(at: path)
  }
}

/// Another process that holds a lock file's `flock`, as a running app holds `run/agent.lock`. It writes
/// its ready marker only AFTER the lock is taken; it ends itself after `lifetime` seconds, and `stop`
/// kills and reaps it.
final class LockHolder {
  static let script = """
    use Fcntl qw(:flock);
    my ($lock, $ready, $life) = @ARGV;
    alarm $life;
    open(my $held, "<", $lock) or exit 2;
    flock($held, LOCK_EX | LOCK_NB) or exit 3;
    open(my $marker, ">", $ready) or exit 4;
    close($marker);
    sleep $life;
    """

  let pid: pid_t
  private let readyMarker: URL
  private var isStopped = false

  init(holding lockFile: URL, readyMarker: URL, lifetime: Int = 60) throws {
    self.readyMarker = readyMarker
    let command = ["/usr/bin/perl", "-e", Self.script, lockFile.path, readyMarker.path, String(lifetime)]
    let argv: [UnsafeMutablePointer<CChar>?] = command.map { strdup($0) } + [nil]
    defer { argv.forEach { free($0) } }
    var pid: pid_t = 0
    let spawned = posix_spawn(&pid, command[0], nil, nil, argv, nil)
    guard spawned == 0 else { throw POSIXError(POSIXErrorCode(rawValue: spawned) ?? .EIO) }
    self.pid = pid
  }

  deinit { stop() }

  /// Waits, bounded, for the ready marker. False when it never came or the holder ended first.
  func waitUntilHolding(within seconds: TimeInterval = 20) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
      if FileManager.default.fileExists(atPath: readyMarker.path) { return true }
      var status: Int32 = 0
      if waitpid(pid, &status, WNOHANG) == pid {
        isStopped = true
        return false
      }
      usleep(50_000)
    }
    return false
  }

  func stop() {
    guard !isStopped else { return }
    isStopped = true
    kill(pid, SIGKILL)
    var status: Int32 = 0
    while waitpid(pid, &status, 0) == -1, errno == EINTR {}
  }
}

/// Runs `migration` on a thread of its own and waits at most `seconds`: nil when it did not return.
func runBounded(_ migration: DataFolderMigration, within seconds: TimeInterval) -> DataFolderOutcome? {
  let box = OutcomeBox()
  let done = DispatchSemaphore(value: 0)
  Thread.detachNewThread {
    box.set(migration.run())
    done.signal()
  }
  guard done.wait(timeout: .now() + seconds) == .success else { return nil }
  return box.value
}

/// What a hook saw: 0 for success, else the `errno`.
final class OutcomeCode: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: Int32?

  var value: Int32? { lock.withLock { stored } }
  func set(_ code: Int32) { lock.withLock { stored = code } }
}

final class OutcomeBox: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: DataFolderOutcome?

  var value: DataFolderOutcome? { lock.withLock { stored } }
  func set(_ outcome: DataFolderOutcome) { lock.withLock { stored = outcome } }
}

/// Whether this process can take `file`'s `flock` now, without waiting (it is released again at once).
func canTakeLock(_ file: URL) -> Bool {
  let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
  guard descriptor >= 0 else { return false }
  defer { close(descriptor) }
  guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { return false }
  flock(descriptor, LOCK_UN)
  return true
}

/// A clock that moves one second on each read, so a second write of the record shows.
final class SteppingClock: @unchecked Sendable {
  private let lock = NSLock()
  private var next = fixedTime

  func now() -> Date {
    lock.withLock {
      defer { next = next.addingTimeInterval(1) }
      return next
    }
  }
}
