import Foundation
import SessionAllocation

enum CodexExitRolloutRead { case caughtUp, backlogged, uncertain }

/// Everything Corc reads from one live agent pane, folded (core-three I1b #1): the generation's
/// lines in the `signals.jsonl` spool (hooks and status line), the CLI's own file (the Claude transcript
/// the hooks name, or the Codex rollout the App finds open), the PTY output, and the user's own input
/// from the keystroke tap. It keeps the input state machine, the terminal modes, the context reading,
/// the version self-check, the owner's prompt proof and the injector's record watches. The App's
/// signals service keeps one per pane and drains it on a timer, before each user Enter (the spool
/// only), and under the injector's write lock before each write.
///
/// A value type: every `…ing` call returns the next value; the drains also return what they found.
/// Its only I/O is reading the files it tails.
public struct AgentPaneSignals: Sendable {
  public struct Configuration: Sendable, Equatable {
    /// The agent id the spool lines carry.
    public let agent: String
    public let generation: UInt64
    public let subscription: Subscription
    public let spoolPath: String
    /// When this generation's process started. What a CLI file holds from before it belongs to an
    /// earlier process (a resumed conversation): it is skipped.
    public let launchedAt: Date
    /// The CLI version read at launch (`--version`); the generation's own report replaces it.
    public let launchVersion: String?
    /// The Claude status line is chained for this launch (the self-check waits for a sample).
    public let expectsStatusLine: Bool
    /// This launch registered the team's hooks (`TeammateIdle`, `SubagentStop`; `AutomationLaunchArguments.Parts
    /// .teamHooks`): the launch's own fact, passed on by the App (review-anyver LOW-2). The region rule leans on their
    /// report hold (`ClaudeLeadRegion.reading`). Nil: what the launch's `--version` would have registered.
    public let hasTeamHooks: Bool

    public init(
      agent: String, generation: UInt64, subscription: Subscription, spoolPath: String, launchedAt: Date,
      launchVersion: String?, expectsStatusLine: Bool, hasTeamHooks: Bool? = nil
    ) {
      self.agent = agent
      self.generation = generation
      self.subscription = subscription
      self.spoolPath = spoolPath
      self.launchedAt = launchedAt
      self.launchVersion = launchVersion
      self.expectsStatusLine = expectsStatusLine
      self.hasTeamHooks = hasTeamHooks ?? SignalSupport.takesTeamHooks(launchVersion)
    }
  }

  /// How long before the launch a Claude transcript may have been created and still be this process's
  /// (clock granularity, a slow spawn). A Codex rollout goes by its records' stamps, with none.
  static let creationSkew: TimeInterval = 2
  /// How many prompt ids keep their owner proof for the transcript record that follows.
  static let promptProofLimit = 64
  /// How long a Claude prompt that looks typed waits for its transcript record to say who started its turn before
  /// it takes its Enter (V1j delta 1): the record lands 76–107 ms after a quick hook starts (V1j C1), 40–46 ms for
  /// a slash-command fire (lane-cl3c). Past this, the Enter goes to the prompt as it would have at once.
  static let originWaitSeconds: TimeInterval = 1
  /// How long it waits at most while the transcript is behind — more of it to read, or no file to read: the
  /// record lands at Claude's next write after the hook returns, and a timer drain reads 2 chunks a poll
  /// (review-cl3b round 2 LOW-A). Never longer: the hold always ends.
  static let originWaitBehindSeconds: TimeInterval = 5
  /// The Claude versions that queue a prompt typed while busy and run it as its own turn at that turn's end, its
  /// `UserPromptSubmit` and its Enter's match coming then (C0 R-C6). Later ones fold it into the turn at once.
  static let queueingVersions: Set<String> = ["2.1.293"]
  /// How long a running first turn's rollout may stay quiet before the "Automation paused" banner shows anyway (`noticeGate`).
  static let noticeQuietSeconds: TimeInterval = 600
  /// How many rollouts a Codex pane left keep where their reading stopped (review-cx4 S1).
  static let leftRolloutLimit = 4
  /// Codex writes a fork's copy of its parent's history in one batch, as it creates the file: a line
  /// stamped later than this after the file's first is no part of it (review-cx4 S2).
  static let forkCopySeconds: TimeInterval = 10
  static let forkCopyLostReason =
    "Corc may have missed a signal: it could not tell where a forked conversation's own records begin."
  static let stopWentOnReason = "A Stop hook kept Claude's turn going after Corc read its end."
  /// Claude `PreCompact.trigger` of a `/compact` the owner typed (V1m z5c); an automatic one says "auto".
  static let manualCompactionTrigger = "manual"

  public let configuration: Configuration
  public private(set) var machine: AgentInputStateMachine
  public private(set) var terminal = TerminalModeTracker()
  public private(set) var selfCheck: SignalSelfCheck
  /// The CLI version this generation reported itself: Claude's status line, Codex's `session_meta`.
  public private(set) var reportedVersion: String?
  /// The CLI's own file being tailed, once known.
  public private(set) var cliFilePath: String?
  /// What the Claude session runs with now: its model (status line) and permission mode (main-chain hooks), for a
  /// rotation's fresh session to keep (Chase's Q119).
  public private(set) var session = ClaudeSessionSettings()
  /// What the Codex session runs with now: its newest `turn_context` (Q119, CX8).
  public private(set) var codexSession = CodexSessionSettings()
  /// The owner's newest Enter into this Codex pane that no token count has come after (CX8's review, F3).
  private var codexEnterAwaitingCount: Date?
  /// The pane followed another rollout, and the next drain says so (`PaneSignalEvent.codexThreadSwitched`).
  private var isCodexThreadSwitchPending = false
  /// The Codex thread this pane follows, for the screen check (CT-122, review-cx9): whether the session has
  /// had a second thread (its rollout, earlier records included), and the thread's own name.
  public private(set) var codexThread = CodexThreadWatch() {
    didSet {
      machine = machine.seeingCodexSubAgents(codexThread.subAgentLiveness, dependents: codexThread.subAgentDependents).notingCodexActivity(at: codexThread.lastSubAgentFileChangeAt)
    }
  }
  /// The pane's Codex session has had a sub-agent, in any launch. The screen check reads the main conversation only from its label after
  /// one of this launch (`CodexThreadWatch.hasSubAgentThisLaunch`, #89); a cut row holds after any one that isn't positively V2.
  public var hasCodexSubAgent: Bool { codexThread.hasSubAgent }

  /// How long Codex's input box has been out of sight on this pane while it sat idle (A5, CX6).
  public private(set) var codexBox = CodexBoxWatch()
  /// The one write a Codex pane may take with its self-check still `.pending` went in (A4, CX6). Set when a write that got
  /// past its first byte ends (`InjectionPane.noteBytesWentIn`), so each later check of that same write still passes.
  /// For the generation: a Relaunch is a new one.
  private var isCodexFirstWriteSpent = false

  /// The same signals with what the pane's own reads found of its Codex thread (`CodexThreadFiles`, off the
  /// monitor's lock).
  func withCodexThread(_ thread: CodexThreadWatch) -> AgentPaneSignals {
    var next = self
    next.codexThread = thread
    return next
  }
  private var context: ContextReadingFold
  private var spool: JSONLTailer
  private let reader: SignalSpoolReader
  private var isSpoolLost = false
  private var cliFile: JSONLTailer?
  private var isCLIFileLost = false
  /// The last read of the CLI's own file stopped with more of it to read.
  private var isCLIFileBacklogged = false
  /// A gap after this turn began could conceal its end. Cleared only by a new named turn.
  private var isCodexExitTurnContinuous = true
  /// What the Codex rollout followed now has said of itself so far.
  private var rollout = RolloutRead()
  /// Rollouts this Codex pane followed before, oldest first, each with where its reading stopped.
  private var leftRollouts: [LeftRollout] = []
  private var turns = ClaudeTurnAssembler()
  private var proof = OwnerPromptProof()
  private var ownerPromptIDs: [(id: String, isOwner: Bool)] = []
  /// Which Claude turn each prompt id belongs to: a turn start counts once, whichever of its hook line and
  /// transcript record is read first (review-cl1b LOW-2), and a prompt with the running turn's id came
  /// mid-turn (V1j delta 2).
  private var promptTurns = ClaudePromptTurns()
  /// Claude prompts whose hook line looked typed and whose Enter waits for their transcript record to say
  /// who started their turn (V1j delta 1), oldest first.
  private var heldPrompts: [HeldPrompt] = []
  /// The Claude `Stop` read but not passed on yet, until word of its turn's end (V1l R1).
  private var stops = ClaudeStopConfirmation()
  /// The pane's newest `PreCompact` was the owner's own `/compact` (`trigger` "manual"): no turn of the pane
  /// runs around it, so nothing but its own request's failure says that it failed (V1m z5c).
  private var isCompactionManual = false
  private var watches: [UUID: RecordWatch] = [:]
  /// A Codex goal continuation started and its first user message is still to come: Codex's own
  /// template, whatever the record says (C0b2 delta 2).
  private var isContinuationOpening = false
  /// The Codex turn whose start said nothing of who began it, while no typed text has come in it. A
  /// goal's (or a daemon recovery's) own item before any typed text says Codex began it on its own,
  /// though its root is itself: a resume's goal turn, an owner's `/goal` turn (C0b3 delta 1).
  private var turnAwaitingInput: TurnAwaitingInput?

  private struct TurnAwaitingInput: Sendable {
    let turnID: String?
  }

  private struct HeldPrompt: Sendable, Equatable {
    let id: String
    let at: Date
    /// Its hook line's prompt event, sent when the hold ends, with its proof.
    let prompt: PanePrompt
  }

  private struct RolloutRead: Sendable {
    /// The next line read is the file's first: its own `session_meta`.
    var isAtFileStart = false
    /// The file's first line named the thread it was forked from: Codex's copy of that thread's history
    /// comes first, up to the fork's own `thread_settings_applied`.
    var forkCopy: ForkCopy?
    /// The newest record stamp read from the file.
    var lastStamp: Date?
    /// The running turn's newest `rate_limits` (CX5, D3): a limit's `task_complete` carries no reset, the token
    /// count just before it does. Cleared at each turn's start and end.
    var turnLimits: CodexRateLimits?
    /// The same small typed diagnostics the recorder may save. Keep their starts
    /// so a later source boundary excludes lines outside its 512 KB tail.
    var limitDiagnostics: [(start: UInt64, line: CodexLimitDiagnostic)] = []
    /// Already parsed limit lines from the active, identified turn only.
    var activeTurnID: String?
    var activeTurnLimitLines: [CodexLimitDiagnostic] = []
    /// The file's turn records so far (A4, CX6).
    var turnShape = CodexTurnShape()
    /// Who the running turn's own record says started it (CX8). Cleared at its end.
    var turnTrigger: CodexTurnTrigger?
    /// The newest turn is a goal's (G3, CX8): its record says so, or Codex began it on its own with a goal's item. The owner's own
    /// `/goal` change (set, pause, resume, clear) takes it back until the next goal turn starts.
    var isNewestTurnAGoals = false
  }

  private struct ForkCopy: Sendable {
    /// The fork's own thread id, from the file's first line: its own `thread_settings_applied` carries it.
    let threadID: String?
    /// The stamp of the file's first line, when Codex wrote the fork.
    let forkedAt: Date?
    var isHeld = false
  }

  private struct LeftRollout: Sendable {
    let path: String
    let tailer: JSONLTailer
    let read: RolloutRead
  }

  private struct RecordWatch: Sendable, Equatable {
    let markers: Set<String>
    let since: Date
    var recordedAt: Date?
  }

  public init(_ configuration: Configuration) {
    self.configuration = configuration
    codexThread = CodexThreadWatch(launchedAt: configuration.launchedAt)
    // The time with no activity counts from the launch: a resumed session's doubt may have no new record to start it (`CodexSubAgentDoubt`).
    machine = AgentInputStateMachine(subscription: configuration.subscription, generation: configuration.generation).notingCodexActivity(at: configuration.launchedAt)
    selfCheck = SignalSelfCheck(
      provider: configuration.subscription.provider, expectsStatusLine: configuration.expectsStatusLine)
    context = ContextReadingFold(provider: configuration.subscription.provider)
    // From the start: the spool spans generations (other generations' lines are skipped), and this
    // generation's `SessionStart` may already be on disk when the pane is first watched.
    spool = JSONLTailer(path: configuration.spoolPath, start: .beginning)
    reader = SignalSpoolReader(
      agent: configuration.agent, generation: configuration.generation, subscription: configuration.subscription)
  }

  public var provider: Provider { configuration.subscription.provider }

  /// The version writes are gated on: the generation's own report, else the one read at launch. The gate asks only
  /// whether Corc can read a Claude version, so the launch's `--version` serves until the pane reports. What keys
  /// on WHICH version — the team footer layout, the scroll inputs, the queueing of a prompt typed while busy — reads
  /// `reportedVersion` alone: the launch's is a cache that a Claude update leaves stale (corc's A2).
  public var cliVersion: String? { reportedVersion ?? configuration.launchVersion }

  // MARK: Drains

  /// Reads the spool and the CLI file and folds every line: to their ends, or — for a background
  /// refresh that must not hold its caller long — at most `maxReads` reads of each (a read is up to
  /// `JSONLTailer.defaultMaxReadBytes`); the next drain goes on from there.
  public func draining(
    now: Date, maxReads: Int = .max, preservingCLIFile: Bool = false
  ) -> (signals: AgentPaneSignals, events: [PaneSignalEvent]) {
    var next = self
    var events: [PaneSignalEvent] = []
    next.drainSpool(now: now, maxReads: maxReads, into: &events)
    next.drainCLIFile(now: now, maxReads: maxReads, preservingOriginalFile: preservingCLIFile, into: &events)
    next.endLapsedHolds(now: now, into: &events)
    return (next, events)
  }

  /// Reads the spool only (at most `maxReads` chunks): before a user Enter is recorded, so a dialog's
  /// signal is applied first.
  public func drainingSpool(now: Date, maxReads: Int = .max) -> (signals: AgentPaneSignals, events: [PaneSignalEvent]) {
    var next = self
    var events: [PaneSignalEvent] = []
    next.drainSpool(now: now, maxReads: maxReads, into: &events)
    return (next, events)
  }

  /// Reads the CLI file only: while the spool is being rolled and must not be read.
  public func drainingCLIFile(
    now: Date, maxReads: Int = .max, preservingOriginalFile: Bool = false
  ) -> (signals: AgentPaneSignals, events: [PaneSignalEvent]) {
    var next = self
    var events: [PaneSignalEvent] = []
    next.drainCLIFile(now: now, maxReads: maxReads, preservingOriginalFile: preservingOriginalFile, into: &events)
    next.endLapsedHolds(now: now, into: &events)
    return (next, events)
  }

  /// The App rolled the spool (`signals.jsonl` → `rolledTo`, §3.7) and waited past the hook's
  /// deadline: reads the old file's last lines, then follows the new file from its start.
  public func finishingSpoolRoll(
    rolledTo path: String, now: Date
  ) -> (signals: AgentPaneSignals, events: [PaneSignalEvent]) {
    var next = self
    var events: [PaneSignalEvent] = []
    let poll = spool.finishingRoll(rolledTo: path)
    next.spool = poll.tailer
    next.foldSpool(poll.events, now: now, into: &events)
    next.drainSpool(now: now, into: &events)
    return (next, events)
  }

  private mutating func drainSpool(now: Date, maxReads: Int = .max, into events: inout [PaneSignalEvent]) {
    for _ in 0..<max(1, maxReads) {
      let poll = spool.poll()
      spool = poll.tailer
      foldSpool(poll.events, now: now, into: &events)
      guard poll.hasMore else { break }
    }
  }

  private mutating func foldSpool(_ tail: [JSONLTailEvent], now: Date, into events: inout [PaneSignalEvent]) {
    for event in tail {
      switch event {
      case .line(let line):
        isSpoolLost = false
        foldSpoolLine(reader.read(line: line, now: now), now: now, into: &events)
      case .fileMissing:
        isSpoolLost = true
        apply(reader.signal(for: event, receivedAt: now), into: &events)
      case .gap, .reset:
        apply(reader.signal(for: event, receivedAt: now), into: &events)
      }
    }
  }

  private mutating func foldSpoolLine(_ entry: SpoolEntry, now: Date, into events: inout [PaneSignalEvent]) {
    switch entry {
    case .hook(let hook):
      selfCheck = selfCheck.observing(hook)
      // Before anything else of the line: a `Stop` may wait for word of its turn's end, but its hook batch was born (lane-mark8 item 2).
      machine = machine.notingHookRun(hook)
      // Only the pane's own main chain names its transcript and compacts its context: a line with an agent id
      // is a sub-agent's or a teammate's (review-install MUST-1), and so is an event only an agent sends.
      guard !hook.isAgentScoped else {
        return apply(subAgentSignal(of: hook), promptID: hook.promptID, source: .hook, into: &events)
      }
      if provider == .claude, let path = hook.transcriptPath, path != cliFilePath { follow(path) }
      session = session.noting(permissionMode: hook.permissionMode)
      if case .postCompact = hook.kind { context = context.applying(.claudeCompaction(postTokens: nil, at: hook.at)) }
      if case .preCompact(let trigger) = hook.kind { isCompactionManual = trigger == Self.manualCompactionTrigger }
      // A rotation reply is handed on as its line is read: a later `Stop` of its prompt may take this one's place.
      if case .stop(let end) = hook.kind, ReplyCapture.isRotationReply(end) { events.append(.stopReply(end, at: hook.at)) }
      apply(hook.signal, promptID: hook.promptID, source: .hook, into: &events)
    case .statusLine(let sample):
      selfCheck = selfCheck.observing(sample)
      if let version = sample.version { reportedVersion = version }
      session = session.noting(modelID: sample.modelID)
      context = context.applying(.statusLine(sample))
      machine = machine.noting(reading(now: sample.at))
      events.append(.statusLine(sample))
    case .unreadable, .otherAgent, .otherGeneration:
      apply(entry.signal(generation: configuration.generation, receivedAt: now), into: &events)
    }
  }

  /// The signal of a hook line with an agent id. One case is the pane's own (V1m z5c): a compaction's summary
  /// request runs under an agent id of its own, and when the owner's own `/compact` fails, that request's
  /// `StopFailure` is the only word that the compaction is over — no turn of the pane runs around it. So a
  /// failure with an agent id that called no tool before, while the pane compacts for a typed `/compact`, ends
  /// that compaction as a failed turn — of kind `other`, whatever its error: a line with an agent id never says
  /// the pane's context is full or its account at a limit (a teammate's first request could fail in the same
  /// moment). An automatic compaction runs inside a turn of the pane, which goes on or ends with its own
  /// signals: its request's failure ends nothing. In any other phase, and from any sub-agent that works, the
  /// failure is the sub-agent's own.
  private func subAgentSignal(of hook: ClaudeHookEvent) -> AgentSignal {
    let signal = hook.signal
    guard case .subAgent(let subAgent) = signal.kind, case .failed(let failure) = subAgent.event,
      machine.isCompacting, isCompactionManual, !machine.subAgents.hasUsedTools(subAgent.agentID)
    else { return signal }
    let failed = AgentSignal.Kind.turnFailed(TurnFailure(error: failure.error, kind: .other))
    return signal.with(kind: failed)
  }

  private mutating func drainCLIFile(
    now: Date, maxReads: Int, preservingOriginalFile: Bool = false, into events: inout [PaneSignalEvent]
  ) {
    if isCodexThreadSwitchPending {
      isCodexThreadSwitchPending = false
      events.append(.codexThreadSwitched)
    }
    guard var tailer = cliFile else { return }
    for _ in 0..<max(1, maxReads) {
      let wasWaiting = tailer.isWaitingForFile
      let poll = tailer.poll(preservingOriginalFile: preservingOriginalFile)
      tailer = poll.tailer
      cliFile = tailer
      if wasWaiting, !tailer.isWaitingForFile { rollout = RolloutRead(isAtFileStart: tailer.readStart == 0) }
      for (index, event) in poll.events.enumerated() {
        foldCLIFile(event, origin: poll.sources[index], readStart: tailer.readStart, now: now, into: &events)
      }
      isCLIFileBacklogged = poll.hasMore
      guard poll.hasMore else { break }
    }
  }

  private mutating func foldCLIFile(
    _ event: JSONLTailEvent, origin: JSONLSourceBoundary?, readStart: UInt64?, now: Date,
    into events: inout [PaneSignalEvent]
  ) {
    guard case .line(let line) = event else {
      if provider == .codex, rollout.activeTurnID != nil { isCodexExitTurnContinuous = false }
      if event == .fileMissing { isCLIFileLost = true }
      guard provider == .codex else { return }
      rollout.isAtFileStart = false
      // The tailer started over on another file, or a shorter one: what it reads next is that file's.
      if case .reset = event {
        rollout = RolloutRead(isAtFileStart: readStart == 0)
        events.append(.codexRolloutReset)
      }
      // The rollout is Codex's lifecycle source: a missed line may hide a turn's end or failure. The
      // Claude transcript adds facts the hooks also carry, so a gap there only marks its reading.
      apply(event.missedSignal(generation: configuration.generation, at: now, source: "rollout"), into: &events)
      return
    }
    isCLIFileLost = false
    switch provider {
    case .claude: foldTranscript(ClaudeTranscriptParser.parse(line: line), now: now, into: &events)
    case .codex: foldRolloutLine(CodexRolloutRecordParser.parse(line: line), raw: line,
      origin: origin, now: now, into: &events)
    }
  }

  private mutating func foldTranscript(_ record: ClaudeTranscriptRecord, now: Date, into events: inout [PaneSignalEvent]) {
    selfCheck = selfCheck.observing(record)
    switch record {
    case .assistant(let assistant):
      if let usage = assistant.usage {
        context = context.applying(.claudeTranscriptUsage(usage, at: assistant.at ?? now))
      }
    case .compactBoundary(let compaction):
      context = context.applying(.claudeCompaction(postTokens: compaction.postTokens, at: compaction.at ?? now))
    default:
      break
    }
    let promptID: String? =
      switch record {
      case .userPrompt(let prompt), .teammateMessage(let prompt): prompt.promptID
      default: nil
      }
    // Who started the turn of a prompt whose Enter is held: now known (V1j delta 1) — from its prompt record, or
    // from the record of the slash command a person typed (lane-cl3c).
    switch record {
    case .userPrompt(let prompt):
      if let promptID { endHold(of: promptID, isClaudes: prompt.isClaudeStarted, into: &events) }
    case .personCommand(let id?):
      endHold(of: id, isClaudes: false, into: &events)
    // Word of a waiting `Stop`'s turn (V1l R1): its end, before the transcript's turn goes out; or a Stop hook
    // that refused it — or refused one passed on unconfirmed, so that turn went on after all.
    case .turnDuration(let at):
      if let stop = stops.readingTurnDuration(at: at) { pass(stop, endedBy: now, into: &events) }
    case .stopHookFeedback(let id, let at?):
      guard stops.readingFeedback(promptID: id, at: at) == .passedStopWentOn else { break }
      let kind = AgentSignal.Kind.unrecognized(Self.stopWentOnReason)
      apply(AgentSignal(generation: configuration.generation, at: at, kind: kind), source: .transcript, into: &events)
    default:
      break
    }
    if case .userPrompt(let prompt) = record, prompt.isPersonTyped { correctOwnerPrompt(prompt) }
    apply(
      record.signal(generation: configuration.generation, subscription: configuration.subscription, receivedAt: now),
      promptID: promptID, source: .transcript, into: &events)
    let step = turns.adding(record)
    turns = step.assembler
    if let turn = step.turn { events.append(.turn(turn)) }
  }

  /// One rollout line, read as the file it is in (review-cx4 S2). Its first line is its own `session_meta`;
  /// one that names the thread it was forked from opens Codex's copy of that thread's history — every
  /// line re-stamped at the fork, old turns, limits, `session_meta` and the parent's own
  /// `thread_settings_applied` lines included — which is skipped up to the fork's own
  /// `thread_settings_applied`: the one whose thread is the file's (review-cx4 delta). A line in the copy
  /// that is no part of it (no stamp, or stamped well after the fork) holds the pane, stamped as that
  /// line: no line is ever read as live on a guess.
  private mutating func foldRolloutLine(
    _ line: CodexRolloutLine, raw: Data, origin: JSONLSourceBoundary?, now: Date,
    into events: inout [PaneSignalEvent]
  ) {
    let isFirstLine = rollout.isAtFileStart
    rollout.isAtFileStart = false
    if let origin {
      let tailStart = origin.endOffset > 512 * 1024 ? origin.endOffset - 512 * 1024 : 0
      rollout.limitDiagnostics.removeAll { $0.start < tailStart }
      if raw.count <= 16 * 1024, origin.endOffset >= UInt64(raw.count + 1),
        let line = CodexLimitDiagnostic.parsing(raw) {
        rollout.limitDiagnostics.append((origin.endOffset - UInt64(raw.count + 1), line))
        if rollout.limitDiagnostics.count > 12 { rollout.limitDiagnostics.removeFirst() }
      }
    }
    if let at = line.at { rollout.lastStamp = max(at, rollout.lastStamp ?? at) }
    if isFirstLine, case .sessionMeta(_, let threadID, .some(_), _) = line.record {
      rollout.forkCopy = ForkCopy(threadID: threadID, forkedAt: line.at)
    } else if var copy = rollout.forkCopy {
      if line.record.isThreadSettingsApplied, let own = copy.threadID,
        CodexRolloutRecordParser.threadSettingsOwner(line: raw) == own
      {
        rollout.forkCopy = nil
      } else {
        let isCopied = line.at.flatMap { at in copy.forkedAt.map { at <= $0.addingTimeInterval(Self.forkCopySeconds) } }
        if isCopied != true, !copy.isHeld {
          copy.isHeld = true
          rollout.forkCopy = copy
          // Stamped as the line, so a clean turn end after it — read in this drain too — clears it.
          let at = line.at ?? rollout.lastStamp ?? now
          apply(AgentSignal(generation: configuration.generation, at: at, kind: .unrecognized(Self.forkCopyLostReason)), into: &events)
        }
        return
      }
    }
    foldRollout(line, isFirstLine: isFirstLine,
      origin: origin?.withLimitLines(rollout.limitDiagnostics.map { $0.line }), now: now, into: &events)
    if case .tokenCount(let count) = line.record, count.rateLimits?.reachedType != nil,
      rollout.activeTurnID != nil, raw.count <= 16 * 1024,
      let filtered = CodexLimitDiagnostic.parsing(raw) {
      rollout.activeTurnLimitLines = Array((rollout.activeTurnLimitLines + [filtered]).suffix(12))
    }
  }

  private mutating func foldRollout(
    _ line: CodexRolloutLine, isFirstLine: Bool, origin: JSONLSourceBoundary?, now: Date,
    into events: inout [PaneSignalEvent]
  ) {
    // Read now, whatever time the record says: a record read late still shows the session is alive, and a clock can't let go early.
    machine = machine.notingCodexActivity(at: now)
    selfCheck = selfCheck.observing(line)
    let shape = rollout.turnShape.observing(line.record)
    rollout.turnShape = shape.shape
    if let finding = shape.finding { selfCheck = selfCheck.noting(finding) }
    if case .turnCompleted(let completion) = line.record, CodexTurnShape.isUnnamedLimitEnd(completion, limits: rollout.turnLimits) {
      selfCheck = selfCheck.noting(CodexTurnShape.limitEndWithNoError)
    }
    let at = line.at ?? now
    if let turnContext = line.turnContext { codexSession = codexSession.noting(turnContext) }
    // A tool call's window, by the record's own time only: one read late can't be placed by when it was read (lane-mark7 item 2).
    if let edge = line.toolCall, let stamp = line.at { machine = machine.notingCodexToolCall(edge, at: stamp) }
    switch line.record {
    case .sessionMeta(let version, _, _, let cwd):
      // Only the file's own: Codex reads only a rollout's first `session_meta` (review-cx4 S2).
      guard isFirstLine else { break }
      if let version { reportedVersion = version }
      // The folder the status line draws (round D): in memory only, for the screen check.
      codexThread = codexThread.withFolder(cwd)
    case .malformed:
      // An unreadable record can conceal an end or a replacement start. Only a fresh start restores exit proof.
      isCodexExitTurnContinuous = false
    case .tokenCount(let count):
      context = context.applying(.codexTokenCount(count, at: at))
      if count.windowTokens != nil, let enter = codexEnterAwaitingCount, at >= enter { codexEnterAwaitingCount = nil }
      // The newest says: a later count with no window full takes an earlier one back.
      if let limits = count.rateLimits { rollout.turnLimits = limits }
    case .compacted: context = context.applying(.codexCompaction(at: at))
    case .turnStarted(let turnID, _, let rootTurnID):
      isCodexExitTurnContinuous = true
      context = context.applying(.codexTurnStarted(at: at))
      rollout.turnLimits = nil
      rollout.activeTurnID = turnID
      rollout.activeTurnLimitLines = []
      // A turn whose root is another turn is a goal continuation, started with no input (C0b2 R5).
      isContinuationOpening = CodexRolloutLine.isContinuation(turnID: turnID, rootTurnID: rootTurnID)
      turnAwaitingInput = isContinuationOpening ? nil : TurnAwaitingInput(turnID: turnID)
      rollout.turnTrigger = line.turnTrigger
      rollout.isNewestTurnAGoals = line.turnTrigger == .goal || isContinuationOpening
      if rollout.isNewestTurnAGoals { events.append(.codexGoalTurnStarted) }
    case .goalCommand:
      rollout.isNewestTurnAGoals = false
    case .userMessage(let text, let isContextItem):
      // Its opening message is never the owner's prompt: an owner's steer can only come after it.
      if isContinuationOpening {
        isContinuationOpening = false
        return
      }
      if let awaiting = turnAwaitingInput, !isContextItem || CodexContextItem.opensTurnOnItsOwn(text: text) {
        turnAwaitingInput = nil
        if isContextItem { return noteTurnStartedOnItsOwn(awaiting, at: at, into: &events) }
      }
    case .turnCompleted, .turnAborted:
      turnAwaitingInput = nil
    case .subAgentThread:
      codexThread = codexThread.notingSubAgent(line.subAgentLife, at: line.at)
    default: break
    }
    apply(
      compactionNamed(
        line.signal(
          generation: configuration.generation, subscription: configuration.subscription, receivedAt: now,
          turnLimits: rollout.turnLimits))?.with(rolloutSource: origin),
      source: .rollout, into: &events)
    // A turn's end closes what its token counts said (CX5, D3): a later turn's limit never takes an older reset.
    switch line.record {
    case .turnCompleted, .turnAborted:
      rollout.turnLimits = nil
      rollout.activeTurnID = nil
      rollout.activeTurnLimitLines = []
      rollout.turnTrigger = nil
    default: break
    }
  }

  /// A Codex compaction, with what its running turn's own record says of it (Q117, CX8): in a goal's turn it counts for nothing (G3); in a turn a prompt started, it is
  /// Codex's own. Any other signal, and a turn with no such word (0.164's `/compact`, any turn of 0.161), as it came: that turn's end decides.
  private func compactionNamed(_ signal: AgentSignal?) -> AgentSignal? {
    guard let signal, case .compactionFinished(let tokens, _, _, _) = signal.kind else { return signal }
    let kind: AgentSignal.Kind
    if rollout.isNewestTurnAGoals {
      kind = .compactionFinished(postTokens: tokens, isDuringGoal: true)
    } else if rollout.turnTrigger?.makesACompactionTheCLIs == true {
      kind = .compactionFinished(postTokens: tokens, isCLIsOwn: true)
    } else {
      return signal
    }
    return signal.with(kind: kind)
  }

  /// The turn is Codex's own after all: its start again, now saying so (`isContinuation`), stamped with
  /// the item that told. Every reader of a turn start takes the same turn once (the machine keeps its
  /// open turns by id; the rotation's fold starts a turn once).
  private mutating func noteTurnStartedOnItsOwn(
    _ turn: TurnAwaitingInput, at: Date, into events: inout [PaneSignalEvent]
  ) {
    rollout.isNewestTurnAGoals = true
    events.append(.codexGoalTurnStarted)
    let kind = AgentSignal.Kind.turnStarted(turnID: turn.turnID, isContinuation: true)
    apply(AgentSignal(generation: configuration.generation, at: at, kind: kind), source: .rollout, into: &events)
  }

  /// Applies one lifecycle signal; a prompt also gets its owner proof, its record watches and an event. A
  /// Claude `Stop` waits for word of its turn's end first (`ClaudeStopConfirmation`, V1l R1): it applies only
  /// once that turn is known to be over, and a signal that confirms it applies after it.
  private mutating func apply(
    _ signal: AgentSignal?, promptID: String? = nil, source: PanePrompt.Source = .hook,
    into events: inout [PaneSignalEvent]
  ) {
    guard let signal, signal.generation == configuration.generation else { return }
    if provider == .claude {
      let step = stops.reading(signal, promptID: promptID, source: source, hasTranscript: cliFile != nil)
      if let confirmed = step.confirmed { pass(confirmed, endedBy: signal.at, into: &events) }
      if step.isHeld { return }
    }
    pass(signal, promptID: promptID, source: source, into: &events)
  }

  /// Applies a `Stop` that waited, now that its turn is known to be over by `time` (`notingTurnEndConfirmed`).
  private mutating func pass(_ stop: ClaudeStopConfirmation.Stop, endedBy time: Date, into events: inout [PaneSignalEvent]) {
    pass(stop.signal, promptID: stop.promptID, source: .hook, into: &events)
    machine = machine.notingTurnEndConfirmed(at: max(time, stop.signal.at))
  }

  /// Applies one lifecycle signal now. A Claude prompt is read by its turn's prompt id first
  /// (`ClaudePromptTurns`): a second report of a turn start applies nothing, and a prompt that came mid-turn
  /// applies as one (V1j delta 2).
  private mutating func pass(
    _ signal: AgentSignal, promptID: String?, source: PanePrompt.Source, into events: inout [PaneSignalEvent]
  ) {
    let applied: AgentSignal
    switch promptTurns.reading(signal) {
    case .apply(let read), .midTurn(let read):
      applied = read
    case .secondReport:
      return
    case .startedByClaude(let read, let startedAt, let isOpen):
      // Its line looked typed; its record says Claude started it: while it runs, it is Claude's own work.
      if isOpen { machine = machine.notingTurnStartedOnItsOwn(at: startedAt) }
      applied = read
    }
    let holdsEnter = holdsEnter(applied)
    let before = machine.lastSubmission
    machine = machine.applying(applied, holdsEnter: holdsEnter)
    promptTurns.noting(applied, promptID: promptID)
    events.append(.signal(applied))
    let markers: [String]
    switch applied.kind {
    case .promptSubmitted(_, let found), .promptRecorded(let found), .midTurnPrompt(_, let found, false): markers = found
    case .goalCommand: return noteGoalCommand(at: applied.at)
    default: return
    }
    var isOwner = false
    if let submission = machine.lastSubmission, submission != before {
      isOwner = proof.isOwners(submission)
      // A prompt that came mid-turn has no record of its own: the only record with its turn's id is the
      // turn's own prompt's, which takes that prompt's proof (V1j delta 2).
      if let promptID, !Self.isMidTurn(applied) { rememberProof(promptID, isOwner: isOwner) }
    } else if let promptID {
      isOwner = ownerPromptIDs.last { $0.id == promptID }?.isOwner ?? false
    }
    let prompt = PanePrompt(
      generation: applied.generation, at: applied.at, markers: markers, promptID: promptID, source: source,
      isOwnerProven: isOwner)
    noteRecord(prompt)
    guard holdsEnter, let promptID else { return events.append(.prompt(prompt)) }
    heldPrompts.append(HeldPrompt(id: promptID, at: applied.at, prompt: prompt))
  }

  private static func isMidTurn(_ signal: AgentSignal) -> Bool {
    if case .midTurnPrompt = signal.kind { return true }
    return false
  }

  /// Whether `signal`, a Claude turn start that looks typed, holds its Enter until its transcript record
  /// says who started the turn (V1j delta 1): whenever it would take one. A cron can fire at any idle moment, so
  /// no window before it makes an Enter the prompt's own (review-cl3b SHOULD-1: a fire 0.3 s after an owner's
  /// Enter that sent nothing took it, proven the owner's) — nor does the turn the Enter was typed in: a cron that
  /// came due during that turn fires right at its end, while such an Enter is still fresh (`DraftTracker`), and
  /// since 2.1.295 no prompt of the owner's is left to take it then (a prompt typed while busy goes into that turn
  /// at once, V1i N(b)). Only a CLI that queues it (`queueingVersions`) starts its turn there with that Enter. The
  /// owner's own prompt is proven with its record, ~0.1 s after its start.
  private func holdsEnter(_ signal: AgentSignal) -> Bool {
    guard provider == .claude, case .promptSubmitted(.some, _) = signal.kind,
      let enter = machine.enterMatch(forSubmissionAt: signal.at)
    else { return false }
    return !enter.wasMidTurn || !Self.queueingVersions.contains(CLIVersion.normalized(reportedVersion) ?? "")
  }

  /// Ends the hold of prompt `id`'s Enter (V1j delta 1). `isClaudes`: its record says Claude started the
  /// turn — a cron fire — and the Enter goes back untaken; else (a person, or no word in time) the prompt
  /// takes it, as it would have at once. Its hook line's prompt event goes out now, with its proof.
  private mutating func endHold(of id: String, isClaudes: Bool, into events: inout [PaneSignalEvent]) {
    guard let index = heldPrompts.firstIndex(where: { $0.id == id }) else { return }
    let held = heldPrompts.remove(at: index)
    let before = machine.lastSubmission
    machine = machine.endingEnterHold(of: held.at, isTaken: !isClaudes)
    var isOwner = false
    if let submission = machine.lastSubmission, submission != before { isOwner = proof.isOwners(submission) }
    rememberProof(id, isOwner: isOwner)
    let prompt = held.prompt
    events.append(
      .prompt(
        PanePrompt(
          generation: prompt.generation, at: prompt.at, markers: prompt.markers, promptID: prompt.promptID,
          source: prompt.source, isOwnerProven: isOwner)))
  }

  /// The holds whose record did not come within `originWaitSeconds` end as they would have begun: the
  /// prompt takes its Enter (fail closed, as before V1j). Then a `Stop` that may wait no longer for word of its
  /// turn's end passes on as it always did (`ClaudeStopConfirmation.lapsed`): run after the transcript's read,
  /// so a file that only now appeared counts as one the pane can read.
  private mutating func endLapsedHolds(now: Date, into events: inout [PaneSignalEvent]) {
    let wait = isTranscriptBehind ? Self.originWaitBehindSeconds : Self.originWaitSeconds
    for held in heldPrompts where now.timeIntervalSince(held.at) > wait {
      endHold(of: held.id, isClaudes: false, into: &events)
    }
    let canReadTranscript = cliFile.map { !$0.isWaitingForFile && !isCLIFileLost } ?? false
    if let stop = stops.lapsed(now: now, canReadTranscript: canReadTranscript, isExited: machine.state == .exited) {
      pass(stop, endedBy: now, into: &events)
    }
    // A teammate's report that no record has shown by its bound (review-cl5d S5): read after the transcript, so
    // a record that landed by now has been read. A file that is not there or lost holds no record to wait for.
    machine = machine.endingReportWait(now: now, isTranscriptCaughtUp: !isCLIFileBacklogged)
  }

  /// The transcript can't have said yet who started a held prompt's turn: its file is not there (yet, or any
  /// more), or its last read stopped with more to read. With none followed (a hook line that named none), no
  /// record can come: the plain wait stands.
  private var isTranscriptBehind: Bool {
    guard let cliFile else { return false }
    return cliFile.isWaitingForFile || isCLIFileLost || isCLIFileBacklogged
  }

  /// A prompt the hook read as a completion turn — its shape is Claude's — whose transcript record says a
  /// person typed it is the owner's after all (review-cl1b LOW-1): it takes its Enter now, and its proof
  /// waits for the record's own prompt event. Once per prompt.
  private mutating func correctOwnerPrompt(_ prompt: ClaudeUserPrompt) {
    guard let id = prompt.promptID, let automaticAt = promptTurns.automaticStart(of: id) else { return }
    promptTurns.notingPersonTyped(id)
    let before = machine.lastSubmission
    machine = machine.recordingOwnerSubmission(at: automaticAt)
    if let submission = machine.lastSubmission, submission != before {
      rememberProof(id, isOwner: proof.isOwners(submission))
    }
  }

  private mutating func rememberProof(_ promptID: String, isOwner: Bool) {
    ownerPromptIDs.append((promptID, isOwner))
    if ownerPromptIDs.count > Self.promptProofLimit { ownerPromptIDs.removeFirst() }
  }

  /// Codex's own record that a `/goal` went in (its `user.goal` item): the record of a goal's resume, which holds no marker and no prompt (CX5). Only a watch for it takes it.
  private mutating func noteGoalCommand(at: Date) {
    for (id, watch) in watches where watch.recordedAt == nil && at >= watch.since && watch.markers == [PromptLine.goalCommandMarker] {
      watches[id]?.recordedAt = at
    }
  }

  private mutating func noteRecord(_ prompt: PanePrompt) {
    let found = Set(prompt.markers)
    for (id, watch) in watches where watch.recordedAt == nil && prompt.at >= watch.since {
      if watch.markers.isSubset(of: found) { watches[id]?.recordedAt = prompt.at }
    }
  }

  // MARK: The CLI's own file

  /// Tails the CLI's own file from now on: the Codex rollout the App found open (the Claude transcript
  /// is followed from the hooks' `transcript_path`).
  ///
  /// A Codex rollout is read from its first record stamped at or after `recordsFrom`, and never from
  /// before the launch, with no allowance before it: what an earlier process wrote — a resumed
  /// conversation's history, a turn it left open, a quick relaunch's last `task_complete` — never
  /// counts (review-cxw L4), while what this process wrote is read whenever the App finds the file: a
  /// resume's goal turn 0.74 s after the launch, a prompt typed in its first seconds (C0b3 delta 2).
  /// Another rollout replaces the followed one when Codex switched threads in the same process (`/new`,
  /// `/clear`, `/resume`, `/fork`; review-pol2 LOW-3): the App passes when it last saw that file not
  /// open, so only what the process wrote since counts. The old thread's context reading and turn
  /// opening go with it; the input state goes on (whatever held still holds until a turn ends). Back on
  /// a rollout it left — one of its last `leftRolloutLimit` — the pane reads on from where it stopped,
  /// by bytes: nothing read twice (review-cx4 S1). That holds while the App has not seen the file closed
  /// since the pane last read it; once it has, another process may have written it meanwhile, and it is
  /// read from `recordsFrom` again. The path naming another file, or a shorter one, starts it over.
  ///
  /// A Claude transcript created before this generation launched is a resumed conversation: its history
  /// is skipped (the last usage sample is read from its end); one that is new — or not there yet — is
  /// read from its start. `creationDate`: the file's creation time, nil when it can't be read.
  public func followingCLIFile(
    _ path: String, recordsFrom: Date? = nil,
    creationDate: (String) -> Date? = AgentPaneSignals.fileCreationDate
  ) -> AgentPaneSignals {
    var next = self
    if provider == .codex {
      next.followRollout(path, recordsFrom: recordsFrom)
    } else {
      next.follow(path, creationDate: creationDate)
    }
    return next
  }

  public static func fileCreationDate(_ path: String) -> Date? {
    (try? FileManager.default.attributesOfItem(atPath: path))?[.creationDate] as? Date
  }

  private mutating func followRollout(_ path: String, recordsFrom: Date?) {
    guard path != cliFilePath else { return }
    if let followed = cliFilePath {
      context = ContextReadingFold(provider: provider)
      codexSession = CodexSessionSettings()
      isCodexThreadSwitchPending = true
      isContinuationOpening = false
      turnAwaitingInput = nil
      if let cliFile { leave(followed, tailer: cliFile) }
    }
    let from = max(configuration.launchedAt, recordsFrom ?? configuration.launchedAt)
    codexThread = codexThread.following(path)
    let left = leftRollouts.first { $0.path == path }
    leftRollouts.removeAll { $0.path == path }
    cliFilePath = path
    isCLIFileLost = false
    if let left, let last = left.read.lastStamp, last >= from {
      cliFile = left.tailer.resuming(start: .recordsFrom(from))
      rollout = left.read
    } else {
      cliFile = JSONLTailer(path: path, start: .recordsFrom(from))
      rollout = RolloutRead()
    }
  }

  /// Keeps where the reading of `path` stopped; the oldest left one goes past `leftRolloutLimit`.
  private mutating func leave(_ path: String, tailer: JSONLTailer) {
    leftRollouts.removeAll { $0.path == path }
    leftRollouts.append(LeftRollout(path: path, tailer: tailer, read: rollout))
    if leftRollouts.count > Self.leftRolloutLimit { leftRollouts.removeFirst(leftRollouts.count - Self.leftRolloutLimit) }
  }

  private mutating func follow(_ path: String, creationDate: (String) -> Date? = AgentPaneSignals.fileCreationDate) {
    let created = creationDate(path)
    let isEarlier = created.map { $0 < configuration.launchedAt.addingTimeInterval(-Self.creationSkew) } ?? false
    cliFilePath = path
    cliFile = JSONLTailer(path: path, start: isEarlier ? .end : .beginning)
    isCLIFileLost = false
    isCLIFileBacklogged = false
    turns = ClaudeTurnAssembler()
    guard isEarlier, provider == .claude, case .found(let record) = ClaudeTranscriptParser.lastUsage(inFileAt: path),
      let usage = record.usage
    else { return }
    context = context.applying(.claudeTranscriptUsage(usage, at: record.at ?? configuration.launchedAt))
  }

  // MARK: The pane itself

  /// PTY output, stamped with the time it was read from the PTY; `sequence`: its frame's number (cl5b).
  public func feedingOutput(_ bytes: Data, at time: Date, sequence: UInt64? = nil) -> AgentPaneSignals {
    var next = self
    next.terminal = terminal.feeding(bytes, at: time, sequence: sequence)
    return next
  }

  /// Output was lost before it was read (the scrollback dropped it): the terminal modes and the screen
  /// cannot be trusted, so the pane holds until the next clean turn end.
  public func notingMissedOutput(at time: Date) -> AgentPaneSignals {
    var next = self
    next.machine = machine.applying(
      AgentSignal(
        generation: configuration.generation, at: time,
        kind: .unrecognized("Corc may have missed a signal: it lost some of the session's output.")))
    return next
  }

  /// A key, paste or drop (`isSubmitKey` false) or a typed Enter from the keystroke tap. Stamp it
  /// before the bytes reach the PTY, so it is never stamped after the prompt it sends. `isTextEdit`: it only
  /// typed or erased text (lane-rsafe). `isSendNow`: Claude's send-now chord, an Enter in a Claude pane
  /// (lane-sendnow, `AgentInputStateMachine.recordingUserInput`). `isChordPrefix`: Ctrl-X, which types nothing: a key to
  /// the draft, never a typed key to the owner's proof (review-sendnow MUST-2). `codexLook`: a Codex pane's screen as the key went
  /// in (CX3): a key at an overlay is a dialog key, and no typed key to the owner's proof either.
  public func recordingUserInput(
    isSubmitKey: Bool, isSendNow: Bool = false, isChordPrefix: Bool = false, isTextEdit: Bool = false,
    codexLook: CodexOverlayLook? = nil, at time: Date
  ) -> AgentPaneSignals {
    var next = self
    let isDialogKey = machine.dialogKeyKind(codexLook, at: time) != nil
    next.machine = machine.recordingUserInput(
      at: time, isSubmitKey: isSubmitKey, isSendNow: isSendNow, isTextEdit: isTextEdit, codexLook: codexLook)
    if !isDialogKey, !isSubmitKey, !isChordPrefix, !(isSendNow && provider == .claude) { next.proof.userInput(at: time) }
    if provider == .codex, isSubmitKey, !isDialogKey { next.codexEnterAwaitingCount = time }
    return next
  }

  /// A look at a Codex pane's screen (the signals service's watch, each key): an overlay shown or gone is a signal like any other,
  /// handed on. A Claude pane's look says nothing.
  public func notingCodexLook(_ look: CodexOverlayLook, at time: Date) -> (signals: AgentPaneSignals, events: [PaneSignalEvent]) {
    guard let kind = machine.needsScreenDialogSignal(for: look.reading) else { return (self, []) }
    var next = self
    var events: [PaneSignalEvent] = []
    next.apply(AgentSignal(generation: configuration.generation, at: time, kind: kind), into: &events)
    return (next, events)
  }

  /// A write ended with some of its bytes in: a Codex pane's one write with its self-check `.pending` is spent (A4, CX6).
  public func notingBytesWentIn() -> AgentPaneSignals {
    var next = self
    next.isCodexFirstWriteSpent = true
    return next
  }

  /// What Codex's screen reads as now, for how long its input box has been out of sight (A5, CX6).
  public func notingCodexScreen(_ reading: CodexScreenReading, at time: Date) -> AgentPaneSignals {
    var next = self
    let isIdle = if case .atPrompt = machine.state { machine.turnSettle(now: time) == .settled } else { false }
    next.codexBox = codexBox.noting(reading, isIdleAndSettled: isIdle, at: time)
    return next
  }

  /// The Mac woke from sleep: for a Codex pane's doubt that is activity, as a record is (`CodexSubAgentDoubt`).
  public func notingWake(at time: Date) -> AgentPaneSignals {
    var next = self
    next.machine = machine.notingCodexActivity(at: time)
    return next
  }

  /// Corc is about to write into the pane: no prompt before this counts as the owner's.
  public func notingAutomationWrite(at time: Date) -> AgentPaneSignals {
    var next = self
    next.proof.automationWrite(at: time)
    next.machine = machine.notingAutomationWrite(at: time)
    return next
  }

  /// A look at the pane's input box: a settled read of Codex's idle main box answers an unseen Enter for good (`AgentInputStateMachine.notingBoxLook`).
  public func notingBoxLook(_ look: ClaudeBoxLook) -> AgentPaneSignals {
    var next = self
    next.machine = machine.notingBoxLook(look, terminal: terminal)
    return next
  }

  /// The pane's process exited (review-i1b B9): a CLI that dies with no `SessionEnd` must not read as
  /// sitting at its prompt. Applied once.
  public func notingExit(at time: Date) -> AgentPaneSignals {
    guard machine.state != .exited else { return self }
    var next = self
    next.machine = machine.applying(
      AgentSignal(generation: configuration.generation, at: time, kind: .sessionEnded(reason: "process exited")))
    return next
  }

  /// The exact Codex turn still open in the followed rollout, with only its already filtered
  /// token-count limit lines. Nil for an unnamed or ended turn and for every other provider.
  public var codexUnresolvedTurnLimitLines: (turnID: String, lines: [String])? {
    guard configuration.subscription.provider == .codex, let id = rollout.activeTurnID, UUID(uuidString: id) != nil,
      isCodexExitTurnContinuous, !rollout.activeTurnLimitLines.isEmpty else { return nil }
    return (id, rollout.activeTurnLimitLines.map(\.line))
  }

  /// Whether a confirmed exit's followed rollout has been read through a whole-line EOF. A failed
  /// read or an unfinished final line cannot prove that an unseen task_complete is absent.
  var codexExitRolloutRead: CodexExitRolloutRead {
    guard let cliFile, !cliFile.isWaitingForFile, !cliFile.isFileLost,
      !cliFile.lastPollReadFailed else { return .uncertain }
    if isCLIFileBacklogged { return .backlogged }
    return cliFile.hasPartialLine || !cliFile.hasIntactReadPrefix() ? .uncertain : .caughtUp
  }

  /// A first post-exit follow would run the rollout's reverse timestamp search under the monitor
  /// lock. With no prior file observation, the exit diagnostic has no safe turn boundary.
  var hasOpenedCodexRollout: Bool { cliFile?.isWaitingForFile == false }

  func notingWriteLeftInBox(_ kind: WriteKind, at time: Date) -> AgentPaneSignals {
    var next = self
    next.machine = machine.notingWriteLeftInBox(kind, at: time)
    return next
  }

  public func openingBreaker(at time: Date, reason: String) -> AgentPaneSignals {
    var next = self
    next.machine = machine.openingBreaker(at: time, reason: reason)
    return next
  }

  // MARK: The rotation's look

  /// The rotation's look before it retires this pane's CLI (C0b2 R5, review-install MUST-1, review-rot4):
  /// the machine's own answer (`AgentInputStateMachine.turnSettle`) and, for a Claude pane, whether its main
  /// chain did or learned anything after the handoff was taken. Once a handoff is taken, anything the
  /// predecessor does after it makes that handoff stale — and a turn can start with no prompt (a teammate's
  /// idle notice, V1n) and END again before the look, leaving no turn open to see. So any main-chain signal
  /// newer than the mark is `activitySinceHandoff`: a prompt, a tool line, a `Stop` that passed, a `Stop` that
  /// still waits for word of its turn's end. Not a sub-agent's hook line (the machine keeps none of those),
  /// and not an idle or sign-in notice. The answered `Stop` itself, still waiting for its confirmation, is no
  /// activity: the look waits it out (`settling`). A written handoff whose answered turn end can't be found
  /// among the pane's recent signals can't be placed: activity (fail closed). Codex: the machine's answer.
  public func turnSettle(now: Date, since handoff: HandoffMark) -> TurnSettle {
    let settle = machine.turnSettle(now: now)
    guard provider == .claude, settle != .backgroundTaskTurnRunning, machine.state != .exited else { return settle }
    let waiting = stops.waiting?.signal
    // By its stamp, never by its place: a record that lands while a `Stop` waits is applied before that `Stop`.
    let hasActivity = { (mark: Date) in
      machine.recentSignals.contains { $0.at > mark && !Self.saysNothingOfTheMainChain($0.kind) }
    }
    switch handoff {
    case .built(let at):
      let isWaitingNewer = waiting.map { $0.at > at && !Self.saysNothingOfTheMainChain($0.kind) } ?? false
      return isWaitingNewer || hasActivity(at) ? .activitySinceHandoff : settle
    case .reply(let nonce):
      let marker = nonce.lowercased()
      // The answered turn end is the FIRST that holds the nonce: a later reply that repeats the markers — an
      // updated handoff after a teammate's report — is activity, and the captured handoff is the old one.
      let answered = machine.recentSignals.first { Self.reply(of: $0, holds: marker) }
      if let waiting {
        // A `Stop` that waits is the answered one only when it holds the nonce and no applied turn end does.
        guard answered == nil, Self.reply(of: waiting, holds: marker) else { return .activitySinceHandoff }
        if hasActivity(waiting.at) { return .activitySinceHandoff }
        let remaining = waiting.at.addingTimeInterval(ClaudeStopConfirmation.confirmSeconds).timeIntervalSince(now)
        return .settling(max(Self.shortestSettle, remaining))
      }
      guard let answered else { return .activitySinceHandoff }
      return hasActivity(answered.at) ? .activitySinceHandoff : settle
    }
  }

  /// The owner pressed Enter in this Codex pane, and no token count has come since (CX8's review, F3). Codex writes nothing for `/new`, and an in-place `/resume` keeps the old file
  /// followed for a minute or more, so the reading may be another thread's: it drives no rotation until a turn's count arrives. A `/status` at 90 % just waits for the next turn.
  public var isCodexEnterAwaitingCount: Bool { codexEnterAwaitingCount != nil }

  /// A goal drives this Codex session now (G3, CX8): its newest turn is a goal's, and that turn runs or has just ended, so the next one may
  /// be on its way. A goal starts its next turn within milliseconds. So a pane that sits idle past the settle window has no goal driving it,
  /// whatever ended it: Codex writes no record when the model finishes a goal, or for `/goal clear`.
  public func isCodexGoalDriven(now: Date) -> Bool {
    guard provider == .codex, rollout.isNewestTurnAGoals else { return false }
    switch machine.turnSettle(now: now) {
    case .turnRunning, .settling: return true
    case .settled, .backgroundTaskTurnRunning, .activitySinceHandoff: return false
    }
  }

  /// The shortest wait the look gives a `Stop` that is about to lapse.
  static let shortestSettle: TimeInterval = 0.1

  /// A clean turn end whose reply holds `marker` (a lowercased nonce).
  private static func reply(of signal: AgentSignal, holds marker: String) -> Bool {
    guard case .turnEnded(let end) = signal.kind else { return false }
    return end.replyMarkers.contains(marker)
  }

  /// Signals that say nothing of what the pane's own main chain did: Claude's idle notice (about 60 s after
  /// every turn end) and a sign-in notice. A sub-agent's line never reaches the machine's recent signals.
  private static func saysNothingOfTheMainChain(_ kind: AgentSignal.Kind) -> Bool {
    AgentInputStateMachine.saysNothingOfTheMainChain(kind)
  }

  // MARK: Record watches (A11, §3.4 breaker)

  /// Watches for the agent's own record of a prompt holding every one of `markers`, recorded at or
  /// after `since` (Claude's `UserPromptSubmit` or transcript user record; a Codex rollout user
  /// message). Unlike `recentSignals`, a watch sees every prompt, however busy the pane.
  public func watchingRecord(_ id: UUID, markers: [String], since: Date) -> AgentPaneSignals {
    var next = self
    next.watches[id] = RecordWatch(markers: Set(markers.map { $0.lowercased() }), since: since)
    return next
  }

  /// When the watched prompt was recorded; nil while it was not.
  public func recordedAt(_ watch: UUID) -> Date? {
    watches[watch]?.recordedAt
  }

  public func endingWatch(_ watch: UUID) -> AgentPaneSignals {
    var next = self
    next.watches[watch] = nil
    return next
  }

  // MARK: Readings and gates

  /// The context reading as of `now` (stale when its source file was lost or the agent works with no
  /// new sample). A reading is exact only once this generation's self-check saw what it rests on, with no finding
  /// (`SignalSelfCheck.exactReadCaveat`); else it is Corc's estimate, with that caveat.
  public func reading(now: Date) -> ContextReading {
    var current = context.reading
    if let caveat = selfCheck.exactReadCaveat { current = current.noting(caveat) }
    let isSourceLost: Bool
    switch current.source {
    case .claudeStatusLine: isSourceLost = isSpoolLost
    case .claudeTranscript, .codexTokenCount: isSourceLost = isCLIFileLost
    case .claudeCompaction, .none: isSourceLost = false
    }
    return current.aged(now: now, isWorking: machine.state == .working, isSourceLost: isSourceLost)
  }

  /// The write gate of this generation (A17, Chase's 2026-10-23 ruling): its CLI version's (every version Corc can read;
  /// Codex only with its writes on), then its own self-check — a `.failed` one holds every write, with its findings
  /// (lane-anyver P5). A pending one holds nothing on Claude. On Codex it holds once this generation has seen a turn or its
  /// one write went (A4, CX6): that write is what starts the first turn, and its records then prove the contract, so a plain
  /// idle pane can take it. Any later write needs `.passed`.
  public func writeGate(_ support: SignalSupport) -> WriteGate {
    let gate = support.writeGate(provider: provider, version: cliVersion)
    guard gate.isAllowed else { return gate }
    switch selfCheck.result {
    case .failed(let findings):
      return .paused(.contractChanged(provider, version: CLIVersion.normalized(reportedVersion), findings: findings))
    case .pending(let waiting) where provider == .codex && (selfCheck.hasSeenCodexTurn || isCodexFirstWriteSpent):
      return .paused(.selfCheckWaiting(provider, waitingFor: waiting))
    case .pending, .passed:
      return gate
    }
  }

  /// The gate as the "Automation paused" banner shows it: no banner for what a running turn's own records are about to
  /// prove, on every first turn of every Codex session. Only that wait, and only while it looks like a healthy turn: one
  /// running, at most one open in the file, and a line from the file within `noticeQuietSeconds`. A renamed `task_complete`
  /// keeps a pane "working" for good, so past those the banner shows. Words only: the verdict reads `writeGate`, which still
  /// holds, so a wrong guess here costs a banner, never a write.
  public func noticeGate(_ support: SignalSupport, now: Date) -> WriteGate {
    let gate = writeGate(support)
    guard case .paused(.selfCheckWaiting) = gate, isTurnProvingItself(now: now) else { return gate }
    return .allowed
  }

  private func isTurnProvingItself(now: Date) -> Bool {
    guard machine.turnSettle(now: now) == .turnRunning, rollout.turnShape.openTurnCount <= 1, let last = rollout.lastStamp else {
      return false
    }
    return now.timeIntervalSince(last) <= Self.noticeQuietSeconds
  }
}

#if DEBUG
extension AgentPaneSignals {
  /// Debug ▸ Simulate on a Codex pane: rollout lines folded as if the tailer had read them from the pane's
  /// own rollout file, by the same fold (`foldRolloutLine`): the self-check, the turn shape, the limit's
  /// window and reset, the machine. Nothing is written to Codex's file. The file's own start flag is kept,
  /// so its real first line (`session_meta`) still reads as the first. Debug builds only.
  public func foldingSimulatedRollout(
    _ lines: [Data], now: Date
  ) -> (signals: AgentPaneSignals, events: [PaneSignalEvent]) {
    var next = self
    var events: [PaneSignalEvent] = []
    let isAtFileStart = next.rollout.isAtFileStart
    for line in lines {
      next.foldRolloutLine(CodexRolloutRecordParser.parse(line: line), raw: line,
        origin: nil, now: now, into: &events)
    }
    next.rollout.isAtFileStart = isAtFileStart
    return (next, events)
  }
}
#endif
