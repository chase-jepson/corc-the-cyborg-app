import Darwin
import Foundation

// The binding process-identity contract for Foundation Task 4 (byte-exact from the spec, §Task 4):
//
//   public struct ProcessIdentity: Codable, Sendable, Equatable {
//       public let pid: pid_t
//       public let processGroupID: pid_t
//       public let startTimeNanoseconds: UInt64
//       public let executableFileID: UInt64
//   }
//
// This is DISTINCT from `Lifecycle/Shared/ProofProcessIdentity.swift` (which carries SECONDS-only
// start time and a resolved executable PATH, for Stop-All in the lifecycle proof). Signal safety in
// Task 4 needs NANOSECOND start-time precision and a file-identity token that survives a path being
// re-pointed, so this type is its own contract.
//
// Safety rule (plan §4b identity model, plan-review C1): the binding fields for authorizing a signal
// are `pid` + `startTimeNanoseconds` + `executableFileID`. A mismatch on ANY of the three → REFUSE to
// signal (fail closed). `processGroupID` is recorded but is DELIBERATELY EXCLUDED from the match: a
// child that calls `setsid()` legitimately changes its process group, so a pgid mismatch is the
// escape-DETECTION signal, never grounds to refuse and never sufficient alone to authorize a signal.
//
// One exception (2026-09-29): a running binary that can no longer be read (an update deleted it) has
// `unreadableExecutableFileID`, and then pid + start time bind alone — a recycled pid never matches.

public struct ProcessIdentity: Codable, Sendable, Equatable {
  public let pid: pid_t
  public let processGroupID: pid_t
  public let startTimeNanoseconds: UInt64
  public let executableFileID: UInt64

  public init(pid: pid_t, processGroupID: pid_t, startTimeNanoseconds: UInt64, executableFileID: UInt64) {
    self.pid = pid
    self.processGroupID = processGroupID
    self.startTimeNanoseconds = startTimeNanoseconds
    self.executableFileID = executableFileID
  }

  /// `executableFileID` when the running binary can no longer be read: an update deleted or moved it
  /// while the process runs (an auto-update, `npm i -g`). No real file has inode 0.
  public static let unreadableExecutableFileID: UInt64 = 0

  /// Capture the live identity of `pid`, or nil if the process is gone (or a zombie). `nil` is itself
  /// a fail-closed signal: an identity that cannot be read cannot be validated, so it must not be
  /// signaled on. A live process whose binary cannot be read is NOT nil — it gets
  /// `unreadableExecutableFileID`, and binds on pid + start time (see `authorizesSignal`); otherwise an
  /// update would make a running agent look gone, and teardown would leave it running. Called at spawn
  /// (side-channel report) and again at validation time; the two are compared with
  /// `authorizesSignal(matching:)`.
  public static func capture(pid: pid_t) -> ProcessIdentity? {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }

    // Nanosecond start time: seconds * 1e9 + microseconds * 1e3. Wrapping arithmetic is safe here —
    // the values are wall-clock microseconds, nowhere near UInt64 overflow.
    let startNanoseconds =
      UInt64(info.pbi_start_tvsec) &* 1_000_000_000 &+ UInt64(info.pbi_start_tvusec) &* 1_000

    // Executable file identity: the vnode inode of the resolved on-disk executable. Combined with the
    // pid+start-time this catches a recycled pid whose new tenant runs a different binary. Reading the
    // live path (not a stored launch path) is deliberate — a recycled pid resolves to whatever is now
    // running.
    // 4096 is PROC_PIDPATHINFO_MAXSIZE (not surfaced through the Darwin overlay; the lifecycle proof's
    // ProofProcessIdentity pins the same literal).
    let pathBufferSize = 4096
    var pathBuffer = [CChar](repeating: 0, count: pathBufferSize)
    var status = stat()
    let executableFileID =
      proc_pidpath(pid, &pathBuffer, UInt32(pathBufferSize)) > 0 && stat(pathBuffer, &status) == 0
      ? UInt64(status.st_ino) : unreadableExecutableFileID

    return ProcessIdentity(
      pid: pid,
      processGroupID: getpgid(pid),
      startTimeNanoseconds: startNanoseconds,
      executableFileID: executableFileID)
  }

  /// Whether a signal to this (recorded) identity is authorized given the `live` identity read back at
  /// validation time. Fail closed: the pid, start time, AND executable file id must ALL match — except
  /// that an unreadable executable on either side (`unreadableExecutableFileID`) binds on pid + start
  /// time alone. The process-group id is intentionally NOT compared — see the type doc (setsid escapee).
  public func authorizesSignal(matching live: ProcessIdentity) -> Bool {
    pid == live.pid
      && startTimeNanoseconds == live.startTimeNanoseconds
      && (executableFileID == live.executableFileID
        || executableFileID == Self.unreadableExecutableFileID
        || live.executableFileID == Self.unreadableExecutableFileID)
  }

  /// The same process: pid and start time match. A process keeps both across `exec` and when its
  /// binary is replaced on disk, and a recycled pid never carries the old start time — so this still
  /// never matches a stranger, even where `authorizesSignal` refuses a changed executable.
  public func isSameProcess(as live: ProcessIdentity) -> Bool {
    pid == live.pid && startTimeNanoseconds == live.startTimeNanoseconds
  }
}
