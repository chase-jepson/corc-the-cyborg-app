import Foundation

/// What one Claude pane's sub-agents and in-process teammates show of themselves (review-install MUST-1): the
/// hook lines Claude 2.1.296 sends with an `agent_id`. Kept apart from the pane's own turn — nothing here moves
/// the pane's phase — so "sub-agents are alive" is a signal of its own: the newest such line's time, by agent.
/// A sub-agent with no line for a while may still run: read `lastSignalAt` as "alive at least until then". Its
/// `SubagentStop` (registered since cl5a) is not read here: an end can come more than once per agent (V1n), and
/// counting it would only ever let a rotation through sooner. The pane's own `Stop`
/// also counts the background tasks Claude still runs (`TurnEnd.backgroundTaskCount`).
///
/// It also keeps the one thing a sub-agent puts in front of the pane's keys: its permission prompt
/// (`hasOpenPermissionRequest`). A value type, fed by `AgentInputStateMachine`.
public struct SubAgentWatch: Sendable, Equatable {
  /// How many agents and how many open permission requests are kept.
  static let limit = 32

  /// One sub-agent's newest hook line.
  public struct Seen: Sendable, Equatable {
    public let agentID: String
    /// Its first hook line: one first seen after the pane's last clean turn end is in no list of that turn end.
    public let firstSignalAt: Date
    public let lastSignalAt: Date
    /// It called a tool or asked for a permission: a working sub-agent, not a request Claude made on its own
    /// (a compaction's summary request calls no tool).
    public let hasUsedTools: Bool
  }

  private struct PermissionRequest: Sendable, Equatable {
    let agentID: String
    let tool: String?
    let at: Date
  }

  /// The sub-agents seen, by their newest line, oldest first; at most `limit` (the longest-silent one goes).
  public private(set) var agents: [Seen] = []
  /// Permission prompts no line has ended yet, oldest first.
  private var permissionRequests: [PermissionRequest] = []
  /// The newest request that came when the list was full: one may still show, whatever the list says.
  private var uncountedRequestAt: Date?
  /// Claude's notice of a prompt that is not the pane's own (`AgentInputStateMachine.applyDialogNotice`), with
  /// no sub-agent request on record to tie it to: whose prompt it is can't be told, so no hook line of an
  /// agent ends it. It holds until the owner's next proven prompt in the pane, or the session's end.
  private var unattributedNotice: PromptNotice?

  private struct PromptNotice: Sendable, Equatable {
    let at: Date
    /// A permission prompt; else an elicitation dialog.
    let isPermission: Bool
  }

  public init() {}

  /// The newest hook line of any sub-agent; nil when none sent one.
  public var lastSignalAt: Date? { agents.map(\.lastSignalAt).max() }

  /// A sub-agent's permission prompt may show in the pane: a typed Enter would answer it.
  public var hasOpenPermissionRequest: Bool {
    uncountedRequestAt != nil || unattributedNotice != nil || !permissionRequests.isEmpty
  }

  /// All that shows is a dialog Claude's notice told of (an MCP elicitation), no permission prompt: the hold
  /// says so in its own words.
  var showsOnlyADialog: Bool {
    permissionRequests.isEmpty && uncountedRequestAt == nil && unattributedNotice?.isPermission == false
  }

  /// Whether sub-agent `agentID` called a tool or asked for a permission before.
  func hasUsedTools(_ agentID: String) -> Bool {
    agents.first { $0.agentID == agentID }?.hasUsedTools ?? false
  }

  /// Whether a sub-agent sent a line within `seconds` before `now`.
  public func isActive(within seconds: TimeInterval, now: Date) -> Bool {
    lastSignalAt.map { now.timeIntervalSince($0) <= seconds } ?? false
  }

  /// One hook line of a sub-agent. A permission request stands until the same sub-agent's `PostToolUse` of
  /// the same tool (the prompt was answered and the tool ran) or its failure (its turn is over). No other line
  /// of it ends one: a sub-agent runs tools side by side, so another tool's hooks come while the prompt shows.
  /// A `TeammateIdle` or `SubagentStop` notes nothing here (cl5a): it says the agent stopped, not that it lives,
  /// and it ends no prompt — no line that says so ever let a write through before.
  mutating func note(_ signal: SubAgentSignal, at: Date) {
    switch signal.event {
    case .wentIdle, .stopped: return
    default: break
    }
    let before = agents.first { $0.agentID == signal.agentID }
    var usesTools = before?.hasUsedTools ?? false
    if case .failed = signal.event {} else { usesTools = true }
    agents.removeAll { $0.agentID == signal.agentID }
    agents.append(
      Seen(
        agentID: signal.agentID, firstSignalAt: min(at, before?.firstSignalAt ?? at),
        lastSignalAt: max(at, before?.lastSignalAt ?? at), hasUsedTools: usesTools))
    agents.sort { $0.lastSignalAt < $1.lastSignalAt }
    if agents.count > Self.limit { agents.removeFirst(agents.count - Self.limit) }
    switch signal.event {
    case .permissionRequested(let tool):
      guard permissionRequests.count < Self.limit else {
        uncountedRequestAt = max(at, uncountedRequestAt ?? at)
        return
      }
      permissionRequests.append(PermissionRequest(agentID: signal.agentID, tool: tool, at: at))
    case .toolFinished(let tool):
      endRequest(of: signal.agentID, tool: tool)
    case .messageSent:
      // Its `PostToolUse` as before: the `SendMessage` tool ran.
      endRequest(of: signal.agentID, tool: ClaudeHookProjection.sendMessageTool)
    case .failed:
      permissionRequests.removeAll { $0.agentID == signal.agentID }
    case .toolStarted, .wentIdle, .stopped:
      break
    }
  }

  /// Agent `agentID`'s prompt for `tool` was answered: the tool ran.
  private mutating func endRequest(of agentID: String, tool: String?) {
    guard let index = permissionRequests.firstIndex(where: { $0.agentID == agentID && $0.tool == tool }) else { return }
    permissionRequests.remove(at: index)
  }

  /// The pane's own turn ended — cleanly or on an error — or its session started fresh, at `time`: a prompt
  /// requested before that holds no longer, as that end takes the pane's own permission prompt away too.
  mutating func endPermissionRequests(through time: Date) {
    permissionRequests.removeAll { $0.at <= time }
    if let uncounted = uncountedRequestAt, uncounted <= time { uncountedRequestAt = nil }
  }

  /// The session ended, or started fresh: no prompt shows.
  mutating func endAllPermissionRequests() {
    permissionRequests = []
    uncountedRequestAt = nil
    unattributedNotice = nil
  }

  /// Claude's notice of a prompt that is not the pane's own, at `time`. With a sub-agent's request on record it
  /// is that prompt's notice: the request already holds, and its own end ends it. With none, it stands by
  /// itself until `endUnattributedNotice`.
  mutating func notePromptNotice(at time: Date, isPermission: Bool) {
    guard permissionRequests.isEmpty, uncountedRequestAt == nil else { return }
    // A permission prompt on record stays one: an Enter would approve it.
    unattributedNotice = PromptNotice(
      at: max(time, unattributedNotice?.at ?? time), isPermission: isPermission || unattributedNotice?.isPermission == true)
  }

  /// The owner's own prompt went in: no prompt can still be taking the pane's keys.
  mutating func endUnattributedNotice() {
    unattributedNotice = nil
  }
}
