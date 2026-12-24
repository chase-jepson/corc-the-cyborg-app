import Foundation
import TerminalCore

/// Manages N concurrent live-agent session panes keyed by session id. Each pane owns its own
/// `PTYSession` + `ReattachableFrameHost` + `ProcessTreeController` — `close(_:)` on one pane can never
/// signal another pane's process (see `SessionPane.close`, `ProcessTreeController`'s identity-validated
/// enumeration). A background thread per pane drains the PTY continuously into the pane's
/// `ScrollbackBuffer` and `ReattachableFrameHost` — the same "always draining" invariant
/// `ReattachableFrameHost` documents, so a hidden/unfocused pane's child never blocks on a full PTY
/// buffer. The same thread records output times and the exit into the pane's `PaneActivity`.
///
/// An exited pane stays registered (so it can be shown as Exited and relaunched) until `close`.
public final class SessionRegistry: @unchecked Sendable {
  private let launcher: SessionLauncher
  private let scrollbackCap: ScrollbackCap
  private let lock = NSLock()
  private var panes: [UUID: SessionPane] = [:]
  /// Panes handed out by `detach`, held weakly: their owner may still be tearing them down on a
  /// background queue when the app quits, so quitting sweeps them too.
  private var detached: [WeakPane] = []
  /// Colors every pane's `OSC 10/11` queries are answered with when `create` is given none.
  private let defaultColors: LiveTerminalColors?

  /// `answeringColorQueriesWith`: a default for every pane this registry launches (and relaunches) —
  /// e.g. shell panes, so a codex started by hand in one still draws. nil leaves queries to the view.
  /// `liveRegistries`: where quitting finds this registry (see `LiveSessionRegistries`).
  public convenience init(
    launcher: SessionLauncher, scrollbackCap: ScrollbackCap = ScrollbackCap(),
    answeringColorQueriesWith defaultColors: TerminalColors? = nil,
    liveRegistries: LiveSessionRegistries = .shared
  ) {
    self.init(
      launcher: launcher, scrollbackCap: scrollbackCap, defaultColors: defaultColors.map(LiveTerminalColors.init),
      liveRegistries: liveRegistries)
  }

  /// Answers every pane's color queries with whatever `source` holds when a query completes, so panes
  /// started before a theme switch answer the new colors (themes plan §7).
  public convenience init(
    launcher: SessionLauncher, scrollbackCap: ScrollbackCap = ScrollbackCap(),
    answeringColorQueriesFrom source: LiveTerminalColors, liveRegistries: LiveSessionRegistries = .shared
  ) {
    self.init(launcher: launcher, scrollbackCap: scrollbackCap, defaultColors: source, liveRegistries: liveRegistries)
  }

  private init(
    launcher: SessionLauncher, scrollbackCap: ScrollbackCap, defaultColors: LiveTerminalColors?,
    liveRegistries: LiveSessionRegistries
  ) {
    self.launcher = launcher
    self.scrollbackCap = scrollbackCap
    self.defaultColors = defaultColors
    liveRegistries.add(self)
  }

  /// Launch a new session and register it. Forks synchronously (so a caller can react to a launch
  /// failure immediately) but never waits for the child's exec, so it is safe on the main thread; the
  /// PTY read loop runs on a detached background thread from here on. A child that exits before its
  /// identity is read becomes an Exited pane.
  /// `metadata` defaults to a shell labelled with the command, in the project at the request's folder.
  /// `answeringColorQueriesWith`: answer the child's `OSC 10/11` color queries from the read loop
  /// itself, with these colors (see `TerminalColorQueryResponder`); nil uses the registry's default.
  /// `size`: the terminal's size from the start (a rotation's successor starts at its cell's size); nil
  /// is the PTY's own default until a view resizes it.
  @discardableResult
  public func create(
    request: SessionLaunchRequest, metadata: SessionPaneMetadata? = nil, id: UUID = UUID(),
    baseEnvironment: [String: String]? = nil, answeringColorQueriesWith colors: TerminalColors? = nil,
    size: PaneSize? = nil
  ) throws -> UUID {
    try launch(
      request: request, metadata: metadata, id: id, baseEnvironment: baseEnvironment,
      colors: colors.map(LiveTerminalColors.init), size: size)
  }

  /// `create`, answering this pane's color queries from `source` (its colors when a query completes).
  @discardableResult
  public func create(
    request: SessionLaunchRequest, metadata: SessionPaneMetadata? = nil, id: UUID = UUID(),
    baseEnvironment: [String: String]? = nil, answeringColorQueriesFrom source: LiveTerminalColors,
    size: PaneSize? = nil
  ) throws -> UUID {
    try launch(
      request: request, metadata: metadata, id: id, baseEnvironment: baseEnvironment, colors: source, size: size)
  }

  /// Sends a color-scheme report (`CSI ? 997 ; 1|2 n`) to every pane whose program asked for them (mode
  /// 2031) — after a theme switch, so Claude Code re-reads the background and re-themes live.
  public func reportColorScheme(isDark: Bool) {
    lock.lock()
    let all = Array(panes.values)
    lock.unlock()
    for pane in all { pane.reportColorScheme(isDark: isDark) }
  }

  /// `baseEnvironment`: the base the caller read for this launch (`SessionLauncher.makeConfiguration`).
  private func launch(
    request: SessionLaunchRequest, metadata: SessionPaneMetadata?, id: UUID, baseEnvironment: [String: String]?,
    colors: LiveTerminalColors?, size: PaneSize? = nil
  ) throws -> UUID {
    var configuration = try launcher.makeConfiguration(for: request, baseEnvironment: baseEnvironment)
    if let size {
      configuration.initialRows = size.rows
      configuration.initialColumns = size.columns
    }
    let session = PTYSession(sessionID: id, configuration: configuration)
    let activity = PaneActivity()
    // Forks and returns: the exec wait runs off this (often the main) thread, and the pane anchors its
    // process tree on the identity read after exec (`SessionPane.processTree`).
    try session.start()
    let frameHost = ReattachableFrameHost()
    let scrollback = ScrollbackBuffer(cap: scrollbackCap)
    let pane = SessionPane(
      id: id, session: session, frameHost: frameHost, scrollback: scrollback,
      request: request,
      metadata: metadata
        ?? SessionPaneMetadata(kind: .shell, label: request.commandName, projectID: request.projectDirectory),
      activity: activity)

    lock.lock()
    panes[id] = pane
    lock.unlock()

    let responder = (colors ?? defaultColors).map(TerminalColorQueryResponder.init(source:))
    Thread.detachNewThread {
      Self.drain(
        session: session, scrollback: scrollback, frameHost: frameHost, activity: activity, responder: responder,
        colorSchemeReports: pane.colorSchemeReports)
    }
    return id
  }

  /// Runs the read loop to EOF, then records how the child ended — a reap failure is still an exit
  /// (`.unknown`), never "still running". A color query is answered before the frame goes anywhere
  /// else: the child may give up waiting within a fraction of a second.
  private static func drain(
    session: PTYSession, scrollback: ScrollbackBuffer, frameHost: ReattachableFrameHost,
    activity: PaneActivity, responder: TerminalColorQueryResponder?, colorSchemeReports: ColorSchemeReports
  ) {
    var responder = responder
    var reportMode = ColorSchemeReportMode()
    do {
      let termination = try session.readAll(sink: { frame in
        if let replies = responder?.replies(to: frame.bytes), !replies.isEmpty {
          try? session.write(replies)
        }
        reportMode.consume(frame.bytes)
        colorSchemeReports.update(isEnabled: reportMode.isEnabled, enableCount: reportMode.enableCount) {
          session.foregroundProcessGroup()
        }
        scrollback.append(frame)
        frameHost.ingest(frame)
        activity.recordOutput(frame.bytes, atNanos: frame.monotonicNanoseconds)
      })
      activity.recordExit(PaneExit(termination))
    } catch {
      activity.recordExit(.unknown)
    }
  }

  public func pane(_ id: UUID) -> SessionPane? {
    lock.lock()
    defer { lock.unlock() }
    return panes[id]
  }

  public var activeSessionIDs: [UUID] {
    lock.lock()
    defer { lock.unlock() }
    return Array(panes.keys)
  }

  /// This project's panes (live or exited), oldest launch first; ties broken by id so the order is
  /// stable.
  public func panes(projectID: String) -> [SessionPane] {
    lock.lock()
    let matching = panes.values.filter { $0.metadata.projectID == projectID }
    lock.unlock()
    return Self.launchOrder(matching)
  }

  /// Oldest launch first, ties broken by id — also used to merge panes from more than one registry.
  public static func launchOrder(_ panes: [SessionPane]) -> [SessionPane] {
    panes.sorted { lhs, rhs in
      let lhsLaunch = lhs.activity.snapshot().launchedAtNanos
      let rhsLaunch = rhs.activity.snapshot().launchedAtNanos
      return lhsLaunch != rhsLaunch ? lhsLaunch < rhsLaunch : lhs.id.uuidString < rhs.id.uuidString
    }
  }

  /// Start a fresh copy of pane `id` (same request, same metadata), then close the old one. Returns the
  /// new id. Throws — leaving the old pane untouched — if `id` is unknown or the new launch fails. The
  /// old pane leaves every listing at once; its teardown (bounded, possibly ~750 ms) runs on a
  /// background queue so a main-thread caller never waits on it. A relaunch is a new start: it reads
  /// the base environment in use now (after a second try at a slow login shell, the full one), not the
  /// one the old pane started with.
  public func relaunch(_ id: UUID) throws -> UUID {
    guard let old = pane(id) else { throw SessionRegistryError.unknownPane(id) }
    let newID = try create(request: old.request, metadata: old.metadata)
    if let detached = detach(id) {
      DispatchQueue.global(qos: .userInitiated).async { detached.close() }
    }
    return newID
  }

  /// Test seam: register a pane built by the test (e.g. one whose child is held before exec).
  func registerForTesting(_ pane: SessionPane) {
    lock.lock()
    defer { lock.unlock() }
    panes[pane.id] = pane
  }

  /// Unregister a pane WITHOUT tearing it down, handing it back so the caller can run the (bounded,
  /// possibly ~750 ms) `close()` off the main thread. The pane is gone from every listing immediately.
  public func detach(_ id: UUID) -> SessionPane? {
    lock.lock()
    defer { lock.unlock() }
    guard let pane = panes.removeValue(forKey: id) else { return nil }
    detached = detached.filter { $0.pane != nil } + [WeakPane(pane: pane)]
    return pane
  }

  /// Unregister every pane WITHOUT tearing any down, handing them back (see `detach(_:)`) — with every
  /// earlier-detached pane still alive, whose teardown may not have finished.
  public func detachAll() -> [SessionPane] {
    lock.lock()
    defer { lock.unlock() }
    let all = Array(panes.values) + detached.compactMap(\.pane)
    panes.removeAll()
    detached.removeAll()
    return all
  }

  /// Tear down and unregister one pane. Removing it from `panes` BEFORE teardown completes is
  /// deliberate: `pane.close()` can block (bounded) on the owned-tree escalation, and a concurrent
  /// `create`/`pane(_:)` for a DIFFERENT id must not wait on it — the lock here only ever guards the
  /// dictionary, never the teardown itself.
  @discardableResult
  public func close(_ id: UUID) -> TeardownReport? {
    detach(id)?.close()
  }
}

private struct WeakPane {
  weak var pane: SessionPane?
}

public enum SessionRegistryError: Error, Equatable, Sendable {
  case unknownPane(UUID)
}
