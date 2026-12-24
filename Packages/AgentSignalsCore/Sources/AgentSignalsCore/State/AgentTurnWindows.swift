import Foundation
import enum SessionAllocation.Provider

/// When one generation's agent ran its turns and its tool calls, and when Corc's own hooks ran, as its signals say (lane-mark6 item 1, lane-mark8 item 2). A rotation's scan of the
/// CLI's tree reads it to tell the agent's work from the CLI's own (`place`). The agent's tools start only inside its tool calls and its turns: Claude's Bash tool, Codex's commands.
/// What the CLI starts beside one of Corc's own hook runs is a hook: Claude starts every hook of an event in one batch, Corc's helper among them. What it starts between the
/// agent's turns is its own: a server it restarts while idle, an updater. Claude 2.1.318 starts every hook as the leader of a session of its own, as it starts the Bash tool's shell
/// (headed-mark, 2026-11-05), so the process group can't tell them apart: only the time can.
///
/// The start is the turn's first signal (`AgentInputStateMachine.noteTurnStart`): a prompt, a tool, `task_started`. Each comes before any tool the turn runs, since the CLI waits for
/// the hook that writes it. The end is the turn's own `Stop` time (Claude: Corc's Stop hook's line, never the later word that confirms it) or `task_complete`, `turn_aborted`, a failed
/// turn or the session's end. A Claude hook line's edge is when its helper was born, by the kernel, never when it wrote the line (`AgentSignal.windowAt`, lane-mark8 item 1): on a
/// loaded Mac the helper can write a second or more after the batch was born. Each turn's end is a hook stamp of the pane's own main chain too: Claude's `Stop` or `StopFailure`,
/// Codex's `task_complete`, after which Codex runs `notify`.
///
/// Each turn keeps the pane's own tool calls in it (lane-mark7 item 2), and the windows keep every sub-agent's and teammate's tool calls beside them (lane-mark8 item 2): the agent's
/// tool process is born after its call's start record and before its end record. A call's two records pair by the id they name (Claude's `tool_use_id`, Codex's `call_id`; lane-mark9
/// item 1), so a call with no end record — one a hook or the owner denied, one that failed, an end line lost — never closes on another call's end. One still open when its turn
/// (or its agent) ends is kept up to that end: what was born in it is the agent's work.
///
/// A turn whose end never came, because a new one started on top of it (an interrupt Claude writes no line for, a lost line), is left out: what was born in it can't be placed. So is
/// one born before the oldest turn kept, once older ones were dropped, and anything when no machine recorded the pane (`none`). A value type; one per generation, since its launch.
public struct AgentTurnWindows: Sendable, Equatable {
  /// One turn: from `start` to `end`, nil while it runs, with the pane's own tool calls in it that ended.
  public struct Window: Sendable, Equatable {
    public let start: Date
    public let end: Date?
    /// Oldest first. Calls that ran side by side are one: from the first one's start record to the end record that left none running.
    public let toolCalls: [ToolCall]
    /// The end is when Corc's helper was born, by the kernel (a Claude line's `born`), not when a line was written: its hook stamp reaches only `HookReach.bornBefore`/`bornAfter`
    /// (lane-mark10 item 1).
    public let isEndBorn: Bool

    public init(start: Date, end: Date?, toolCalls: [ToolCall] = [], isEndBorn: Bool = false) {
      self.start = start
      self.end = end
      self.toolCalls = toolCalls
      self.isEndBorn = end != nil && isEndBorn
    }
  }

  /// A stretch while the pane's own tool calls ran: from a start record to an end record (Claude: `PreToolUse` to `PostToolUse`; Codex: the model's call to its output).
  public struct ToolCall: Sendable, Equatable {
    public let start: Date
    public let end: Date
    /// The end is when its end record's helper was born, by the kernel (a Claude `PostToolUse` line's `born`): the startup test reaches past it only `HookReach.bornAfter`
    /// (lane-mark13 item 8a, `isInsideAToolCall(_:reach:)`). No part of which stretch this is: two with the same start and end are the same.
    public let isEndBorn: Bool

    public init(start: Date, end: Date, isEndBorn: Bool = false) {
      self.start = start
      self.end = max(start, end)
      self.isEndBorn = isEndBorn
    }

    public static func == (lhs: ToolCall, rhs: ToolCall) -> Bool {
      lhs.start == rhs.start && lhs.end == rhs.end
    }
  }

  /// One of Corc's own hook runs at an event Claude runs the owner's own hooks of too (lane-mark8 item 2): when its helper was born, whose event it was, and which event (lane-mark9
  /// item 3).
  public struct HookStamp: Sendable, Equatable {
    public let at: Date
    /// The sub-agent or teammate whose event it was (its `agent_id`); nil for the pane's own main chain.
    public let agent: String?
    public let event: Event
    /// `at` is when Corc's helper was born, by the kernel (its line's `born`), not when it wrote its line: the stamp reaches only `HookReach.bornBefore`/`bornAfter` (lane-mark10
    /// item 1).
    public let isBorn: Bool

    /// The events whose hook runs Corc stamps, by Claude's names (`ClaudeHookEvent.hookBatchEvents`).
    public enum Event: String, Sendable, Equatable, CaseIterable {
      case stop = "Stop"
      case stopFailure = "StopFailure"
      case subagentStop = "SubagentStop"
      case teammateIdle = "TeammateIdle"
      case notification = "Notification"
      case userPromptSubmit = "UserPromptSubmit"
      case sessionStart = "SessionStart"
      case sessionEnd = "SessionEnd"
      case preCompact = "PreCompact"
      case postCompact = "PostCompact"

      /// Its agent's own end: a turn's `Stop` or `StopFailure`, a sub-agent's `SubagentStop`, a teammate's `TeammateIdle`. Claude runs it only after that agent's last tool call
      /// ended, so a call of that agent's own outranks it (`AgentTurnWindows.place`). Every other event can come while the agent's own call runs: a `Notification` while its
      /// permission prompt or a dialog waits, a `UserPromptSubmit` of a prompt queued mid-turn, a compaction.
      public var isAgentsEnd: Bool {
        switch self {
        case .stop, .stopFailure, .subagentStop, .teammateIdle: true
        case .notification, .userPromptSubmit, .sessionStart, .sessionEnd, .preCompact, .postCompact: false
        }
      }

      /// A run at one of a turn's events: a prompt, a turn's or an agent's end, a compaction (`AgentTurnWindows.firstActivity`). A session's start or end, or a notification,
      /// is none: Claude sends those with no turn, an idle notice too.
      public var isTurnActivity: Bool {
        switch self {
        case .stop, .stopFailure, .subagentStop, .teammateIdle, .userPromptSubmit, .preCompact, .postCompact: true
        case .notification, .sessionStart, .sessionEnd: false
        }
      }
    }

    public init(at: Date, agent: String? = nil, event: Event, isBorn: Bool = false) {
      self.at = at
      self.agent = agent
      self.event = event
      self.isBorn = isBorn
    }
  }

  /// A stretch while one sub-agent's or teammate's tool calls ran (lane-mark8 item 2), as `ToolCall` is for the pane's own.
  public struct AgentToolCall: Sendable, Equatable {
    public let agent: String
    public let call: ToolCall

    public init(agent: String, call: ToolCall) {
      self.agent = agent
      self.call = call
    }
  }

  /// How far a birth may be from a hook stamp and still be that hook's: `before` the stamp to `after` it. A stamp that carries its helper's birth (`HookStamp.isBorn`,
  /// `Window.isEndBorn`) reaches `bornBefore` to `bornAfter` (lane-mark10 item 1).
  public struct HookReach: Sendable, Equatable {
    public let before: TimeInterval
    public let after: TimeInterval
    public let bornBefore: TimeInterval
    public let bornAfter: TimeInterval

    /// The same reach for every stamp, born or not.
    public init(before: TimeInterval, after: TimeInterval) {
      self.init(before: before, after: after, bornBefore: before, bornAfter: after)
    }

    public init(before: TimeInterval, after: TimeInterval, bornBefore: TimeInterval, bornAfter: TimeInterval) {
      self.before = before
      self.after = after
      self.bornBefore = bornBefore
      self.bornAfter = bornAfter
    }

    /// The reach of one stamp: `isBorn`, it carries its helper's birth.
    func span(isBorn: Bool) -> (before: TimeInterval, after: TimeInterval) {
      isBorn ? (bornBefore, bornAfter) : (before, after)
    }
  }

  /// Where the records place a birth, in the order they are asked (lane-mark8 item 2, steps 4 to 8).
  public enum Placement: Sendable, Equatable {
    /// Inside a tool call of this CLI: the lead's own, a sub-agent's or a teammate's, with no other agent's hook stamp near it. The agent's work.
    case toolCall
    /// Near one of Corc's own hook stamps (`hookReach(for:)`): a hook, the CLI's own.
    case hook
    /// Inside one of the agent's turns, from its start to its end (lane-mark9 item 1: the margin before the end is the agent's too, so nothing in a turn is ever the CLI's own by
    /// default), or from its start on while it runs: the agent's work.
    case turn
    /// Between turns, with the records to place it: after a turn's end and its stamp's reach, before the next start. The CLI's own, not a hook, and held like one: no rotation ends
    /// it (lane-mark9 item 2).
    case betweenTurns
    /// Where Corc has no record: the agent's work, as before any of this.
    case unrecorded
  }

  /// How many turns are kept, the newest. A process born before the oldest can't be placed once older ones were dropped.
  public static let limit = 50
  /// How many tool calls one turn keeps, the newest, and how many may run at once. A birth in one past these is placed by its turn alone: the stall side.
  public static let toolCallLimit = 100
  /// How many hook stamps, and how many sub-agents' and teammates' tool-call stretches, are kept: the newest. A rotation's scan fixes what each process is within a minute of its
  /// birth (`ProtectedOperationScan`'s verdicts, lane-mark8 item 3), so only the last minute's are read.
  public static let stampLimit = 256
  /// How many sub-agents and teammates may each have tool calls running at once.
  public static let agentLimit = 32
  /// A birth inside a tool call of the pane's own is the agent's work only up to this before its turn's end. The CLI's own end-of-turn processes come after the last call's end record
  /// (headed-mark: the Stop batch is born from 20 ms before Corc's Stop time). This keeps one born in the same instant out, whatever the clocks say: 5 times that 20 ms.
  public static let toolCallEndMargin: TimeInterval = 0.1
  /// Claude: a birth this near one of Corc's own hook stamps, either side, is a hook (lane-mark8 item 2 step 5). headed-mark measured every Stop hook of 13 turns born from 20 ms
  /// before Corc's to 1 ms after it, one batch, and headed-mark2 12 ms under an 18-core `yes` load. A stamp that carries its helper's birth reaches 0.25 s, more than 12 times that
  /// (lane-mark10 item 1): the agent's own job born 0.3 s to 1 s before its turn's `Stop`, outside its calls, is its work by the turn, never a hook that stalls the rotation. Only a
  /// stamp with no birth, an older helper's line timed by when it was written, keeps 1 s either side. Never wider than a call's `PostToolUse`, and no `PreToolUse` or `PostToolUse`
  /// is a stamp: Claude's `run_in_background` shell is born a few ms after its call's `PostToolUse` (headed-mark2 M7).
  public static let claudeHookReach = HookReach(before: 1, after: 1, bornBefore: 0.25, bornAfter: 0.25)
  /// Codex: a birth up to 2 s after a turn's end is its `notify` (lane-mark8 item 2 step 5): Codex writes `task_complete` to its rollout, then runs `notify`. And one up to 0.5 s
  /// before it (lane-mark9 item 5, review-mark3 F6): the record's stamp is Codex's own clock as it writes, and a `notify` born a moment before that stamp is still its hook, the
  /// stall side. 0.5 s is half the 1 s Codex's Stop phase allows for the rollout's clock against the kernel's.
  public static let codexHookReach = HookReach(before: 0.5, after: 2)

  /// The reach of `provider`'s hook stamps; with no CLI named, both at once: more is a hook, which is never stopped.
  public static func hookReach(for provider: Provider?) -> HookReach {
    switch provider {
    case .claude?: claudeHookReach
    case .codex?: codexHookReach
    case nil:
      HookReach(
        before: max(claudeHookReach.before, codexHookReach.before), after: max(claudeHookReach.after, codexHookReach.after),
        bornBefore: max(claudeHookReach.bornBefore, codexHookReach.bornBefore), bornAfter: max(claudeHookReach.bornAfter, codexHookReach.bornAfter))
    }
  }

  /// Oldest first; only the newest may be open.
  public private(set) var windows: [Window]
  /// The CLI whose signals these are: how late its word of a turn's end comes after the CLI's own end-of-turn processes start depends on it (lane-mark7 item 1). nil when no
  /// machine recorded them: the scan then gives the widest margin.
  public let provider: Provider?
  /// Whether a machine recorded these: false only for `none`, where nothing can be placed.
  public let isRecorded: Bool
  /// Corc's own hook stamps that are no turn's end, oldest first: a prompt, a notification, a session's start, a compaction, a sub-agent's or teammate's stop (lane-mark8 item 2).
  public private(set) var stamps: [HookStamp] = []
  /// Every sub-agent's and teammate's tool-call stretches that ended, oldest first.
  public private(set) var agentToolCalls: [AgentToolCall] = []
  /// Births before this can't be placed: older turns were dropped. nil while none was.
  public private(set) var recordedSince: Date?
  /// The session's first turn activity, as its record places it: the first turn's start (a prompt, a tool, `task_started`), a sub-agent's or teammate's first tool call, or one of
  /// Corc's own hook runs at a turn's event (a prompt, a turn's or an agent's end, a compaction: `HookStamp.Event.isTurnActivity`). nil before any. It never moves later, and
  /// dropped turns keep it. It no longer ends the startup (lane-mark13 item 8a reverted lane-mark11 item 1 and lane-mark12 item 11: a fresh session's MCP launcher is born a
  /// moment before its kickoff prompt, and as the prompt's hook it held every rotation): `ProtectedOperationScan.directChild` tells a startup child by its tool calls and its ends.
  public private(set) var firstActivity: Date?
  /// `firstActivity` is a helper's birth, by the kernel (a Claude line's `born`): its stamp reaches `HookReach.bornBefore` (lane-mark12 item 11).
  public private(set) var isFirstActivityBorn = false
  /// Turns whose end never came, from their start to the start on top: what was born in them can't be placed. Oldest first, at most `limit`.
  public private(set) var unrecordedTurns: [ToolCall] = []
  /// The open turn's tool calls that started and have not ended, by the id their records name: Codex's `call_id`, Claude's `tool_use_id` (lane-mark9 item 1). nil for a Claude line
  /// that names none, as an older helper's: those pair by count, among themselves.
  private var runningToolCalls: [String?] = []
  /// When the stretch they make began; nil while none runs.
  private var runningSince: Date?
  /// Each sub-agent's and teammate's tool calls that run now: how many, and since when.
  private var runningAgentCalls: [String: RunningCalls] = [:]

  private struct RunningCalls: Sendable, Equatable {
    /// By the ids their start records named, as `runningToolCalls`.
    var ids: [String?]
    let since: Date
  }

  /// Windows as recorded: `stamps`, Corc's own hook stamps that are no turn's end, and `agentToolCalls`, the sub-agents' and teammates' tool calls that ended, each oldest first.
  /// `firstActivity`: the session's first turn activity; nil takes the earliest of these records.
  public init(
    _ windows: [Window] = [], provider: Provider? = nil, stamps: [HookStamp] = [], agentToolCalls: [AgentToolCall] = [], firstActivity: Date? = nil
  ) {
    self.init(windows, provider: provider, isRecorded: true)
    self.stamps = Array(stamps.suffix(Self.stampLimit))
    self.agentToolCalls = Array(agentToolCalls.suffix(Self.stampLimit))
    let recorded = windows.map(\.start) + stamps.filter(\.event.isTurnActivity).map(\.at) + agentToolCalls.map(\.call.start)
    self.firstActivity = firstActivity ?? recorded.min()
    self.isFirstActivityBorn = self.firstActivity.map { first in stamps.contains { $0.event.isTurnActivity && $0.isBorn && $0.at == first } } ?? false
  }

  private init(_ windows: [Window], provider: Provider?, isRecorded: Bool) {
    self.windows = []
    self.provider = provider
    self.isRecorded = isRecorded
    keep(windows)
  }

  /// No records: nothing can be placed, so every birth is the agent's work, as before any of this (lane-mark8 item 2 step 8).
  public static let none = AgentTurnWindows([], provider: nil, isRecorded: false)

  /// The newest turn has not ended.
  public var isOpen: Bool { windows.last.map { $0.end == nil } ?? false }

  /// The end of the newest turn, when it has ended; nil while one runs or before the first.
  public var lastEnd: Date? { windows.last?.end }

  /// `windows`, the newest `limit` of them. One dropped moves `recordedSince` past it, with what was left out before it.
  private mutating func keep(_ next: [Window]) {
    let dropped = next.dropLast(Self.limit)
    windows = Array(next.suffix(Self.limit))
    guard let newest = dropped.last else { return }
    let since = newest.end ?? windows.first?.start ?? newest.start
    recordedSince = max(since, recordedSince ?? since)
    unrecordedTurns.removeAll { $0.end <= since }
  }

  /// A turn starts at `at`. One still open has no end to be placed by: it is left out, with its tool calls, and what was born in it can't be placed. A start before the last turn's
  /// end begins at that end.
  func opening(at: Date, isBorn: Bool = false) -> AgentTurnWindows {
    var next = self.noting(activityAt: at, isBorn: isBorn)
    var kept = windows
    if let open = windows.last, open.end == nil {
      kept.removeLast()
      next.unrecordedTurns = Array((unrecordedTurns + [ToolCall(start: open.start, end: max(at, open.start))]).suffix(Self.limit))
    }
    let start = max(at, kept.last?.end ?? at)
    kept.append(Window(start: start, end: nil))
    next.runningToolCalls = []
    next.runningSince = nil
    next.keep(kept)
    return next
  }

  /// The open turn ends at `at`, with the tool calls that ended in it, and the stretch of them that still runs, kept up to `toolCallEndMargin` before that end (lane-mark9 item 1): a
  /// call with no end record, a denied or failed one, runs on to the turn's end, so what was born in it is the agent's work, never the CLI's own. The margin keeps the end's own
  /// hook batch out, as for a call that ended. Nothing changes when no turn is open. `isBorn`: `at` is when the end's own helper was born (lane-mark10 item 1).
  func closing(at: Date, isBorn: Bool = false) -> AgentTurnWindows {
    guard let open = windows.last, open.end == nil else { return self }
    var next = self
    let end = max(at, open.start)
    var calls = open.toolCalls
    if let since = runningSince { calls = Array((calls + [ToolCall(start: since, end: end.addingTimeInterval(-Self.toolCallEndMargin))]).suffix(Self.toolCallLimit)) }
    next.windows = windows.dropLast() + [Window(start: open.start, end: end, toolCalls: calls, isEndBorn: isBorn)]
    next.runningToolCalls = []
    next.runningSince = nil
    return next
  }

  /// One of the pane's own tool calls starts at `at`, in the open turn. `id`: the call its record names; nil when it names none. Nothing changes with no turn open: such a call can't
  /// be placed. A start before the turn's begins at it.
  func startingToolCall(_ id: String?, at: Date) -> AgentTurnWindows {
    guard let open = windows.last, open.end == nil, runningToolCalls.count < Self.toolCallLimit else { return self }
    var next = self
    next.runningToolCalls.append(id)
    next.runningSince = runningSince ?? max(at, open.start)
    return next
  }

  /// One ends at `at`: the call `id` names, or, with none named, one that named none (count pairing, for lines with no id). A call that never started here ends nothing, nor does an
  /// end of another call: a denied call's start, which no end record follows, keeps the stretch open. Once none runs, the stretch is the open turn's. `isBorn`: `at` is when the
  /// end record's helper was born.
  func endingToolCall(_ id: String?, at: Date, isBorn: Bool = false) -> AgentTurnWindows {
    guard let open = windows.last, open.end == nil, let index = runningToolCalls.firstIndex(of: id) else { return self }
    var next = self
    next.runningToolCalls.remove(at: index)
    guard next.runningToolCalls.isEmpty, let since = runningSince else { return next }
    next.runningSince = nil
    let calls = Array((open.toolCalls + [ToolCall(start: since, end: at, isEndBorn: isBorn)]).suffix(Self.toolCallLimit))
    next.windows = windows.dropLast() + [Window(start: open.start, end: nil, toolCalls: calls)]
    return next
  }

  /// One of Corc's own hook runs at `at`, of `agent`'s `event` (nil: the pane's own main chain), at an event Claude runs the owner's own hooks of too. `isBorn`: `at` is when its
  /// helper was born.
  func notingHookStamp(at: Date, agent: String?, event: HookStamp.Event, isBorn: Bool = false) -> AgentTurnWindows {
    var next = event.isTurnActivity ? noting(activityAt: at, isBorn: isBorn) : self
    next.stamps = Array((stamps + [HookStamp(at: at, agent: agent, event: event, isBorn: isBorn)]).suffix(Self.stampLimit))
    return next
  }

  /// A tool call of sub-agent or teammate `agent` starts at `at`, whether or not the pane's own turn runs: a teammate works on while the lead is idle. `id`: the call its record
  /// names (`tool_use_id`), as for the pane's own.
  func startingAgentToolCall(_ agent: String, _ id: String?, at: Date) -> AgentTurnWindows {
    let noted = noting(activityAt: at)
    if let running = runningAgentCalls[agent] {
      guard running.ids.count < Self.toolCallLimit else { return noted }
      var next = noted
      next.runningAgentCalls[agent] = RunningCalls(ids: running.ids + [id], since: running.since)
      return next
    }
    guard runningAgentCalls.count < Self.agentLimit else { return noted }
    var next = noted
    next.runningAgentCalls[agent] = RunningCalls(ids: [id], since: at)
    return next
  }

  /// Turn activity at `at` (`firstActivity`): the earliest stands. `isBorn`: `at` is a helper's birth; at the same instant, a born one says so.
  private func noting(activityAt at: Date, isBorn: Bool = false) -> AgentTurnWindows {
    if let first = firstActivity, at > first || (at == first && (!isBorn || isFirstActivityBorn)) { return self }
    var next = self
    next.isFirstActivityBorn = firstActivity == at ? isFirstActivityBorn || isBorn : isBorn
    next.firstActivity = at
    return next
  }

  /// One of `agent`'s tool calls ends at `at`: the one `id` names, as `endingToolCall` pairs the pane's own. Once none of its calls runs, the stretch is kept.
  func endingAgentToolCall(_ agent: String, _ id: String?, at: Date, isBorn: Bool = false) -> AgentTurnWindows {
    guard var running = runningAgentCalls[agent], let index = running.ids.firstIndex(of: id) else { return self }
    running.ids.remove(at: index)
    guard running.ids.isEmpty else {
      var next = self
      next.runningAgentCalls[agent] = running
      return next
    }
    var next = self
    next.runningAgentCalls[agent] = nil
    let call = ToolCall(start: running.since, end: at, isEndBorn: isBorn)
    next.agentToolCalls = Array((agentToolCalls + [AgentToolCall(agent: agent, call: call)]).suffix(Self.stampLimit))
    return next
  }

  /// `agent` stopped or went idle at `at`: every call of its own that ran ended by then. The stretch is kept up to `toolCallEndMargin` before that, as a turn's is at its end
  /// (lane-mark9 item 1): its own `SubagentStop` or `TeammateIdle` batch is born with that line, and the owner's hooks in it are never the agent's work.
  func endingAgentToolCalls(of agent: String, at: Date) -> AgentTurnWindows {
    guard let running = runningAgentCalls[agent] else { return self }
    var next = self
    next.runningAgentCalls[agent] = nil
    let call = AgentToolCall(agent: agent, call: ToolCall(start: running.since, end: at.addingTimeInterval(-Self.toolCallEndMargin)))
    next.agentToolCalls = Array((agentToolCalls + [call]).suffix(Self.stampLimit))
    return next
  }

  /// Where the records place a process born at `birth` (lane-mark8 item 2, steps 4 to 8), in order: inside a tool call of an agent of this CLI, with no other agent's hook stamp
  /// within `reach` of it; near a hook stamp; inside a turn, from its start to its end; between turns, where the records can place it; or nowhere.
  ///
  /// The tool call goes first so a job the agent starts in its call's last moments is its work, however near the turn's own end: its `Stop` comes only after its `PostToolUse`. That
  /// order holds for the agent's own end alone (`HookStamp.Event.isAgentsEnd`). A hook of another agent's event can be born while this one's call runs: the lead's Stop hooks while a
  /// background sub-agent runs a command, a teammate's idle hooks while the lead does. So can a hook of the agent's own event that comes inside its own call (lane-mark9 item 3): its
  /// `Notification` while its permission prompt waits for the owner, its `UserPromptSubmit` of a prompt queued mid-turn. Read as work, the mark would stop them; read as a hook, the
  /// job a wrong guess costs is waited for: the stall side.
  ///
  /// A birth inside a turn that no call or stamp places is the agent's work up to the turn's very end (lane-mark9 item 1, the backstop): only one after the end's stamp reach, before
  /// the next turn, is the CLI's own between turns. No margin before the end is needed: the end's own hook batch is in its stamp's reach.
  public func place(_ birth: Date, reach: HookReach) -> Placement {
    let near = stamps(near: birth, reach: reach)
    let callers = toolCallAgents(covering: birth)
    if callers.contains(where: { caller in near.allSatisfy { $0.agent == caller && $0.isAgentsEnd } }) { return .toolCall }
    if !near.isEmpty { return .hook }
    if isInsideATurnBody(birth, lag: 0) { return .turn }
    return isPlaceable(birth) ? .betweenTurns : .unrecorded
  }

  /// Whether a process born at `birth` was born inside one of the agent's turns: from its start to `lag` before its end, or from its start on while it runs. In the turn's last `lag`,
  /// only inside one of its tool calls (lane-mark7 item 2), up to `toolCallEndMargin` before its end.
  public func isInsideATurn(_ birth: Date, lag: TimeInterval) -> Bool {
    isInsideATurnBody(birth, lag: lag) || windows.contains { window in isInsideOwnToolCall(birth, of: window) }
  }

  /// Whether `birth` is inside a tool call of the pane's own that still runs (lane-mark12 item 6, review-mark3 R5-5): from the start record of the stretch of calls that runs now,
  /// in the open turn. What is born there is that call's own foreground work, like an `npm test` the Bash tool runs, never a background process while the call runs.
  public func isInsideARunningToolCall(_ birth: Date) -> Bool {
    guard let open = windows.last, open.end == nil, let since = runningSince else { return false }
    return birth >= since
  }

  /// From a turn's start to `lag` before its end, or from its start on while it runs. With no lag, the end itself is inside.
  private func isInsideATurnBody(_ birth: Date, lag: TimeInterval) -> Bool {
    windows.contains { window in
      guard birth >= window.start else { return false }
      guard let end = window.end else { return true }
      return lag > 0 ? birth < end.addingTimeInterval(-lag) : birth <= end
    }
  }

  /// Inside one of the pane's own tool calls of `window` that ended, up to `toolCallEndMargin` before the window's end, or inside the stretch of them that runs in the open window.
  private func isInsideOwnToolCall(_ birth: Date, of window: Window) -> Bool {
    guard birth >= window.start else { return false }
    if let end = window.end, birth >= end.addingTimeInterval(-Self.toolCallEndMargin) { return false }
    if window.end == nil, let since = runningSince, birth >= since { return true }
    return window.toolCalls.contains { birth >= $0.start && birth <= $0.end }
  }

  /// The agents whose tool calls cover `birth`: nil for the pane's own, each sub-agent's or teammate's by its id.
  private func toolCallAgents(covering birth: Date) -> Set<String?> {
    var found: Set<String?> = []
    if windows.contains(where: { isInsideOwnToolCall(birth, of: $0) }) { found.insert(nil) }
    for call in agentToolCalls where birth >= call.call.start && birth <= call.call.end { found.insert(call.agent) }
    for (agent, running) in runningAgentCalls where birth >= running.since { found.insert(agent) }
    return found
  }

  /// A hook stamp near a birth: whose event, and whether it was that agent's own end.
  private struct NearStamp: Hashable {
    let agent: String?
    let isAgentsEnd: Bool
  }

  /// The hook stamps within `reach` of `birth`, by whose and whether each was its agent's end: each turn's end is the pane's own (nil), and its end. A stamp that carries its
  /// helper's birth reaches less (`HookReach.span(isBorn:)`, lane-mark10 item 1).
  private func stamps(near birth: Date, reach: HookReach) -> Set<NearStamp> {
    var found: Set<NearStamp> = []
    if isNearATurnsEnd(birth, reach: reach) { found.insert(NearStamp(agent: nil, isAgentsEnd: true)) }
    for stamp in stamps where Self.isNear(birth, stamp.at, isBorn: stamp.isBorn, reach: reach) {
      found.insert(NearStamp(agent: stamp.agent, isAgentsEnd: stamp.event.isAgentsEnd))
    }
    return found
  }

  /// Whether `birth` is within `reach` of one of the agent's own turn ends: Claude's `Stop` or `StopFailure`, Codex's `task_complete`. The CLI starts that end's hooks there, the
  /// owner's Stop hooks among them, also in a fresh session's first seconds, where its kickoff turn ends (lane-mark10 item 2, `ProtectedOperationScan.directChild`).
  public func isNearATurnsEnd(_ birth: Date, reach: HookReach) -> Bool {
    windows.contains { window in window.end.map { Self.isNear(birth, $0, isBorn: window.isEndBorn, reach: reach) } ?? false }
  }

  /// Whether `birth` is within `reach` of the newest turn's end (lane-mark13, headed-mark4's Rotate Anyway kill): a hook of that end's own batch, Claude's Stop hooks, which keep
  /// the CLI in its Stop phase. One placed as a hook by another stamp near that end, a prompt's, a notification's, a sub-agent's stop, is not. False while a turn runs.
  public func isNearTheLastEnd(_ birth: Date, reach: HookReach) -> Bool {
    guard let last = windows.last, let end = last.end else { return false }
    return Self.isNear(birth, end, isBorn: last.isEndBorn, reach: reach)
  }

  /// Whether `birth` is within `reach` of an agent's end: a turn's (`isNearATurnsEnd`), or a sub-agent's or teammate's own end stamp (`HookStamp.Event.isAgentsEnd`). Claude starts
  /// that end's hooks there (lane-mark13 item 8a: a startup child born there is that end's hook).
  public func isNearAnAgentsEnd(_ birth: Date, reach: HookReach) -> Bool {
    isNearATurnsEnd(birth, reach: reach) || stamps.contains { $0.event.isAgentsEnd && Self.isNear(birth, $0.at, isBorn: $0.isBorn, reach: reach) }
  }

  /// Whether `birth` is inside a tool call of an agent of this CLI, for the startup test (lane-mark13 item 8a, `ProtectedOperationScan.directChild`): the pane's own, a sub-agent's or a
  /// teammate's, ended or running. An ended one reaches past its end record by that record's reach (`HookReach.span(isBorn:)`'s `after`: 0.25 s for a born Claude line, 1 s for one
  /// with none, 2 s on Codex): Claude's `run_in_background` shell is born a few ms after its call's `PostToolUse` (headed-mark4 Q3), and as a startup child it was never named and
  /// retire ended it. This only tells a startup child: what it isn't, the windows then place as any other (`place`), and they never see this reach, so a hook born within an
  /// end's reach right after a late `PostToolUse` is still that end's hook.
  public func isInsideAToolCall(_ birth: Date, reach: HookReach) -> Bool {
    guard toolCallAgents(covering: birth).isEmpty else { return true }
    let ended = windows.flatMap(\.toolCalls) + agentToolCalls.map(\.call)
    return ended.contains { call in
      let reached = call.end.addingTimeInterval(max(0, reach.span(isBorn: call.isEndBorn).after))
      return birth > call.end && birth <= reached
    }
  }

  /// `birth` is within `reach` of a stamp at `stamp`; `isBorn`: the stamp carries its helper's birth.
  private static func isNear(_ birth: Date, _ stamp: Date, isBorn: Bool, reach: HookReach) -> Bool {
    let span = reach.span(isBorn: isBorn)
    return birth >= stamp.addingTimeInterval(-max(0, span.before)) && birth <= stamp.addingTimeInterval(max(0, span.after))
  }

  /// The records can place `birth`: a machine recorded it, at or after `recordedSince`, and in no turn whose end never came.
  private func isPlaceable(_ birth: Date) -> Bool {
    guard isRecorded else { return false }
    if let recordedSince, birth < recordedSince { return false }
    return !unrecordedTurns.contains { birth >= $0.start && birth < $0.end }
  }
}
