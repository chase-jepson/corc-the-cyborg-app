import Foundation

/// Builds the spool line for one Claude hook run (§3.3, gate advisory 5). The `commandos-agent hook`
/// helper (S5) calls this with the hook's stdin and appends the result to `signals.jsonl`; it prints
/// nothing and exits 0 whatever happens. The projection keeps only what the app needs: the event,
/// session and prompt ids, the transcript path, the kind words (source, notification type, tool name,
/// stop error, end reason, compaction trigger), a tool call's `tool_use_id`, Corc markers found in the prompt or reply, at
/// most 1 KB of the reply, the token counts of a "Prompt is too long" failure, the `origin` of a
/// prompt Claude submitted itself, and the `agent_id` of an event that happened inside a sub-agent or an
/// in-process teammate (Claude 2.1.296 fires the session's hooks for those too, review-install MUST-1), the
/// session's `permission_mode` (a rotation's fresh session keeps it, Chase's Q119), and the recipient of a
/// `SendMessage` (its `tool_input.to`, `message_to`: a teammate's message to the lead starts a lead turn with no
/// hook of its own, V1o F6). It never copies the rest of `tool_input`, nor `tool_response` (they can hold whole
/// files), `error_details`, or the prompt body. `missing` lists the C0-observed fields this event lacked — the version self-check reads
/// it (S1 #9).
public enum ClaudeHookProjection {
  /// A background task's completion prompt starts with this (V1h V2): Claude submits it on its own, and
  /// its `UserPromptSubmit` has the same keys as a typed prompt's — only the prompt's shape tells it apart.
  static let taskNotificationStart = "<task-notification>"
  static let taskNotificationEnd = "</task-notification>"
  /// The elements Claude 2.1.295's notification builder can put first, in its order: each one present
  /// follows the opening tag on a new line (or right after it, in a collapsed notification).
  static let taskNotificationFirstElements = ["task-id", "tool-use-id", "task-type", "output-file", "status", "summary"]
  /// The spool's `origin` of that prompt: Claude's transcript names it `origin.kind` "task-notification".
  static let taskNotificationOrigin = "task-notification"

  /// Whether `prompt` is a background task's completion notification as Claude 2.1.295 builds it: the
  /// opening tag (after any whitespace), one of its first elements on the next line or right after it,
  /// and the closing tag; text may follow that (a check-in note). An owner's prompt that only starts with
  /// the tag is the owner's own (review-cl1b LOW-1). One that IS a whole notification still reads as
  /// Claude's: its Enter then holds as unseen (fail closed) until the transcript shows a person typed it.
  static func isTaskNotification(_ prompt: String) -> Bool {
    let text = prompt.drop(while: \.isWhitespace)
    guard text.hasPrefix(taskNotificationStart) else { return false }
    var rest = text.dropFirst(taskNotificationStart.count)
    if rest.hasPrefix("\n") { rest = rest.dropFirst() }
    guard taskNotificationFirstElements.contains(where: { rest.hasPrefix("<\($0)>") }) else { return false }
    return rest.contains(taskNotificationEnd)
  }

  /// The fields C0 saw on every event, and per event (Claude Code 2.1.293).
  static let commonFields = ["hook_event_name", "session_id", "transcript_path"]
  static let eventFields: [String: [String]] = [
    "SessionStart": ["source"],
    "UserPromptSubmit": ["prompt_id", "prompt"],
    // Not `tool_use_id` (lane-mark10 item 5): it pairs a call's two lines (lane-mark9 item 1), and every stdin on record has it, but pairing by it is no safety need. A line without
    // it pairs by count, and a call still open runs to its turn's end: the self-check keeps one note of it (`SignalSelfCheck.notes`), never a finding that would hold every write.
    "PreToolUse": ["tool_name"],
    "PostToolUse": ["tool_name"],
    "PermissionRequest": ["tool_name"],
    "Notification": ["notification_type"],
    "PreCompact": ["trigger"],
    "PostCompact": ["trigger"],
    "Stop": ["prompt_id", "last_assistant_message", "background_tasks"],
    "StopFailure": ["error"],
    "SessionEnd": ["reason"],
  ]

  /// One spool line (with its newline), at most `SignalSpool.maxLineBytes` before the newline.
  /// `event` is the helper's `--event` argument; the stdin's own `hook_event_name` wins when present.
  /// `born`: when the helper was born, by the kernel (lane-mark8 item 1); the line keeps it only when it is no later than `at`, however long before it: a Mac that slept between
  /// the two (lane-mark12 item 4).
  /// `keepReply`: keeps a `Stop`'s whole reply for the rotation and returns its file's token
  /// (`ReplyCapture.kept`); with none, no reply is kept. Never asked for a line with an agent id.
  public static func line(
    stdin: Data, event: String, agent: String, generation: UInt64, at: Date, born: Date? = nil, keepReply: ((Data) -> String?)? = nil
  ) -> Data {
    let envelope = Envelope(agent: agent, generation: generation, at: at, born: born)
    guard let stdin = try? JSONDecoder().decode(HookStdin.self, from: stdin) else {
      return finish(HookLine(envelope: envelope, event: clipName(event), isUnreadable: true))
    }
    return finish(project(stdin, argEvent: event, envelope: envelope, keepReply: keepReply))
  }

  private static func project(
    _ stdin: HookStdin, argEvent: String, envelope: Envelope, keepReply: ((Data) -> String?)?
  ) -> HookLine {
    let name = stdin.text("hook_event_name") ?? argEvent
    // An `agent_id` that is no string can't say whose event this is: the line is unreadable (fail closed).
    guard case .readable(let agentID) = stdin.agentID else {
      return HookLine(envelope: envelope, event: clipName(name), isUnreadable: true)
    }
    var line = HookLine(envelope: envelope, event: clipName(name), isUnreadable: false)
    line.agentID = SignalSpool.head(agentID, bytes: maxAgentIDBytes)
    // An agent's name or kind, cut as its id is (`agent_type`): which names this session's agents go by.
    if agentID != nil { line.agentType = SignalSpool.head(stdin.text("agent_type"), bytes: maxAgentIDBytes) }
    let text = { (key: String) in clip(stdin.text(key)) }
    line.sessionID = text("session_id")
    line.transcriptPath = SignalSpool.head(stdin.text("transcript_path"), bytes: SignalSpool.maxPathBytes)
    line.promptID = text("prompt_id")
    line.source = text("source")
    line.notificationType = text("notification_type")
    line.toolName = text("tool_name")
    line.toolUseID = SignalSpool.head(stdin.text("tool_use_id"), bytes: maxBareToolNameBytes)
    line.error = text("error")
    line.reason = text("reason")
    line.trigger = text("trigger")
    line.permissionMode = text("permission_mode")
    if name == "PostToolUse", stdin.text("tool_name") == sendMessageTool {
      line.messageTo = SignalSpool.head(stdin.messageTo, bytes: maxAgentIDBytes)
    }
    if let prompt = stdin.text("prompt") {
      line.promptMarkers = PromptMarkers.markers(in: prompt, limit: SignalSpool.maxMarkers)
      if name == "UserPromptSubmit", isTaskNotification(prompt) {
        line.origin = taskNotificationOrigin
      }
    }
    // A sub-agent's `SubagentStop` carries its own last reply too: its head and markers go into the line as a
    // `Stop`'s do, and nothing reads them for an agent's line (`SubAgentSignal.Event.stopped` keeps none; review-cl5d
    // LOW-5).
    if let reply = stdin.text("last_assistant_message") {
      line.replyHead = SignalSpool.head(reply, bytes: SignalSpool.replyHeadBytes)
      line.replyLength = reply.utf8.count
      line.replyMarkers = PromptMarkers.markers(in: reply, limit: SignalSpool.maxMarkers)
      // Only the pane's own `Stop`: a line with an agent id is never handed on as a rotation reply, so no one
      // would read its file (review-rot4b).
      if name == "Stop", agentID == nil, let keepReply { line.replyCapture = ReplyCapture.kept(reply, by: keepReply) }
    }
    if let counts = ContextExhaustion.tokenCounts(fromErrorDetails: stdin.text("error_details")) {
      line.requestTokens = counts.request
      line.limitTokens = counts.limit
    }
    line.backgroundTasks = stdin.backgroundTaskCount
    line.tasks = stdin.tasks
    line.stopHookActive = stdin.stopHookActive
    let expected = commonFields + (eventFields[name] ?? [])
    let missing = expected.filter { !stdin.keys.contains($0) }
    line.missing = missing.isEmpty ? nil : missing
    return line
  }

  /// Encodes `line`, dropping the least needed parts until it fits under the cap.
  private static func finish(_ line: HookLine) -> Data {
    let trims: [(HookLine) -> HookLine] = [
      { $0 },
      { $0.with { $0.replyHead = nil } },
      { $0.with { $0.promptMarkers = $0.promptMarkers.map { Array($0.prefix(8)) }; $0.replyMarkers = $0.replyMarkers.map { Array($0.prefix(8)) } } },
      { $0.with { $0.transcriptPath = nil } },
      // `missing` stays through every trim (review-anyver LOW-4): a few field names, and without them the self-check
      // would miss a change on the very lines that were cut.
      { $0.with { $0.promptMarkers = nil; $0.replyMarkers = nil } },
    ]
    var current = line
    for (index, trim) in trims.enumerated() {
      current = trim(current)
      if index > 0 { current.trimmed = true }
      if let data = SignalSpool.encode(current), data.count <= SignalSpool.maxLineBytes {
        return data + Data("\n".utf8)
      }
    }
    let bare = HookLine(envelope: line.envelope, event: line.event, isUnreadable: line.unreadable ?? false)
    // The agent id stays through every trim, as the origin does: without it, a sub-agent's line would read as
    // the pane's own.
    // So do a `Stop`'s task counts: without them a session with live teammates would read as having none.
    // And the tool's name, cut short (review-cl5d LOW-1): an agent's `SendMessage` with no recipient left still reads
    // as one, which holds (fail closed), never as a nameless tool call.
    let kept = bare.with {
      $0.origin = line.origin
      $0.agentID = line.agentID
      $0.toolName = SignalSpool.head(line.toolName, bytes: maxBareToolNameBytes)
      $0.toolUseID = line.toolUseID
      $0.backgroundTasks = line.backgroundTasks
      $0.tasks = line.tasks
      $0.missing = line.missing
      $0.trimmed = true
    }
    // The call's id stays as its name does, but never at the cap's cost: a line without it pairs with no other (`AgentSignal.toolUseID`), which keeps its call open, the stall side.
    if let data = SignalSpool.encode(kept), data.count <= SignalSpool.maxLineBytes { return data + Data("\n".utf8) }
    return (SignalSpool.encode(kept.with { $0.toolUseID = nil }) ?? Data()) + Data("\n".utf8)
  }

  /// An agent id is cut to this length (Claude's own are 17 characters; a teammate's is its name and team). Short
  /// enough that the bare line fits under the cap whatever its four texts hold: each byte is at most 6 once
  /// escaped, so 6 × (256 + 256 + 64 + 32) plus the keys stays under `SignalSpool.maxLineBytes`. A tool call's id is a
  /// fifth (32 more): a bare line that would pass the cap with it drops it.
  static let maxAgentIDBytes = 64
  /// The bare line's tool name is cut to this (`SendMessage` is 11 bytes; Claude's tool names are short), and every line's `tool_use_id` (Claude's are 30 bytes, `toolu_` and 24
  /// more): both lines of a call are cut alike, so they still pair.
  static let maxBareToolNameBytes = 32
  /// The tool a teammate or sub-agent sends a message with; only its recipient is copied (`message_to`), cut as an
  /// agent id is: it names an agent.
  static let sendMessageTool = "SendMessage"

  private static func clip(_ value: String?) -> String? {
    SignalSpool.head(value, bytes: SignalSpool.maxFieldBytes)
  }

  private static func clipName(_ value: String) -> String {
    SignalSpool.head(value, bytes: SignalSpool.maxFieldBytes) ?? ""
  }
}

/// A hook's stdin, read by top-level key only (review-s5 advisory). `tool_input` and
/// `tool_response` can hold whole files or deeply nested JSON: their values are never decoded, so a
/// depth-300 tool input costs nothing here. (Foundation's parser itself refuses nesting past about
/// 512 levels: the line is then unreadable, never a crash.)
private struct HookStdin: Decodable {
  /// Every top-level key, present even when its value is null.
  let keys: Set<String>
  private let texts: [String: String]
  let stopHookActive: Bool?
  let backgroundTaskCount: Int?
  let agentID: AgentID
  let tasks: TaskCounts?
  /// A `SendMessage`'s `tool_input.to`: the one value read inside `tool_input`, and only for that tool.
  let messageTo: String?

  /// `agent_id`: the sub-agent or in-process teammate the event happened in. No key, null and "" are the
  /// main chain (`readable(nil)`); a value that is no string is `unreadable`.
  enum AgentID: Equatable {
    case readable(String?)
    case unreadable
  }

  static let agentIDKey = "agent_id"
  static let textKeys = [
    "hook_event_name", "session_id", "transcript_path", "prompt_id", "source", "notification_type", "tool_name",
    "error", "reason", "trigger", "prompt", "last_assistant_message", "error_details", "permission_mode", "agent_type", "tool_use_id",
  ]

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: AnyKey.self)
    keys = Set(container.allKeys.map(\.stringValue))
    var texts: [String: String] = [:]
    for key in Self.textKeys {
      if let value = try? container.decodeIfPresent(String.self, forKey: AnyKey(key)) { texts[key] = value }
    }
    self.texts = texts
    stopHookActive = try? container.decodeIfPresent(Bool.self, forKey: AnyKey("stop_hook_active"))
    backgroundTaskCount = (try? container.decodeIfPresent([Opaque].self, forKey: AnyKey("background_tasks")))?.map(\.count)
    agentID = Self.agentID(in: container)
    tasks = Self.tasks(in: container)
    messageTo = texts["tool_name"] == ClaudeHookProjection.sendMessageTool ? Self.messageTo(in: container) : nil
  }

  /// `tool_input.to` when it is a string: one key of `tool_input`, nothing else of it decoded.
  private static func messageTo(in container: KeyedDecodingContainer<AnyKey>) -> String? {
    guard let input = try? container.nestedContainer(keyedBy: AnyKey.self, forKey: AnyKey("tool_input")) else { return nil }
    return (try? input.decodeIfPresent(String.self, forKey: AnyKey("to"))) ?? nil
  }

  /// A `Stop`'s `background_tasks` by their `type` words and its `session_crons`, counted (V1n: entries are
  /// `{id, type, status, description}`; the crons `{id, schedule, recurring, prompt}`). A teammate, a sub-agent
  /// and a background shell have counts of their own; every other entry is another background task — a
  /// monitor, a workflow, a word Corc does not know, an entry with no readable `type` — and so is a list
  /// that is no array (fail closed). A crons value that is no array counts as one.
  private static func tasks(in container: KeyedDecodingContainer<AnyKey>) -> TaskCounts? {
    let tasksKey = AnyKey("background_tasks")
    let cronsKey = AnyKey("session_crons")
    var counts = TaskCounts()
    if let entries = try? container.decodeIfPresent([TaskEntry].self, forKey: tasksKey) {
      for entry in entries {
        switch entry.type {
        case SessionDependents.teammateType?: counts.teammates += 1
        case SessionDependents.subAgentType?: counts.subAgents += 1
        case SessionDependents.shellType?: counts.shells += 1
        default: counts.others += 1
        }
      }
    } else if isPresent(tasksKey, in: container) {
      counts.others += 1
    }
    if let crons = try? container.decodeIfPresent([Opaque].self, forKey: cronsKey) {
      counts.crons = crons.count
    } else if isPresent(cronsKey, in: container) {
      counts.crons = 1
    }
    return counts == TaskCounts() ? nil : counts
  }

  /// The key is there with a value that is not null.
  private static func isPresent(_ key: AnyKey, in container: KeyedDecodingContainer<AnyKey>) -> Bool {
    container.contains(key) && (try? container.decodeNil(forKey: key)) != true
  }

  /// One `background_tasks` entry: only its `type` word is read.
  private struct TaskEntry: Decodable {
    let type: String?

    init(from decoder: Decoder) {
      let container = try? decoder.container(keyedBy: AnyKey.self)
      type = (try? container?.decodeIfPresent(String.self, forKey: AnyKey("type"))) ?? nil
    }
  }

  private static func agentID(in container: KeyedDecodingContainer<AnyKey>) -> AgentID {
    let key = AnyKey(agentIDKey)
    guard container.contains(key), (try? container.decodeNil(forKey: key)) != true else { return .readable(nil) }
    guard let id = try? container.decode(String.self, forKey: key) else { return .unreadable }
    return .readable(id.isEmpty ? nil : id)
  }

  func text(_ key: String) -> String? { texts[key] }

  /// An array element counted, never read.
  private struct Opaque: Decodable {
    init(from decoder: Decoder) {}
  }
}

/// A coding key for any name.
struct AnyKey: CodingKey {
  let stringValue: String
  var intValue: Int? { nil }

  init(_ name: String) { stringValue = name }
  init(stringValue: String) { self.stringValue = stringValue }
  init?(intValue: Int) { nil }
}

struct Envelope: Sendable, Equatable {
  let agent: String
  let generation: UInt64
  let at: Date
  /// When the helper was born (`born`); nil when it is not, or can't be, the helper's own birth.
  let born: Date?

  init(agent: String, generation: UInt64, at: Date, born: Date? = nil) {
    self.agent = SignalSpool.head(agent, bytes: SignalSpool.maxFieldBytes) ?? ""
    self.generation = generation
    self.at = at
    self.born = born.flatMap { $0 <= at ? $0 : nil }
  }
}

/// A `Stop`'s background tasks by kind, and its scheduled tasks: what the spool line keeps of them.
struct TaskCounts: Equatable {
  var teammates = 0
  var subAgents = 0
  /// Background shells (`SessionDependents.shellType`): OS children, held for by the process scan.
  var shells = 0
  /// Every other task: a monitor, a workflow, a kind Corc does not know or could not read.
  var others = 0
  var crons = 0
}

/// The v1 hook spool line. Keys are Claude's own field names where one exists.
private struct HookLine: Encodable {
  let envelope: Envelope
  let event: String
  var sessionID: String?
  var transcriptPath: String?
  var promptID: String?
  var source: String?
  var notificationType: String?
  var toolName: String?
  /// The tool call's `tool_use_id` (lane-mark9 item 1): its `PreToolUse` and `PostToolUse` pair by it. Kept through every trim, cut as the bare line's tool name is.
  var toolUseID: String?
  var error: String?
  var reason: String?
  var trigger: String?
  /// The session's permission mode as the hook saw it (`permission_mode`; not on every event).
  var permissionMode: String?
  var promptMarkers: [String]?
  /// "task-notification" for a prompt Claude submitted itself; nil for a typed one.
  var origin: String?
  /// The sub-agent or teammate the event happened in; nil for the main chain.
  var agentID: String?
  /// A `SendMessage`'s recipient (`tool_input.to`); nil for any other tool, or none read. Dropped by the last trim:
  /// a message whose recipient can't be read counts as one to the lead (fail closed).
  var messageTo: String?
  /// An agent's line: its `agent_type`. Dropped by the last trim: a name Corc has not seen holds (fail closed).
  var agentType: String?
  var replyHead: String?
  var replyLength: Int?
  var replyMarkers: [String]?
  /// The file that keeps the whole reply (`reply_file`, `reply_sha256`).
  var replyCapture: ReplyCapture.Reference?
  var requestTokens: Int?
  var limitTokens: Int?
  var backgroundTasks: Int?
  /// The background tasks by kind and the scheduled tasks; nil when a `Stop` listed none.
  var tasks: TaskCounts?
  var stopHookActive: Bool?
  var missing: [String]?
  var unreadable: Bool?
  var trimmed: Bool?

  init(envelope: Envelope, event: String, isUnreadable: Bool) {
    self.envelope = envelope
    self.event = event
    self.unreadable = isUnreadable ? true : nil
  }

  func with(_ change: (inout HookLine) -> Void) -> HookLine {
    var copy = self
    change(&copy)
    return copy
  }

  enum CodingKeys: String, CodingKey {
    case v, src, agent, gen, at, born, event
    case sessionID = "session_id"
    case transcriptPath = "transcript_path"
    case promptID = "prompt_id"
    case source
    case notificationType = "notification_type"
    case toolName = "tool_name"
    case toolUseID = "tool_use_id"
    case error, reason, trigger
    case permissionMode = "permission_mode"
    case promptMarkers = "prompt_markers"
    case origin
    case agentID = "agent_id"
    case messageTo = "message_to"
    case agentType = "agent_type"
    case replyHead = "reply_head"
    case replyLength = "reply_length"
    case replyMarkers = "reply_markers"
    case replyFile = "reply_file"
    case replyDigest = "reply_sha256"
    case requestTokens = "request_tokens"
    case limitTokens = "limit_tokens"
    case backgroundTasks = "background_tasks"
    case teammates = "background_teammates"
    case subAgents = "background_subagents"
    case shells = "background_shells"
    case otherTasks = "background_other"
    case sessionCrons = "session_crons"
    case stopHookActive = "stop_hook_active"
    case missing, unreadable, trimmed
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(SignalSpool.formatVersion, forKey: .v)
    try container.encode(SignalSpool.hookSource, forKey: .src)
    try container.encode(envelope.agent, forKey: .agent)
    try container.encode(envelope.generation, forKey: .gen)
    try container.encode(envelope.at.timeIntervalSince1970, forKey: .at)
    try container.encodeIfPresent(envelope.born?.timeIntervalSince1970, forKey: .born)
    try container.encode(event, forKey: .event)
    try container.encodeIfPresent(sessionID, forKey: .sessionID)
    try container.encodeIfPresent(transcriptPath, forKey: .transcriptPath)
    try container.encodeIfPresent(promptID, forKey: .promptID)
    try container.encodeIfPresent(source, forKey: .source)
    try container.encodeIfPresent(notificationType, forKey: .notificationType)
    try container.encodeIfPresent(toolName, forKey: .toolName)
    try container.encodeIfPresent(toolUseID, forKey: .toolUseID)
    try container.encodeIfPresent(error, forKey: .error)
    try container.encodeIfPresent(reason, forKey: .reason)
    try container.encodeIfPresent(trigger, forKey: .trigger)
    try container.encodeIfPresent(permissionMode, forKey: .permissionMode)
    try container.encodeIfPresent(promptMarkers, forKey: .promptMarkers)
    try container.encodeIfPresent(origin, forKey: .origin)
    try container.encodeIfPresent(agentID, forKey: .agentID)
    try container.encodeIfPresent(messageTo, forKey: .messageTo)
    try container.encodeIfPresent(agentType, forKey: .agentType)
    try container.encodeIfPresent(replyHead, forKey: .replyHead)
    try container.encodeIfPresent(replyLength, forKey: .replyLength)
    try container.encodeIfPresent(replyMarkers, forKey: .replyMarkers)
    try container.encodeIfPresent(replyCapture?.file, forKey: .replyFile)
    try container.encodeIfPresent(replyCapture?.digest, forKey: .replyDigest)
    try container.encodeIfPresent(requestTokens, forKey: .requestTokens)
    try container.encodeIfPresent(limitTokens, forKey: .limitTokens)
    try container.encodeIfPresent(backgroundTasks, forKey: .backgroundTasks)
    if let tasks {
      let nonZero = { (count: Int) in count > 0 ? count : nil }
      try container.encodeIfPresent(nonZero(tasks.teammates), forKey: .teammates)
      try container.encodeIfPresent(nonZero(tasks.subAgents), forKey: .subAgents)
      try container.encodeIfPresent(nonZero(tasks.shells), forKey: .shells)
      try container.encodeIfPresent(nonZero(tasks.others), forKey: .otherTasks)
      try container.encodeIfPresent(nonZero(tasks.crons), forKey: .sessionCrons)
    }
    try container.encodeIfPresent(stopHookActive, forKey: .stopHookActive)
    try container.encodeIfPresent(missing, forKey: .missing)
    try container.encodeIfPresent(unreadable, forKey: .unreadable)
    try container.encodeIfPresent(trimmed, forKey: .trimmed)
  }
}
