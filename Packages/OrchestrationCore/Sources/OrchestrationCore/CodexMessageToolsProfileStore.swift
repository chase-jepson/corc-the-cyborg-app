import Darwin
import Foundation
import OSLog

/// The one writer under a user's `CODEX_HOME` (invariant I5; `CodexProfileWriteScanTests` keeps it the only one). Writes
/// `CodexMessageToolsProfile`'s file, never over an existing path, and removes only Corc's own with no line of the
/// user's in it. It writes nothing unless a launch gets the tools or the owner clicks: with Codex automation off a launch
/// leaves every Codex folder as it found it and passes no `-p` (`prepareLaunch`).
///
/// The record of each write lives in Corc's data folder, never in `CODEX_HOME` (`CodexMessageToolsProfileStore+Record`). It
/// exists to tell "never written" from "the user took it away": after that, Corc doesn't write the file again until Add
/// the File Again.
///
/// Blocks on the disk, so call it off the main thread (a stale network mount must not stop the app). One lock per Codex
/// folder, so a stale one stalls only itself: each state is read and acted on whole, within this process. Another short
/// lock guards the record, and another the bookkeeping in memory; a folder's lock is taken before either.
public final class CodexMessageToolsProfileStore: @unchecked Sendable {
  private static let log = Logger(subsystem: "dev.commandos.app", category: "automation")
  /// How long a launch waits for the file's check and write (`AgentAutomationLaunchPlanner`). A launch that runs out of
  /// time uses today's `-c` form: the file can still appear, and the next launch uses it.
  public static let launchTimeout: TimeInterval = 2
  /// Corc's file is a few hundred bytes, and Codex adds little. A file past this isn't Corc's.
  static let maximumFileBytes = 1 << 20
  /// A temporary file of Corc's this old was left by a crash: nothing else still uses it.
  static let sweepAge: TimeInterval = 5 * 60

  /// The file operations a test can fail or interrupt.
  struct FileOperations: Sendable {
    /// `F_FULLFSYNC`, or `fsync` on a volume that can't do it (`hand-rolled-atomic-save-needs-fsync`).
    var flush: @Sendable (Int32) -> Bool = CodexMessageToolsProfileStore.flushToDisk
    /// Runs after the temporary file is whole and before it takes the name: a test's racing file goes here.
    var beforePlacing: @Sendable () -> Void = {}
    /// Writes the record's bytes; a test can make it fail, or write to the Codex file in its window.
    var writeRecord: @Sendable (Data, String) -> Bool = { CodexMessageToolsProfileStore.replaceRecord($0, $1) }
    /// Runs after Remove saved the record and before the file moves aside.
    var beforeAside: @Sendable () -> Void = {}
    /// Runs after the file moved aside: a save by Codex in this window lands at the empty name.
    var afterAside: @Sendable () -> Void = {}
    /// The time a temporary file's age is measured against.
    var now: @Sendable () -> Date = Date.init
  }

  let recordPath: String
  let operations: FileOperations
  let recordLock = NSLock()
  /// Guards `homeLocks` and `writeFailures`, and only them: never held across a disk call.
  private let memoryLock = NSLock()
  private var homeLocks: [String: NSLock] = [:]
  /// Each folder's last failed write, until a later success. In memory: it says why the file isn't there now.
  private var writeFailures: [String: String] = [:]

  /// `recordFile`: `AgentDataLayout.codexProfileRecordFile`, in Corc's data folder.
  public convenience init(recordFile: URL) {
    self.init(recordFile: recordFile, operations: FileOperations())
  }

  init(recordFile: URL, operations: FileOperations) {
    recordPath = recordFile.path
    self.operations = operations
  }

  // MARK: What Corc asks

  /// The state now, with the last failed write when the file isn't there because of it. Reads only.
  public func state(codexHome: String) -> CodexMessageToolsProfile {
    homeLock(codexHome).withLock {
      switch rawState(codexHome) {
      case .ours(let lines):
        noteWrite(failure: nil, codexHome: codexHome)
        return .ours(userLines: lines)
      case .notOurs:
        noteWrite(failure: nil, codexHome: codexHome)
        return .notOurs
      case .unwritable(let why): return .unwritable(why)
      case .notWritten: return lastWriteFailure(codexHome).map(CodexMessageToolsProfile.unwritable) ?? .notWritten
      case .removedByUser: return lastWriteFailure(codexHome).map(CodexMessageToolsProfile.unwritable) ?? .removedByUser
      }
    }
  }

  /// The launch's parts, with `codexProfile` set when it passes `-p` (the lane's D1, D4, A8), writing the file first if
  /// Corc never has. This is the ONE gate of a launch: only `parts.mcpServer` lets anything happen, and that is off with
  /// Codex automation off (`AutomationLaunchArguments.Parts.forLaunch`'s write gate), when a user's own `commandos` server
  /// may exist (B11), and through Codex's background server. `codexHome` is the account's, never a default.
  public func prepareLaunch(
    _ parts: AutomationLaunchArguments.Parts, codexHome: String?
  ) -> AutomationLaunchArguments.Parts {
    var prepared = parts
    prepared.codexProfile = false
    guard parts.mcpServer, let codexHome else { return prepared }
    prepared.codexProfile = homeLock(codexHome).withLock { ensureFile(codexHome) }.isOurs
    return prepared
  }

  /// Add the File Again: the owner's click, and only then does a removed file come back. It clears nothing over an
  /// existing path. With Codex automation off, and outside a Debug test-home run, it writes nothing (the lane's D1).
  public func addAgain(codexHome: String, codexWritesEnabled: Bool, testHome: String?) -> CodexMessageToolsProfile {
    homeLock(codexHome).withLock {
      let state = rawState(codexHome)
      guard CodexMessageToolsProfile.mayAddByHand(codexWritesEnabled: codexWritesEnabled, testHome: testHome) else {
        return state
      }
      switch state {
      case .removedByUser, .notWritten, .unwritable: return writeFile(codexHome)
      case .ours, .notOurs: return state
      }
    }
  }

  /// Remove Corc's Codex File: deletes only state `ours` with no line of the user's in it (owner ruling G2). Works with
  /// Codex automation off too: taking Corc's own file away never adds anything.
  ///
  /// The record goes first: a crash after it leaves a file that reads `ours` again, never a file Corc would write back. The
  /// record's save is a flush and a rename, so a Codex save can land after the first read: the file then moves aside to a
  /// name of Corc's own, where no name-based writer can reach it, and ITS bytes decide. Still Corc's alone: it goes. Anything
  /// else: it comes back, with `RENAME_EXCL`, and the record is put back. A save that lands while the file is aside lands
  /// at the empty name: that new file is never touched (`removeThroughAside`).
  public func remove(codexHome: String) -> CodexProfileRemoval {
    homeLock(codexHome).withLock {
      sweepLeftovers(codexHome)
      switch rawState(codexHome) {
      case .notOurs: return .notOurs
      case .notWritten, .removedByUser: return .nothingThere
      case .unwritable(let why): return .failed(why)
      case .ours(let lines) where !lines.isEmpty: return .refused(userLines: lines)
      case .ours: break
      }
      guard save(.removed, for: codexHome) else { return .failed(recordSaveProblem()) }
      operations.beforeAside()
      return removeThroughAside(codexHome)
    }
  }

  /// The set-aside files that hold anything but Corc's own bytes: never swept, so Settings names them.
  public func setAsideFiles(codexHome: String) -> [String] {
    homeLock(codexHome).withLock {
      Self.temporaryFiles(in: codexHome).filter { $0.kind == .aside && !Self.holdsNothingOfTheUsers($0.path) }.map(\.path)
    }
  }

  /// Why the launch's check of this folder ran out of time: the planner gave up waiting, and the row says so.
  public func noteLaunchTimeout(codexHome: String) {
    noteWrite(failure: "Corc's check of this folder took too long.", codexHome: codexHome)
  }

  // MARK: Under a folder's lock

  private func homeLock(_ codexHome: String) -> NSLock {
    memoryLock.withLock {
      if let lock = homeLocks[codexHome] { return lock }
      let lock = NSLock()
      homeLocks[codexHome] = lock
      return lock
    }
  }

  private func lastWriteFailure(_ codexHome: String) -> String? {
    memoryLock.withLock { writeFailures[codexHome] }
  }

  private func noteWrite(failure: String?, codexHome: String) {
    memoryLock.withLock { writeFailures[codexHome] = failure }
  }

  /// What the disk and the record say, with no memory of a failed write: what a launch and a click act on.
  private func rawState(_ codexHome: String) -> CodexMessageToolsProfile {
    state(codexHome, record: record(for: codexHome))
  }

  private func state(_ codexHome: String, record: CodexMessageToolsProfile.Record) -> CodexMessageToolsProfile {
    CodexMessageToolsProfile.state(
      disk: Self.readDisk(codexHome), record: record, recordProblem: record == .unreadable ? recordReadProblem() : nil)
  }

  /// Writes the file if Corc never has; a file already Corc's gets its record back.
  private func ensureFile(_ codexHome: String) -> CodexMessageToolsProfile {
    let current = record(for: codexHome)
    let state = state(codexHome, record: current)
    // A crash's leftovers go here too: with the file gone, no write and no Remove would ever come to take them.
    if state != .notWritten { sweepLeftovers(codexHome) }
    switch state {
    case .notWritten: return writeFile(codexHome)
    case .ours:
      noteWrite(failure: nil, codexHome: codexHome)
      // A crash, or a data folder that moved, can leave Corc's file with no record: keep the promise for later. A record
      // Corc can't read stays as it is: replacing it could forget that another Codex folder's file was taken away.
      if current == .neverWritten || current == .removed, !save(.written, for: codexHome) {
        Self.log.error("no record of Corc's Codex file: its data folder can't be written")
      }
      return state
    case .notOurs, .removedByUser, .unwritable: return state
    }
  }

  /// Creates the file, then its record. A record that can't be saved takes the new file away again: without the record,
  /// a later delete by the user would read as "never written". Only if it still holds nothing of the user's: a Codex save
  /// can land while the record fails, and then the file stays and decides. A failure stays in memory until a later success.
  private func writeFile(_ codexHome: String) -> CodexMessageToolsProfile {
    sweepLeftovers(codexHome)
    let path = CodexMessageToolsProfile.path(codexHome: codexHome)
    switch Self.create(path, contents: Data(CodexMessageToolsProfile.contents.utf8), operations: operations) {
    case .exists:
      // Something took the name first: whatever it is, it stays, and it decides.
      noteWrite(failure: nil, codexHome: codexHome)
      return CodexMessageToolsProfile.state(disk: Self.readDisk(codexHome), record: .neverWritten)
    case .failed(let why):
      Self.log.error("writing Corc's Codex file failed: \(why, privacy: .public)")
      noteWrite(failure: why, codexHome: codexHome)
      return .unwritable(why)
    case .created:
      guard save(.written, for: codexHome) else {
        let why = recordSaveProblem()
        Self.log.error("writing Corc's Codex file failed: \(why, privacy: .public)")
        noteWrite(failure: why, codexHome: codexHome)
        takeNewFileAway(codexHome)
        return Self.isPresent(path)
          ? CodexMessageToolsProfile.state(disk: Self.readDisk(codexHome), record: .neverWritten) : .unwritable(why)
      }
      noteWrite(failure: nil, codexHome: codexHome)
      return .ours(userLines: [])
    }
  }

  /// A file Corc just wrote, gone again by the way Remove takes one: aside first, where no save can reach it, then its
  /// bytes decide. A file with the user's lines comes back; if a new file took the name meanwhile, it stays aside, and
  /// Settings names it.
  private func takeNewFileAway(_ codexHome: String) {
    let path = CodexMessageToolsProfile.path(codexHome: codexHome)
    let aside = Self.asidePath(in: codexHome)
    guard renamex_np(path, aside, UInt32(RENAME_EXCL)) == 0 else { return }
    if Self.holdsNothingOfTheUsers(aside) {
      unlink(aside)
    } else {
      renamex_np(aside, path, UInt32(RENAME_EXCL))
    }
    Self.flushFolder(codexHome)
  }

  // MARK: Removing

  /// Moves the file aside and lets its bytes decide. A name is no shelter for a writer that holds the file open, but Codex
  /// reads, then writes a new file and renames it over the name (`write_atomically`), and that can only land at the path.
  private func removeThroughAside(_ codexHome: String) -> CodexProfileRemoval {
    let path = CodexMessageToolsProfile.path(codexHome: codexHome)
    let aside = Self.asidePath(in: codexHome)
    guard renamex_np(path, aside, UInt32(RENAME_EXCL)) == 0 else {
      let code = errno
      // Gone already: the record has it right.
      if code == ENOENT { return .removed }
      restoreRecord(codexHome)
      return .failed(Self.reason(code))
    }
    operations.afterAside()
    let disk = Self.readDisk(path: aside)
    if disk == .missing { return .removed }
    switch CodexMessageToolsProfile.state(disk: disk, record: .neverWritten) {
    case .ours(let lines) where lines.isEmpty:
      guard unlink(aside) == 0 else {
        let why = Self.reason(errno)
        Self.log.error("removing Corc's Codex file failed: \(why, privacy: .public)")
        return putBack(aside, codexHome: codexHome, outcome: .failed(why), lines: [])
      }
      Self.flushFolder(codexHome)
      return Self.isPresent(path) ? .removedAndNewFileAppeared : .removed
    case .ours(let lines):
      return putBack(aside, codexHome: codexHome, outcome: .refused(userLines: lines), lines: lines)
    case .notOurs, .notWritten, .removedByUser, .unwritable:
      return putBack(aside, codexHome: codexHome, outcome: .notOurs, lines: [])
    }
  }

  /// The aside file back at its name, never over a new file there; then the record back too. With a new file at the name
  /// both stay, and Corc says where the lines are. Any other failure says what happened, and where the file is now.
  private func putBack(
    _ aside: String, codexHome: String, outcome: CodexProfileRemoval, lines: [String]
  ) -> CodexProfileRemoval {
    let path = CodexMessageToolsProfile.path(codexHome: codexHome)
    let isBack = renamex_np(aside, path, UInt32(RENAME_EXCL)) == 0
    let code = errno
    restoreRecord(codexHome)
    guard isBack else {
      Self.log.error("Corc's Codex file stays aside: \(Self.reason(code), privacy: .public)")
      guard code == EEXIST else {
        return .failed("Corc moved the file to \(aside) and can't put it back: \(Self.reason(code))")
      }
      return .setAside(path: aside, userLines: lines)
    }
    Self.flushFolder(codexHome)
    return outcome
  }

  private func restoreRecord(_ codexHome: String) {
    if !save(.written, for: codexHome) { Self.log.error("no record of Corc's Codex file: its data folder can't be written") }
  }

  // MARK: Temporary files

  enum TemporaryKind: Sendable, Equatable {
    /// Being written (`create`): only Corc's bytes.
    case write
    /// Moved aside by Remove: its bytes decide whether it may go.
    case aside
  }

  private static var temporaryPrefix: String { ".\(CodexMessageToolsProfile.profileName)-" }
  private static let asideWord = "aside-"
  private static let temporarySuffix = ".tmp"

  private static func temporaryPath(in folder: String, name: String) -> String {
    (folder as NSString).appendingPathComponent(temporaryPrefix + name + temporarySuffix)
  }

  private static func asidePath(in codexHome: String) -> String {
    temporaryPath(in: codexHome, name: asideWord + UUID().uuidString)
  }

  /// Which of Corc's own temporary names `name` is, by the exact pattern; nil for anything else.
  static func temporaryKind(of name: String) -> TemporaryKind? {
    guard name.hasPrefix(temporaryPrefix), name.hasSuffix(temporarySuffix),
      name.count >= temporaryPrefix.count + temporarySuffix.count
    else { return nil }
    let middle = String(name.dropFirst(temporaryPrefix.count).dropLast(temporarySuffix.count))
    let isAside = middle.hasPrefix(asideWord)
    let word = isAside ? String(middle.dropFirst(asideWord.count)) : middle
    guard let uuid = UUID(uuidString: word), uuid.uuidString == word else { return nil }
    return isAside ? .aside : .write
  }

  private static func temporaryFiles(in codexHome: String) -> [(path: String, kind: TemporaryKind)] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: codexHome)) ?? []
    return names.compactMap { name in
      temporaryKind(of: name).map { ((codexHome as NSString).appendingPathComponent(name), $0) }
    }.sorted { $0.path < $1.path }
  }

  /// Whether the file at `path` reads as Corc's with no line of the user's: Corc's lines and Codex's bookkeeping only.
  private static func holdsNothingOfTheUsers(_ path: String) -> Bool {
    CodexMessageToolsProfile.state(disk: readDisk(path: path), record: .neverWritten) == .ours(userLines: [])
  }

  /// Takes away what a crash left: only Corc's exact temporary names, only regular files, with no link followed, only past
  /// `sweepAge`. A set-aside file holding anything but Corc's own bytes stays (`setAsideFiles` names it).
  private func sweepLeftovers(_ codexHome: String) {
    let now = operations.now().timeIntervalSince1970
    for (path, kind) in Self.temporaryFiles(in: codexHome) {
      var info = stat()
      guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { continue }
      let changed = max(Self.seconds(info.st_mtimespec), Self.seconds(info.st_ctimespec))
      guard now - changed >= Self.sweepAge else { continue }
      if kind == .aside, !Self.holdsNothingOfTheUsers(path) { continue }
      unlink(path)
    }
  }

  private static func seconds(_ time: timespec) -> TimeInterval {
    TimeInterval(time.tv_sec) + TimeInterval(time.tv_nsec) / 1_000_000_000
  }

  // MARK: Creating

  enum Created: Sendable, Equatable {
    case created
    case exists
    case failed(String)
  }

  /// A new 0600 temporary file beside `path`, with no link followed; the bytes, flushed; then `renamex_np` with
  /// `RENAME_EXCL`, which refuses anything at the name, a dangling link included (A8). The folder is flushed after. A
  /// failure leaves no temporary file behind. A volume with no `RENAME_EXCL` fails here: never a plain rename.
  static func create(_ path: String, contents: Data, operations: FileOperations = FileOperations()) -> Created {
    let folder = (path as NSString).deletingLastPathComponent
    let temporary = temporaryPath(in: folder, name: UUID().uuidString)
    let descriptor = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else { return .failed(reason(errno)) }
    var isPlaced = false
    defer { if !isPlaced { unlink(temporary) } }
    do {
      defer { close(descriptor) }
      // The umask can only narrow the mode: set it outright.
      guard fchmod(descriptor, 0o600) == 0 else { return .failed(reason(errno)) }
      guard writeAll(contents, to: descriptor) else { return .failed(reason(errno)) }
      guard operations.flush(descriptor) else { return .failed(reason(errno)) }
    }
    operations.beforePlacing()
    guard renamex_np(temporary, path, UInt32(RENAME_EXCL)) == 0 else {
      return errno == EEXIST ? .exists : .failed(reason(errno))
    }
    isPlaced = true
    flushFolder(folder)
    return .created
  }

  static func writeAll(_ data: Data, to descriptor: Int32) -> Bool {
    data.withUnsafeBytes { buffer in
      var done = 0
      while done < buffer.count {
        let written = write(descriptor, buffer.baseAddress! + done, buffer.count - done)
        if written < 0, errno == EINTR { continue }
        guard written > 0 else { return false }
        done += written
      }
      return true
    }
  }

  static func flushToDisk(_ descriptor: Int32) -> Bool {
    if fcntl(descriptor, F_FULLFSYNC) == 0 { return true }
    guard [ENOTSUP, EOPNOTSUPP, EINVAL, ENOTTY].contains(errno) else { return false }
    return fsync(descriptor) == 0
  }

  static func flushFolder(_ folder: String) {
    let descriptor = open(folder, O_RDONLY | O_CLOEXEC)
    guard descriptor >= 0 else { return }
    _ = fsync(descriptor)
    close(descriptor)
  }

  private static func reason(_ code: Int32) -> String {
    String(cString: strerror(code)) + "."
  }

  // MARK: Reading the file

  /// What is at the file's path in `codexHome`, with no link followed.
  static func readDisk(_ codexHome: String) -> CodexMessageToolsProfile.Disk {
    readDisk(path: CodexMessageToolsProfile.path(codexHome: codexHome))
  }

  static func readDisk(path: String) -> CodexMessageToolsProfile.Disk {
    var info = stat()
    guard lstat(path, &info) == 0 else {
      return errno == ENOENT || errno == ENOTDIR ? .missing : .unreadable(reason(errno))
    }
    guard info.st_mode & S_IFMT == S_IFREG else { return .other }
    return readRegularFile(path).map(CodexMessageToolsProfile.Disk.file) ?? .other
  }

  private static func readRegularFile(_ path: String) -> Data? {
    let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard descriptor >= 0 else { return nil }
    defer { close(descriptor) }
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= maximumFileBytes else {
      return nil
    }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 16 * 1024)
    while data.count <= maximumFileBytes {
      let count = read(descriptor, &buffer, buffer.count)
      if count < 0, errno == EINTR { continue }
      guard count >= 0 else { return nil }
      if count == 0 { return data }
      data.append(contentsOf: buffer[..<count])
    }
    return nil
  }

  /// Anything at `path`, a link included: a check that fails for another reason counts as there.
  static func isPresent(_ path: String) -> Bool {
    var info = stat()
    return lstat(path, &info) == 0 || (errno != ENOENT && errno != ENOTDIR)
  }

  /// Whether the file at `path` is Corc's by its bytes, read with no link followed: B11's question (A8). A link to a
  /// file of the same bytes is not Corc's.
  public static func isOurs(fileAt path: String) -> Bool {
    guard case .file(let data) = readDisk(path: path) else { return false }
    return CodexMessageToolsProfile.state(disk: .file(data), record: .neverWritten).isOurs
  }
}
