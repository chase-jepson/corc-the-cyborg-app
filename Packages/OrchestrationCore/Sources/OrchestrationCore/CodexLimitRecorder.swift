import AgentSignalsCore
import Foundation
import OSLog

/// What one Codex pane showed at a limit (CX5, D5, Chase's CT-259), and where Codex's log for it is.
public struct CodexLimitCapture: Sendable {
  public struct Look: Sendable {
    public let name: String
    public let at: Date
    /// Nil: the pane has no view.
    public let screen: PaneScreen?

    public init(name: String, at: Date, screen: PaneScreen?) {
      self.name = name
      self.at = at
      self.screen = screen
    }
  }

  /// Why this file was saved. Its name says so, so the sweep tells them apart without reading them (F4).
  public enum Kind: String, Sendable, Equatable {
    /// A usage limit the CLI reported: how Corc learns the real screen.
    case usageLimit = "usage"
    /// A failed turn whose word names a limit and isn't read as a usage limit: a rate limit, a renamed word.
    case otherFailure = "other"
    /// Actual child exit while its identified limit turn remained open. Lines only; no screen look.
    case unresolvedExit = "unresolved"
  }

  public let kind: Kind
  public let at: Date
  public let cliVersion: String?
  public let looks: [Look]
  /// The rollout the pane follows. Legacy captures without a typed source read its end only.
  public let rolloutPath: String?
  /// The file length at the natural report. A queued save must not take later turns' lines.
  public let rolloutByteLimit: UInt64?
  /// The typed source record and its already allowlisted diagnostics. Older
  /// capture producers may omit it; the live service supplies it with a rollout signal.
  public let rolloutSource: JSONLSourceBoundary?
  /// N3's already consumed lines. A save never reopens a rollout after exit.
  public let frozenLimitLines: [String]?

  public init(kind: Kind, at: Date, cliVersion: String?, looks: [Look], rolloutPath: String?,
    rolloutByteLimit: UInt64? = nil, rolloutSource: JSONLSourceBoundary? = nil,
    frozenLimitLines: [String]? = nil) {
    self.kind = kind
    self.at = at
    self.cliVersion = cliVersion
    self.looks = looks
    self.rolloutPath = rolloutPath
    self.rolloutByteLimit = rolloutByteLimit
    self.rolloutSource = rolloutSource
    self.frozenLimitLines = frozenLimitLines
  }

  public func withoutRows() -> CodexLimitCapture {
    CodexLimitCapture(kind: kind, at: at, cliVersion: cliVersion,
      looks: looks.map { Look(name: $0.name, at: $0.at, screen: nil) },
      rolloutPath: rolloutPath, rolloutByteLimit: rolloutByteLimit, rolloutSource: rolloutSource,
      frozenLimitLines: frozenLimitLines)
  }
}

/// The recorder's file, as text (CX5, D5): a normal capture has pane rows and filtered limit lines;
/// an unresolved actual process exit has only lines frozen while that turn was still identified.
/// Screen rows keep the `cx*-0164-*-screens.txt` fixture shape (D4).
public enum CodexLimitRecording {
  /// How much one file holds at most.
  static let maxRows = 200
  static let maxRowCharacters = 1_000
  static let maxLimitLines = 12
  static let maxLineBytes = 16 * 1024
  static let maxFileBytes = 512 * 1024
  /// How much of the end of Codex's log is looked at.
  static let logTailBytes: UInt64 = 512 * 1024

  /// A legacy length helper for direct callers. Live captures use the source
  /// record's own identity and end offset instead of a later file stat.
  public static func rolloutLength(at path: String?) -> UInt64 {
    guard let path, let attributes = try? FileManager.default.attributesOfItem(atPath: path),
      let size = attributes[.size] as? NSNumber else { return 0 }
    return size.uint64Value
  }

  private static let timeFormat = Date.ISO8601FormatStyle()

  public static func text(_ capture: CodexLimitCapture, limitLines: [String], logProblem: String? = nil) -> String {
    if capture.kind == .unresolvedExit {
      let out = [
        "# Corc saved this when the child process exited with a reported limit turn still unresolved. This is lines only, not an end-screen look.",
        "# It stays on this Mac. Corc sent it nowhere and deletes it after 30 days.",
        "# At: \(capture.at.formatted(timeFormat))  Codex: \(capture.cliVersion ?? "unknown")",
        "----- filtered limit lines already read from that turn",
      ] + limitLines
      return bounded(out.joined(separator: "\n") + "\n")
    }
    let when = capture.kind == .usageLimit ? "a Codex session reported a usage limit" : "a Codex turn failed with an error that names a limit"
    var out = [
      "# Corc saved this when \(when). It stays on this Mac. Corc sent it nowhere and deletes it after 30 days.",
      "# It holds what the session's pane showed at that moment, and the limit lines of Codex's log.",
      "# At: \(capture.at.formatted(timeFormat))  Codex: \(capture.cliVersion ?? "unknown")",
    ]
    for look in capture.looks { out += lines(look) }
    out.append("----- limit lines of Codex's log")
    if let logProblem { out.append("# Corc couldn't read Codex's log: \(logProblem)") }
    out += limitLines
    let text = out.joined(separator: "\n") + "\n"
    return bounded(text)
  }

  private static func lines(_ look: CodexLimitCapture.Look) -> [String] {
    var out = ["", "===== \(look.name): \(look.at.formatted(timeFormat))"]
    guard let screen = look.screen else { return out + ["# This session has no view in Corc, so there are no rows."] }
    let rows = screen.rows.prefix(maxRows).map { String($0.prefix(maxRowCharacters)) }
    out += rows.enumerated().map { String(format: "%02d|", $0.offset + 1) + $0.element }
    let columns = screen.view?.columns ?? (screen.rows.map(\.count).max() ?? 0)
    out.append(
      "cursor: row=\(screen.cursorRow + 1) col=\(screen.cursorColumn + 1) hidden=\(screen.isCursorVisible ? "False" : "True") "
        + "size=\(columns)x\(screen.rows.count) alt=\(screen.isAlternateScreen ? "True" : "False") redrawing=\(screen.isRedrawing ? "True" : "False")")
    return out
  }

  private static func bounded(_ text: String) -> String {
    guard text.utf8.count > maxFileBytes else { return text }
    let cut = String(decoding: Data(text.utf8).prefix(maxFileBytes), as: UTF8.self)
    return cut + "\n# Corc cut this file at \(maxFileBytes) bytes.\n"
  }

  /// The limit lines of a log's end, oldest first, the newest `maxLimitLines` of them, each cut to what `CodexRolloutRecordParser.limitLine` keeps. The ruling keeps no prompts beyond
  /// what's on screen, and no replies either. `isWhole`: `tail` starts at the file's start, so its first line is whole.
  public static func limitLines(in tail: Data, isWhole: Bool) -> [String] {
    var lines = tail.split(separator: 0x0A, omittingEmptySubsequences: true)
    if !isWhole, !lines.isEmpty { lines.removeFirst() }
    let picked = lines.filter { $0.count <= maxLineBytes }.compactMap { CodexRolloutRecordParser.limitLine(Data($0)) }
    return Array(picked.suffix(maxLimitLines))
  }

  // MARK: Its files' names

  static let namePrefix = "codex-limit-"
  static let nameSuffix = ".txt"
  /// A file being written, until its rename.
  static let tempPrefix = "."
  static let tempSuffix = ".tmp"
  private static let timeLength = 16
  private static let tagLength = 8
  private static let nameSeparator: Character = "-"

  private static func stampFormatter() -> DateFormatter {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(identifier: "UTC")
    formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
    return formatter
  }

  /// `codex-limit-20261102T170052Z-usage-1a2b3c4d.txt`: its time, its kind, its tag.
  static func fileName(at date: Date, kind: CodexLimitCapture.Kind, tag: String) -> String {
    "\(namePrefix)\(stampFormatter().string(from: date))\(nameSeparator)\(kind.rawValue)\(nameSeparator)\(tag)\(nameSuffix)"
  }

  /// The time and the kind in a name only this recorder makes; nil for any other name. The sweep touches nothing else.
  static func file(named name: String) -> (date: Date, kind: CodexLimitCapture.Kind)? {
    var body = Substring(name)
    if body.hasPrefix(tempPrefix), body.hasSuffix(tempSuffix) {
      body = body.dropFirst(tempPrefix.count).dropLast(tempSuffix.count)
    }
    guard body.hasPrefix(namePrefix), body.hasSuffix(nameSuffix) else { return nil }
    let parts = body.dropFirst(namePrefix.count).dropLast(nameSuffix.count).split(separator: nameSeparator, omittingEmptySubsequences: false)
    guard parts.count == 3, parts[0].count == timeLength, parts[2].count == tagLength, parts[2].allSatisfy({ $0.isHexDigit && !$0.isUppercase }),
      let kind = CodexLimitCapture.Kind(rawValue: String(parts[1])), let date = stampFormatter().date(from: String(parts[0]))
    else { return nil }
    return (date, kind)
  }
}

/// Where the recorder's files live. A protocol so a test can fail it or hang it.
protocol CodexLimitFiles: Sendable {
  /// Saves a new file with these bytes.
  func save(_ data: Data, as name: String) throws
  /// The names in the folder; none when it doesn't exist. Never makes it.
  func names() throws -> [String]
  func remove(_ name: String) throws
}

/// Saves a Codex limit's screen when a pane reports one (CX5, D5, Chase's CT-259): only the pane's visible rows and the limit lines of Codex's log,
/// in Corc's data folder, at most one lines-only file per physical limit and independent later visible looks for failure and clean end, 0600, sent nowhere, gone after 30 days. It types nothing and writes nothing
/// in a Codex folder. Live sources carry typed diagnostics from consumption; legacy callers can still read the log. It runs with Codex typing off: a natural hit is how Corc learns the real screen. A failed save is logged and reported to its caller.
///
/// Nothing here runs on the caller's thread: a slow or stuck disk stalls this recorder's queue only, never a pane, the main thread or a banner.
public final class CodexLimitRecorder: Sendable {
  public enum Outcome: Sendable, Equatable {
    case saved(name: String)
    case failed(String)
    /// The folder is in a Codex folder: Corc writes one file there, and this isn't it.
    case refused
  }

  /// The folder's name in Corc's data folder.
  public static let folderName = "codex-limit-screens"
  public static let retention: TimeInterval = 30 * 24 * 60 * 60
  public static let maxFiles = 40
  /// How often a running app sweeps: "deleted after 30 days" holds on a Mac that never quits (CX5, I6).
  public static let sweepInterval: TimeInterval = 24 * 60 * 60

  private static let log = Logger(subsystem: "dev.commandos.app", category: "automation")

  private let folder: URL
  private let codexHomes: [URL]
  private let files: any CodexLimitFiles
  private let now: @Sendable () -> Date
  private let queue = DispatchQueue(label: "Corc.codex-limit-recorder", qos: .utility)
  // A stalled save can outlive a pane monitor or the service that created its recorder.
  // Reserve capacity across all recorder instances before retaining a capture on a disk queue.
  private static let captureSlots = DispatchSemaphore(value: maxFiles)

  public convenience init(dataFolder: URL, codexHomes: [URL]) {
    let folder = dataFolder.appendingPathComponent(Self.folderName, isDirectory: true)
    self.init(folder: folder, codexHomes: codexHomes, files: LiveCodexLimitFiles(folder: folder), now: { Date() })
  }

  init(folder: URL, codexHomes: [URL], files: any CodexLimitFiles, now: @escaping @Sendable () -> Date) {
    self.folder = folder
    self.codexHomes = codexHomes
    self.files = files
    self.now = now
  }

  /// Hands `capture` to the recorder's queue and reports its disk outcome without blocking the caller.
  public func record(_ capture: CodexLimitCapture, done: (@Sendable (Outcome) -> Void)? = nil) {
    guard Self.captureSlots.wait(timeout: .now()) == .success else {
      // The caller uses this failure to release its reservation. A full disk queue cannot run
      // that callback; the rejection carries no pane rows and needs no filesystem work.
      if let done {
        DispatchQueue.global(qos: .utility).async { done(.failed("the recording queue is full")) }
      }
      return
    }
    queue.async { [self] in
      defer { Self.captureSlots.signal() }
      let outcome = save(capture)
      switch outcome {
      case .saved: break
      case .failed(let why): Self.log.error("codex limit screen not saved: \(why, privacy: .public)")
      case .refused: Self.log.error("codex limit screen not saved: the folder is in a Codex folder")
      }
      done?(outcome)
    }
  }

  /// At app start: drops this recorder's files past their 30 days. It makes no folder. `done`: for a test.
  public func sweep(done: (@Sendable () -> Void)? = nil) {
    queue.async { [self] in
      sweepFiles()
      done?()
    }
  }

  /// A sweep now, and again every `interval` while this recorder lives: on its queue, never the main thread. On wall time, so a Mac that slept through a day sweeps as it wakes.
  public func sweepDaily(every interval: TimeInterval = sweepInterval) {
    sweep()
    queue.asyncAfter(wallDeadline: .now() + interval) { [weak self] in self?.sweepDaily(every: interval) }
  }

  private func save(_ capture: CodexLimitCapture) -> Outcome {
    guard !isInACodexFolder else { return .refused }
    let lines: [String]
    let logProblem: String?
    if capture.kind == .unresolvedExit {
      lines = Array((capture.frozenLimitLines ?? []).prefix(CodexLimitRecording.maxLimitLines)).compactMap { line in
        guard line.utf8.count <= CodexLimitRecording.maxLineBytes else { return nil }
        return CodexRolloutRecordParser.limitLine(Data(line.utf8))
      }
      guard !lines.isEmpty else { return .failed("no filtered limit lines at process exit") }
      logProblem = nil
    } else {
      (lines, logProblem) = limitLines(of: capture.rolloutPath, through: capture.rolloutByteLimit,
        source: capture.rolloutSource)
    }
    let text = CodexLimitRecording.text(capture, limitLines: lines, logProblem: logProblem)
    let tag = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)).lowercased()
    let name = CodexLimitRecording.fileName(at: capture.at, kind: capture.kind, tag: tag)
    do {
      try files.save(Data(text.utf8), as: name)
      sweepFiles()
      return .saved(name: name)
    } catch {
      return .failed(String(describing: error))
    }
  }

  private var isInACodexFolder: Bool {
    let path = CodexLimitPaths.resolved(folder.path)
    return codexHomes.contains { home in
      let top = CodexLimitPaths.resolved(home.path)
      return path == top || path.hasPrefix(top + "/")
    }
  }

  /// A live source supplies frozen typed diagnostics. Legacy captures without a
  /// source still read the log's end. An unreadable log costs lines, never rows.
  private func limitLines(of path: String?, through byteLimit: UInt64?,
    source: JSONLSourceBoundary?) -> (lines: [String], problem: String?) {
    if let source {
      guard source.path == path else { return ([], "Codex's log source changed after the limit") }
      guard let frozen = source.limitLines else {
        return ([], "Codex's log diagnostic was unavailable at the limit")
      }
      // Each opaque value was selected and reduced from a raw record by the
      // parser. Re-parsing would drop message-only warnings: their selecting
      // message was intentionally removed from the frozen value.
      return (Array(frozen.suffix(CodexLimitRecording.maxLimitLines)).map(\.line), nil)
    }
    guard let path else { return ([], "this session has no log yet") }
    if byteLimit == 0 { return ([], "Codex's log was unavailable at the limit") }
    do {
      let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
      defer { try? handle.close() }
      let size = try handle.seekToEnd()
      let end = min(size, byteLimit ?? size)
      let start = end > CodexLimitRecording.logTailBytes ? end - CodexLimitRecording.logTailBytes : 0
      try handle.seek(toOffset: start)
      return (CodexLimitRecording.limitLines(in: try handle.read(upToCount: Int(end - start)) ?? Data(), isWhole: start == 0), nil)
    } catch {
      return ([], String(describing: error))
    }
  }

  /// Only this recorder's own names: past their 30 days, whatever their kind, then past `maxFiles`. There a failed turn's file goes first, oldest first, so one never costs a usage
  /// limit's: that is the file Corc is there to learn from (F4). A failed sweep waits for the next one.
  private func sweepFiles() {
    guard let names = try? files.names() else { return }
    let own = names.compactMap { name in CodexLimitRecording.file(named: name).map { (name: name, date: $0.date, kind: $0.kind) } }
    let cutoff = now().addingTimeInterval(-Self.retention)
    let (old, kept) = (own.filter { $0.date <= cutoff }, own.filter { $0.date > cutoff })
    let order = kept.sorted { first, second in
      // Screen evidence has priority over these diagnostic-only files when the cap is reached.
      let firstPriority = first.kind == .usageLimit ? 1 : 0
      let secondPriority = second.kind == .usageLimit ? 1 : 0
      return firstPriority != secondPriority ? firstPriority < secondPriority : (first.date, first.name) < (second.date, second.name)
    }
    let extra = order.prefix(max(kept.count - Self.maxFiles, 0))
    for file in old + extra {
      do {
        try files.remove(file.name)
      } catch {
        Self.log.error("codex limit screen not deleted: \(String(describing: error), privacy: .public)")
      }
    }
  }
}

/// A path with its links followed as far as it exists.
enum CodexLimitPaths {
  static func resolved(_ path: String) -> String {
    var rest: [String] = []
    var current = path
    while current != "/" {
      if let real = realpath(current, nil) {
        defer { free(real) }
        return ([String(cString: real)] + rest.reversed()).joined(separator: "/")
      }
      rest.append((current as NSString).lastPathComponent)
      current = (current as NSString).deletingLastPathComponent
      if current.isEmpty { break }
    }
    return "/" + rest.reversed().joined(separator: "/")
  }
}

/// The folder on disk: 0700, each file 0600, written whole and in place by a rename that replaces nothing. A link in the folder's place stops the save.
struct LiveCodexLimitFiles: CodexLimitFiles {
  enum Problem: Error, CustomStringConvertible {
    case folderIsNotAFolder
    case posix(String, Int32)

    var description: String {
      switch self {
      case .folderIsNotAFolder: "the recorder's folder isn't a folder"
      case .posix(let call, let code): "\(call): \(String(cString: strerror(code)))"
      }
    }
  }

  let folder: URL

  func save(_ data: Data, as name: String) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    var info = stat()
    guard lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { throw Problem.folderIsNotAFolder }
    let final = folder.appendingPathComponent(name).path
    let temp = folder.appendingPathComponent(CodexLimitRecording.tempPrefix + name + CodexLimitRecording.tempSuffix).path
    let file = open(temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
    guard file >= 0 else { throw Problem.posix("open", errno) }
    var isDone = false
    defer {
      close(file)
      if !isDone { unlink(temp) }
    }
    try data.withUnsafeBytes { raw in
      var offset = 0
      while offset < raw.count {
        let wrote = write(file, raw.baseAddress?.advanced(by: offset), raw.count - offset)
        if wrote < 0 {
          if errno == EINTR { continue }
          throw Problem.posix("write", errno)
        }
        offset += wrote
      }
    }
    guard fchmod(file, 0o600) == 0 else { throw Problem.posix("fchmod", errno) }
    guard fsync(file) == 0 else { throw Problem.posix("fsync", errno) }
    guard renamex_np(temp, final, UInt32(RENAME_EXCL)) == 0 else { throw Problem.posix("rename", errno) }
    isDone = true
  }

  func names() throws -> [String] {
    var info = stat()
    guard lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return [] }
    return try FileManager.default.contentsOfDirectory(atPath: folder.path)
  }

  /// A regular file only: a link or a folder that took such a name stays.
  func remove(_ name: String) throws {
    let path = folder.appendingPathComponent(name).path
    var info = stat()
    guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return }
    guard unlink(path) == 0 else { throw Problem.posix("unlink", errno) }
  }
}
