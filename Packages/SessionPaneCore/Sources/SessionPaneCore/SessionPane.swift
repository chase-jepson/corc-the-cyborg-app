import Foundation
import TerminalCore

/// One live agent session: the PTY child (`PTYSession`), its continuous-drain/detach-reattach host
/// (`ReattachableFrameHost`, from `TerminalCore`), its owned-process-tree teardown controller
/// (`ProcessTreeController` — identity-validated, so `close()` can never signal another pane's pid), and
/// this package's bounded scrollback record. Constructed only by `SessionRegistry.create`.
public final class SessionPane: @unchecked Sendable {
  public let id: UUID
  public let session: PTYSession
  public let scrollback: ScrollbackBuffer
  /// What was launched — Relaunch re-runs it.
  public let request: SessionLaunchRequest
  public let metadata: SessionPaneMetadata
  /// Launch time, last output, and exit, fed by the registry's drain thread.
  public let activity: PaneActivity
  /// Whether the child turned on color-scheme reports (mode 2031), kept by the registry's drain thread.
  let colorSchemeReports = ColorSchemeReports()
  private let frameHost: ReattachableFrameHost
  private let lock = NSLock()
  private var lastSeenSequence: UInt64?
  private var processTreeStorage: ProcessTreeController?

  init(
    id: UUID, session: PTYSession, frameHost: ReattachableFrameHost, scrollback: ScrollbackBuffer,
    request: SessionLaunchRequest, metadata: SessionPaneMetadata, activity: PaneActivity
  ) {
    self.id = id
    self.request = request
    self.metadata = metadata
    self.activity = activity
    self.session = session
    self.frameHost = frameHost
    self.scrollback = scrollback
  }

  /// The owned-tree controller, anchored on the leader's identity as read right after it exec'd. Built
  /// on first use — waiting (bounded) for the exec handshake off the thread that launched the session —
  /// so launching never waits for the child's fd-close loop. nil when the leader never exec'd in time or
  /// was already gone: then nothing of ours is left to signal.
  func processTree(waitingUpTo timeout: TimeInterval = PTYSession.execIdentityTimeout) -> ProcessTreeController? {
    lock.lock()
    if let tree = processTreeStorage {
      lock.unlock()
      return tree
    }
    lock.unlock()
    guard let identity = session.execIdentity(waitingUpTo: timeout) else { return nil }
    lock.lock()
    defer { lock.unlock() }
    if let tree = processTreeStorage { return tree }
    let tree = ProcessTreeController(sessionID: id, leaderIdentity: identity)
    processTreeStorage = tree
    return tree
  }

  /// Bring this pane to the foreground: replay the gap since it was last hidden (if any), then deliver
  /// new frames live to `sink`.
  public func focus(sink: @escaping (TerminalFrame) -> Void) {
    lock.lock()
    let after = lastSeenSequence
    lock.unlock()
    frameHost.reattach(afterSequence: after, sink: sink)
  }

  public struct ShellFrameAttachment: Sendable {
    public let startsAfter: UInt64?
  }

  /// The shell renderer reads already-handed frames by stable log offset, a few at a time.
  public func tryFocusOffsets(replay: (Range<Int>) -> Void, live: @escaping (Int, TerminalFrame) -> Void) -> ShellFrameAttachment? {
    let after = lock.withLock { lastSeenSequence }
    guard frameHost.tryAttachOffsets(afterSequence: after, replay: replay, live: live) else { return nil }
    return ShellFrameAttachment(startsAfter: after)
  }

  public func tryFrames(in offsets: Range<Int>, limit: Int) -> [TerminalFrame]? {
    frameHost.tryFrames(in: offsets, limit: limit)
  }

  /// Move this pane to the background: stop live delivery (the host keeps draining so the child never
  /// blocks) and remember the resume point for the next `focus`.
  public func hide() {
    let sequence = frameHost.detach()
    lock.lock()
    lastSeenSequence = sequence
    lock.unlock()
  }

  /// Release an asynchronous shell renderer. The host's generic detach must see the same resume point
  /// if the registry closes the pane again before a new view attaches.
  public func hide(renderedThrough sequence: UInt64?) {
    frameHost.detach(renderedThrough: sequence)
    lock.withLock { lastSeenSequence = sequence }
  }

  /// Whether the child asked for color-scheme reports (`CSI ? 2031 h`) and has not turned them off.
  public var reportsColorScheme: Bool { colorSchemeReports.isEnabled }

  /// Tells the child the terminal is now dark or light (`CSI ? 997 ; 1|2 n`) — only if the program that
  /// asked for such reports is still the terminal's foreground program (never a shell it has returned
  /// to). Marked like a resize: the child's redraw is not work, so a Working status never starts and a
  /// Waiting one never ends because of a theme switch. Returns whether a report was sent.
  @discardableResult
  public func reportColorScheme(isDark: Bool) -> Bool {
    guard colorSchemeReports.shouldReport(foregroundGroup: session.foregroundProcessGroup()) else { return false }
    activity.recordResize()
    return (try? session.write(ColorSchemeReportMode.report(isDark: isDark))) != nil
  }

  /// Send input (keystrokes, focus reports) to the child. Marks it first so a focus report's redraw
  /// is not read as the child working (see `PaneActivity.recordInput`).
  public func write(_ data: Data) throws {
    activity.recordInput(data)
    try session.write(data)
  }

  /// `write(_:)` within a deadline (core-three I1b, review-i1b B1): automation's writes never wedge on a
  /// child that stopped reading. Throws `PTYSessionError.writeTimedOut` when the bytes did not all go in.
  public func write(_ data: Data, within seconds: TimeInterval) throws {
    activity.recordInput(data)
    try session.write(data, within: seconds)
  }

  /// The terminal's cursor-position report, `ESC [ row ; column R` — a staged successor's answer to
  /// `CSI 6 n`, from the headless terminal that reads it until a view does (core-three I1c, A6a). The
  /// pane builds the bytes itself, so no caller can write text this way (review-i1b's ruling). Like the
  /// read loop's color answers: straight to the PTY under its write lock, within `seconds`, and not
  /// recorded as input (it is neither the user's keystroke nor automation text). Throws
  /// `PTYSessionError.writeTimedOut` when it did not all go in.
  public func answerCursorPosition(row: UInt16, column: UInt16, within seconds: TimeInterval) throws {
    try session.write(Data("\u{1B}[\(row);\(column)R".utf8), within: seconds)
  }

  /// Resize the terminal for a layout change. Marks the resize first so the child's SIGWINCH redraw
  /// is not read as it working (see `PaneActivity.recordResize`).
  public func resize(rows: UInt16, columns: UInt16) throws {
    activity.recordResize()
    try session.resize(rows: rows, columns: columns)
  }

  /// Tear down this pane's OWNED process tree only — `ProcessTreeController` enumerates and
  /// identity-validates before signaling, so this can never reach another pane's pid.
  ///
  /// A child still between fork and exec after `identityWaitSeconds` has no identity to anchor on yet;
  /// it is SIGKILLed by pid (and group), which is safe while it is unreaped (`killUnreapedChild`).
  @discardableResult
  public func close() -> TeardownReport {
    hide()
    guard let tree = processTree(waitingUpTo: Self.identityWaitSeconds) else {
      let killed = session.killUnreapedChild()
      return TeardownReport(
        sessionID: id, terminated: [], survivors: [],
        refusals: [SignalRefusal(
          pid: session.childPID,
          reason: killed ? "no identity yet (before exec): SIGKILLed while unreaped" : "no identity; already reaped")])
    }
    return tree.stop()
  }

  /// How long closing a pane waits for a child still between fork and exec (normally milliseconds).
  static let identityWaitSeconds: TimeInterval = 1
}
