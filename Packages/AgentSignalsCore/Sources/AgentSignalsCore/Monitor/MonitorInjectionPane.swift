import Foundation

/// Writes bytes to a pane's PTY past the keystroke tap, within a deadline (review-i1b B1): a CLI that
/// stopped reading can never wedge a write. The App conforms over its `SessionPane`.
public protocol PaneByteWriter: Sendable {
  /// Throws `PaneWriteTimedOut` when the bytes could not all go in within `seconds`; any other error
  /// when the write failed. Some bytes may have gone in either way.
  func write(_ bytes: Data, within seconds: TimeInterval) throws
}

/// A bounded write that ran out of time: `written` bytes went in.
public struct PaneWriteTimedOut: Error, Sendable, Equatable {
  public let written: Int

  public init(written: Int) {
    self.written = written
  }
}

/// The pane the injector drives, over a watched pane's monitor (core-three I1b #3, review-i1b M5): each
/// drain is the monitor's drain for a write (every source to its end, holds read where the signals
/// service keeps them, an unfinished spool roll reported), the pastes go out on this write's own queue
/// with a deadline (B1), and the CR is written under the monitor's lock (B8). The App supplies the
/// writer, the version gate's support and the arbiter's grant.
public struct MonitorInjectionPane: InjectionPane {
  /// A paste's deadline: this much, plus `pastePerKilobyte` for each KB (review-i1b round 2, N2).
  public static let pasteBaseDeadline: TimeInterval = 1
  public static let pastePerKilobyte: TimeInterval = 0.1
  /// The CR is one byte, written while the tap waits for the monitor's lock.
  public static let enterDeadline: TimeInterval = 0.5
  /// The best-effort `ESC[201~` after a paste that ran out of time past its start marker.
  public static let closeDeadline: TimeInterval = 0.5

  public static func pasteDeadline(bytes: Int) -> TimeInterval {
    pasteBaseDeadline + pastePerKilobyte * Double(bytes) / 1024
  }

  public let monitor: AgentPaneMonitor
  /// Pinned once for this write. The count distinguishes leaving and returning to the same rollout.
  private let expectedCodexFollow: Int?
  private let writer: any PaneByteWriter
  private let support: @Sendable () async -> SignalSupport
  private let arbiter: @Sendable () async -> ArbiterGrant
  /// The pane's screen as it shows now, read right before each drain. Nil: no screen to read. A Codex pane's says
  /// which conversation shows (CT-122; with none, a Codex write holds); a Claude pane's is where a paste's
  /// echo is read (`ScreenEcho`; with none, the echo is read from the output), and which conversation shows
  /// (`ClaudeViewReader`, cl5a; with none, the main one), and its lead region (`ClaudeLeadRegion`, cl5b; with none, the
  /// byte rule). One accessor, one read per drain, for all of them.
  private let screen: @Sendable () async -> PaneScreen?
  /// This write's way past a usage limit's hold (CX5); nil for every other write. It counts only while the switch is on
  /// at each drain (`SignalSupport.isCodexLimitContinueEnabled`).
  private let limitContinue: LimitContinueClearance?
  /// This write's own queue: one write runs per pane at a time, so it is the pane's (B1).
  private let queue: DispatchQueue
  /// This write's first word and its text so far, once its first byte went in. That goes only on a main reading, and a pane has one of these per write (`PaneInjector.inject`). So on a Codex
  /// row too narrow for its label, every later look stands on that first one while the box holds the write (#87; a capped box's end, CX8g), as `LineStart.look` does for the box: the empty box's
  /// words are gone now, and a key or a signal since stops the write by itself (`PasteChecks`).
  private let ownWrite = OwnWrite()

  public init(
    monitor: AgentPaneMonitor, writer: any PaneByteWriter, support: @escaping @Sendable () async -> SignalSupport,
    arbiter: @escaping @Sendable () async -> ArbiterGrant, limitContinue: LimitContinueClearance? = nil,
    screen: @escaping @Sendable () async -> PaneScreen? = { nil }
  ) {
    self.monitor = monitor
    expectedCodexFollow = monitor.knownCodexFollow
    self.writer = writer
    self.support = support
    self.arbiter = arbiter
    self.screen = screen
    self.limitContinue = limitContinue
    queue = DispatchQueue(label: "CommandOS.pane-write.\(monitor.paneID.uuidString)", qos: .userInitiated)
  }

  public func drain() async -> InjectionPaneState {
    let grant = await arbiter()
    let support = await support()
    // The look comes first and the drain last (review-paste S4): the signals, the keys and `now` are the
    // newest facts a decision gets. A hook line that lands while the screen is read (a hop to the main
    // actor) is in this drain — a permission prompt holds the CR. The view takes the same output on the
    // main queue, so the screen can lag the drain by a frame; a guard that waits for an echo looks again.
    // The look's time is taken before the screen is read (`ClaudeBoxLook`).
    let lookedAt = monitor.now()
    let shown = await screen()
    // Only a goal's resume stands on the thread's name being current (round E, MED-D).
    let drained = await monitor.drainForWrite(readsThreadName: limitContinue?.resume == .goalResume)
    let thread = drained.signals.codexThread
    let codexScreen =
      drained.signals.provider == .codex
      ? monitor.readingCodexScreen(CodexScreenReader.read(shown, thread: thread, ownWriteStart: ownWrite.word, ownWriteText: ownWrite.text)) : nil
    let isClaude = drained.signals.provider == .claude
    let clearance = support.isCodexLimitContinueEnabled ? limitContinue : nil
    let context = VerdictContext(
      writeGate: drained.signals.writeGate(support), terminal: drained.signals.terminal,
      isRotationHold: drained.isRotationHold, isInputLocked: drained.isInputLocked, arbiter: grant,
      claudeBox: isClaude
        ? ClaudeBoxLook(on: shown, at: lookedAt)
        : ClaudeBoxLook(codexOn: shown, thread: thread, at: lookedAt),
      claudeView: isClaude ? ClaudeViewReader.read(shown, of: drained.signals) : nil,
      leadRegion: isClaude ? ClaudeLeadRegion.reading(on: shown, of: drained.signals) : nil, codexScreen: codexScreen,
      limitContinue: clearance, codexLimitScreen: clearance == nil ? nil : CodexLimitShapes.read(shown),
      isSubAgentDoubtPassed: drained.isSubAgentDoubtPassed, isPlanModeWait: drained.isPlanModeWait)
    return InjectionPaneState(
      now: drained.now, signals: drained.signals, context: context, undrained: drained.undrained, screen: shown)
  }

  public func write(_ bytes: Data) async throws {
    let (writer, queue, monitor) = (writer, queue, monitor)
    let isCodex = monitor.isCodex
    ownWrite.note(bytes)
    if isCodex { monitor.notePasteBegan() }
    try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
      queue.async {
        do {
          try Self.paste(bytes, with: writer)
          if isCodex { monitor.notePasteWritten() }
          done.resume()
        } catch {
          done.resume(throwing: error)
        }
      }
    }
  }

  /// One paste, within its size's deadline. If it ran out of time after its start marker went in, the
  /// end marker is written too, best effort (N2): the owner's next keys must not land inside an open
  /// paste as its text.
  static func paste(_ bytes: Data, with writer: any PaneByteWriter) throws {
    do {
      try writer.write(bytes, within: pasteDeadline(bytes: bytes.count))
    } catch let timeout as PaneWriteTimedOut {
      let start = PromptInjection.pasteStart
      if bytes.starts(with: start), timeout.written >= start.count, timeout.written < bytes.count {
        try? writer.write(PromptInjection.pasteEnd, within: closeDeadline)
      }
      throw timeout
    }
  }

  /// A Claude pane: under the lock the tap stamps under, only if nothing was typed since the decision. A Codex pane: the same, after
  /// one last look (CX3, D5). A sub-agent's approval can show at any moment while the main thread sits at its prompt, and Enter
  /// answers it. So the output's mark comes first, then the screen: it must read the main conversation, with the view holding every frame
  /// up to the mark and none on its way; and under the lock, no frame may have come after the mark, and the moment must be safe after the
  /// last paste (`PaneInjectionRunner.codexEnterWindow`, `codexEnterSettle`). Past that, nothing Corc can see.
  public func writeEnter(_ bytes: Data, decidedAt: Date) async throws -> Bool {
    guard monitor.isCodex else {
      return try monitor.writeEnter(decidedAt: decidedAt) { try writer.write(bytes, within: Self.enterDeadline) }
    }
    let mark = monitor.outputMark()
    let shown = await screen()
    let thread = monitor.current.signals.codexThread
    let reading = CodexScreenReader.read(shown, thread: thread, ownWriteStart: ownWrite.word, ownWriteText: ownWrite.text)
    if case .approval(let kind) = reading { throw EnterHeldBack(reason: kind.hold.text, next: .stop) }
    // The pane changed size just now: this look says nothing, and a wait gets the next one past it (CX8g).
    if reading == .cannotTell(.sizeSettling) { throw EnterHeldBack(reason: WithholdReason.codexScreenMoved, next: .lookAgain(after: ViewFacts.redrawSeconds)) }
    guard reading == .mainConversation, CodexOverlayLook(on: shown).framesInFlight == 0, Self.holdsFrames(through: mark, shown) else {
      throw EnterHeldBack(reason: WithholdReason.codexScreenMoved, next: .tryAgain)
    }
    // A goal's resume: the box holds exactly its command at this last look, as at the guard's (`EchoCheck`). Past the lock below, no frame came after this look.
    if limitContinue?.resume == .goalResume, !(shown.map(CodexLimitShapes.holdsGoalResume) ?? false) {
      throw EnterHeldBack(reason: WithholdReason.goalResumeNotInTheBox, next: .tryAgain)
    }
    let result = try monitor.writeEnter(decidedAt: decidedAt, noOutputAfter: mark, expectedFollow: expectedCodexFollow) {
      try writer.write(bytes, within: Self.enterDeadline)
    }
    switch result {
    case .written: return true
    case .typed: return false
    case .followChanged: throw EnterHeldBack(reason: WithholdReason.codexConversationChanged, next: .stop)
    case .outputMoved: throw EnterHeldBack(reason: WithholdReason.codexScreenMoved, next: .tryAgain)
    case .tooSoonAfterThePaste(let wait): throw EnterHeldBack(reason: WithholdReason.codexScreenMoved, next: .lookAgain(after: wait))
    }
  }

  /// The view had taken every frame up to `mark` when `screen` was read. A frame is in the scrollback a moment before it is counted as
  /// handed, so "none in flight" alone can miss it (review-cx3 L3). A reader with no view facts can't say.
  private static func holdsFrames(through mark: AgentPaneMonitor.OutputMark, _ screen: PaneScreen?) -> Bool {
    guard let feed = screen?.view?.feed, let newest = mark.sequence else { return true }
    return feed.fedSequence.map { $0 >= newest } ?? false
  }

  /// The first word of a paste's text: up to its first white space or `ESC` (the end marker of a one-word line).
  static func firstWord(ofPaste bytes: Data) -> String {
    let start = bytes.starts(with: PromptInjection.pasteStart) ? bytes.dropFirst(PromptInjection.pasteStart.count) : bytes
    return String(String(decoding: start, as: UTF8.self).prefix { !$0.isWhitespace && $0 != "\u{1B}" })
  }

  /// A paste's text, with its markers off.
  static func text(ofPaste bytes: Data) -> String {
    var text = bytes.starts(with: PromptInjection.pasteStart) ? bytes.dropFirst(PromptInjection.pasteStart.count) : bytes[...]
    if text.suffix(PromptInjection.pasteEnd.count).elementsEqual(PromptInjection.pasteEnd) { text = text.dropLast(PromptInjection.pasteEnd.count) }
    return String(decoding: text, as: UTF8.self)
  }

  /// What a Codex box draws for a paste: its text, or past `PromptInjection.codexInlinePasteLimit` its placeholder with the count of what went in. The box's rows are read against this (`CodexScreenReader`, CX8h).
  static func drawn(ofPaste bytes: Data) -> String {
    let pasted = text(ofPaste: bytes)
    return pasted.unicodeScalars.count > PromptInjection.codexInlinePasteLimit ? PromptInjection.codexPlaceholder(of: pasted) : pasted
  }

  /// This write's first word, from its first paste, and all it pasted, as the box draws it.
  private final class OwnWrite: @unchecked Sendable {
    private let lock = NSLock()
    private var firstWord: String?
    private var pasted: String?
    var word: String? { lock.withLock { firstWord } }
    var text: String? { lock.withLock { pasted } }
    func note(_ paste: Data) {
      lock.withLock {
        firstWord = firstWord ?? MonitorInjectionPane.firstWord(ofPaste: paste)
        pasted = (pasted ?? "") + MonitorInjectionPane.drawn(ofPaste: paste)
      }
    }
  }

  public func noteAutomationWrite(at time: Date) async { monitor.noteAutomationWrite(at: time) }
  public func noteBytesWentIn() async { monitor.noteBytesWentIn() }
  public func openBreaker(at time: Date, reason: String) async { monitor.openBreaker(at: time, reason: reason) }
  public func noteWriteLeftInBox(_ kind: WriteKind, at time: Date) async { monitor.noteWriteLeftInBox(kind, at: time) }

  public func watchRecord(_ id: UUID, markers: [String], since: Date) async {
    monitor.watchRecord(id, markers: markers, since: since)
  }

  public func endWatch(_ id: UUID) async { monitor.endWatch(id) }
}
