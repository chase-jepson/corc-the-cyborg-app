#if DEBUG
import Foundation

/// Debug builds only, and only with `--commandos-debug-pty-tap` (lane-prec, blocker 4): a pane's PTY
/// traffic and its screen rule's looks, written as JSON lines so one live miss can be replayed cell by
/// cell (SwiftTermContract's `PtyTapReplayTests`). A raw tap holds the message text and everything the
/// session drew: it is written only under the data folder (`folder(in:)`), and a Release build has none
/// of this file.
///
/// One record per line (`PtyTapRecord`), every record with `n` (its number in this tap, in the order the
/// records were made), `t` (its type), `ns` (`CLOCK_MONOTONIC_RAW` nanoseconds when it was made — the
/// clock `TerminalFrame.monotonicNanoseconds` uses) and `wallMs` (Unix milliseconds):
/// - `meta`: the tap began — `pane`, the view's `cols` and `rows`.
/// - `name`: the pane's agent became known — `agent`, `generation`; the file is named for them.
/// - `out`: a frame the read thread handed to the view — `seq`, `readNs` (when it was read), `b64`.
/// - `fed`: the view took a frame — `seq`. In feed order, with `size`, on the main thread.
/// - `size`: the view's terminal took a new size — `cols`, `rows`.
/// - `src`: a writer the code knows is about to write — `source` (`user.<kind>`, `automation`), `b64`.
/// - `in`: bytes that went into the PTY, from any writer — `path` (`plain`: keys, focus and mouse reports,
///   the terminal's answers; `bounded`: automation's pastes and Enter, a successor's cursor answer), `b64`.
/// - `look`: one look of the paste rule — `phase` (`wait`, `afterHold`), `part`, `reading`, `unseen`, the
///   view's `framesFed` / `framesHanded` and `cols` / `rows` at that look.
/// - `hold`: the screen rule held a write — `code`, `part`.
public final class PtyTap: @unchecked Sendable {
  public static let argument = "--commandos-debug-pty-tap"
  /// Lines kept in memory before the tap has its file (its agent is not known yet).
  static let maxPendingBytes = 32 * 1024 * 1024

  private let lock = NSLock()
  private var next: UInt64 = 0
  private var pending: [Data] = []
  private var pendingBytes = 0
  private var droppedBeforeOpen = 0
  private var handle: FileHandle?
  let queue = DispatchQueue(label: "CommandOS.pty-tap", qos: .utility)
  private let encoder: JSONEncoder = {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return encoder
  }()

  public init() {}

  /// Whether the launch arguments turn the tap on.
  public static func isOn(_ arguments: [String]) -> Bool { arguments.contains(argument) }

  /// `debug/pty-tap` under the data folder.
  public static func folder(in dataFolder: URL) -> URL {
    dataFolder.appendingPathComponent("debug", isDirectory: true).appendingPathComponent("pty-tap", isDirectory: true)
  }

  /// `<agent>-<generation>.tap`, every character outside letters, digits, `.`, `_` and `-` made `_`.
  public static func fileName(agent: String, generation: String) -> String {
    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
    let plain = String(String.UnicodeScalarView("\(agent)-\(generation)".unicodeScalars.map { allowed.contains($0) ? $0 : "_" }))
    return plain + ".tap"
  }

  public static func now() -> (ns: UInt64, wallMs: Int64) {
    (clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW), Int64((Date().timeIntervalSince1970 * 1000).rounded()))
  }

  /// Numbers `record` and writes it — to the file once it is open, to memory until then. Any thread.
  public func record(_ record: PtyTapRecord) {
    lock.withLock {
      var numbered = record
      numbered.n = next
      next += 1
      queue.async { [self] in write(numbered) }
    }
  }

  /// Opens (appends to) `url`, writes what was kept in memory, and writes there from now on. A second call
  /// does nothing, and makes nothing.
  public func open(at url: URL) throws {
    try queue.sync { try openOnQueue(at: url) }
  }

  /// `open(at:)` on the tap's queue: returns at once, so the main thread never waits for the file. In order
  /// with the records made before and after it. A file that can't be made leaves the tap in memory.
  public func openLater(at url: URL) {
    queue.async { [self] in try? openOnQueue(at: url) }
  }

  /// Waits for every record made so far to be written.
  public func flush() {
    queue.sync {}
  }

  public func close() {
    queue.sync { closeOnQueue() }
  }

  /// `close()` on the tap's queue, without waiting: the records made before it are written first.
  public func closeLater() {
    queue.async { [self] in closeOnQueue() }
  }

  /// Every record of the tap at `url`, in file order.
  public static func read(_ url: URL) throws -> [PtyTapRecord] {
    let decoder = JSONDecoder()
    return try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map {
      try decoder.decode(PtyTapRecord.self, from: Data($0.utf8))
    }
  }

  // MARK: The tap's queue

  private func openOnQueue(at url: URL) throws {
    guard handle == nil else { return }
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    if !FileManager.default.fileExists(atPath: url.path) {
      guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
        throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
      }
    }
    let file = try FileHandle(forWritingTo: url)
    try file.seekToEnd()
    handle = file
    for line in pending { try? file.write(contentsOf: line) }
    if droppedBeforeOpen > 0, let note = try? line(for: droppedNote()) { try? file.write(contentsOf: note) }
    pending = []
    pendingBytes = 0
  }

  private func closeOnQueue() {
    try? handle?.close()
    handle = nil
  }

  private func write(_ record: PtyTapRecord) {
    guard let line = try? line(for: record) else { return }
    if let handle {
      try? handle.write(contentsOf: line)
    } else if pendingBytes + line.count <= Self.maxPendingBytes {
      pending.append(line)
      pendingBytes += line.count
    } else {
      droppedBeforeOpen += 1
    }
  }

  private func line(for record: PtyTapRecord) throws -> Data {
    var line = try encoder.encode(record)
    line.append(0x0A)
    return line
  }

  private func droppedNote() -> PtyTapRecord {
    let (ns, wallMs) = Self.now()
    var note = PtyTapRecord(t: "dropped", ns: ns, wallMs: wallMs)
    note.seq = UInt64(droppedBeforeOpen)
    return note
  }
}

/// One line of a PTY tap (`PtyTap`): the fields its type uses, the rest absent.
public struct PtyTapRecord: Codable, Sendable, Equatable {
  public var n: UInt64 = 0
  public var t: String
  public var ns: UInt64
  public var wallMs: Int64
  public var seq: UInt64?
  public var readNs: UInt64?
  public var b64: String?
  public var path: String?
  public var source: String?
  public var cols: Int?
  public var rows: Int?
  public var phase: String?
  public var part: String?
  public var reading: String?
  public var unseen: String?
  public var code: String?
  public var framesFed: UInt64?
  public var framesHanded: UInt64?
  public var pane: String?
  public var agent: String?
  public var generation: String?

  public init(t: String, ns: UInt64, wallMs: Int64) {
    self.t = t
    self.ns = ns
    self.wallMs = wallMs
  }

  /// A record of type `t` made now.
  public static func now(_ t: String) -> PtyTapRecord {
    let (ns, wallMs) = PtyTap.now()
    return PtyTapRecord(t: t, ns: ns, wallMs: wallMs)
  }

  public var bytes: Data? { b64.flatMap { Data(base64Encoded: $0) } }

  public func with(bytes data: Data) -> PtyTapRecord {
    var copy = self
    copy.b64 = data.base64EncodedString()
    return copy
  }

  public func sourced(_ source: String) -> PtyTapRecord {
    var copy = self
    copy.source = source
    return copy
  }

  /// A look of the paste rule, in `phase`, at `screen`'s view.
  static func look(_ phase: String, _ part: ScreenEcho.Part, _ look: ScreenEcho.Look, screen: PaneScreen) -> PtyTapRecord {
    var record = PtyTapRecord.now("look")
    record.phase = phase
    record.part = part == .line ? "line" : "whole"
    record.reading = ScreenLook.word(look.reading)
    record.unseen = look.unseen?.rawValue
    record.framesFed = screen.view?.feed.framesFed
    record.framesHanded = screen.view?.feed.framesHanded
    record.cols = screen.view?.columns
    record.rows = screen.view?.rows ?? screen.rows.count
    return record
  }
}
#endif
