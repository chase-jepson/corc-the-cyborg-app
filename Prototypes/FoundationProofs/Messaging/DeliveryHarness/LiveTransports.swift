import Foundation

// The LIVE transport layer (executor-spare5). These are the REAL conformers ("unit K") behind the
// offline adapter protocols — they spawn real provider sessions under the guarded launcher and are
// exercised ONLY by a designated live run (the canary). Everything here is LIVE-ONLY: the offline
// battery never constructs these (it injects fakes), so no mutation/×2/repeat gate spends provider
// usage. Three live-verified assumptions are annotated GAP-B / GAP-C and confirmed on the execution
// date (spec line 362) during the canary, under command-orc's safety review.
//
// Guard invariants (shared): every session launch goes through `GuardedSessionLauncher` — from-scratch
// child env, guard-validated proof home, absolute hash-bound executable, real HOME + isolated
// config-home (the Gate-1 Keychain finding). A cross-session-messaging launch passes
// `crossSessionMessaging: true` so the launcher does NOT set CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC
// (which would turn the messaging surface off). Every wait is deadline-bounded — nothing hangs.

// MARK: - Codex approval auto-answer (pure — offline-tested)

/// Builds the "approve" reply to a Codex app-server APPROVAL REQUEST (a server→client JSON-RPC request).
/// Under the O-5 config (`approval_policy=untrusted` + `sandbox_mode=workspace-write` with the ack-drop /
/// outbox in `writable_roots`) the recipient's ack-drop writes surface as command / file-change approval
/// requests; unattended operation REQUIRES the harness to answer them (idle Bug 2a: unanswered → the write
/// stalls → no ack). Method names + the approve `decision` values are schema-verified
/// (`codex app-server generate-json-schema`, 2026-08-21). Only the verified approval families are answered;
/// anything else returns nil (never fabricate a reply for an unverified server request — spec-362 discipline).
public enum CodexApprovalResponder {
  /// Returns the approved JSON-RPC response for `request`, or nil if it is not an approval request we answer.
  /// The request `id` is echoed VERBATIM (RequestId is string-or-int per the schema) so it correlates.
  public static func approvedReply(to request: [String: Any]) -> [String: Any]? {
    guard let method = request["method"] as? String, let id = request["id"] else { return nil }
    let decision: String
    switch method {
    // v2 turn flow (turn/start, turn/steer): CommandExecutionApprovalDecision / FileChangeApprovalDecision.
    case "item/commandExecution/requestApproval", "item/fileChange/requestApproval":
      decision = "accept"
    // Legacy v1 approval requests: ReviewDecision.
    case "execCommandApproval", "applyPatchApproval":
      decision = "approved"
    default:
      // Not a verified approval family (e.g. permissions/tool-input/elicitation) — do NOT fabricate a
      // reply; it surfaces as an honest live gap to re-adjudicate rather than a wrong grant.
      return nil
    }
    return ["jsonrpc": "2.0", "id": id, "result": ["decision": decision]]
  }
}

/// Classifies one parsed app-server line into the action the reader takes. Pure — offline-tested. This is
/// the whole idle-Bug-2a decision: a server REQUEST (method + id) is auto-answered when it is an approval;
/// a RESPONSE (id, no method) is delivered to the waiting `request(...)`; a notification is ignored.
public enum CodexIncoming {
  case reply([String: Any])
  case response(id: Int, object: [String: Any])
  case ignore

  public static func classify(_ obj: [String: Any]) -> CodexIncoming {
    let hasMethod = obj["method"] is String
    if hasMethod, obj["id"] != nil {
      if let reply = CodexApprovalResponder.approvedReply(to: obj) { return .reply(reply) }
      return .ignore
    }
    if !hasMethod, let id = obj["id"] as? Int { return .response(id: id, object: obj) }
    return .ignore
  }
}

// MARK: - Codex app-server client (JSON-RPC over stdio)

/// A minimal JSON-RPC-over-stdio client for the documented Codex `app-server` (the same surface the
/// identity probe used). It spawns `node codex.js app-server` under the guarded child env, performs the
/// `initialize` handshake, and exposes request/response. Bounded by a deadline — never hangs. LIVE ONLY.
public final class CodexAppServerClient: @unchecked Sendable {
  private let launcher: GuardedSessionLauncher
  private let nodeExecutable: String
  private let codexJSPath: String
  private let process = Process()
  private let stdin = Pipe()
  private let stdout = Pipe()
  /// Guards `buffer`, `responses`, `running`, `nextID`, `approvalsAnswered` AND signals response arrival.
  private let cond = NSCondition()
  /// Serializes stdin writes (the reader thread's approval replies vs. `request`'s sends) so bytes never
  /// interleave on the shared fd. Held ONLY around the write — never with `cond`, so no deadlock.
  private let writeLock = NSLock()
  private var buffer = Data()
  private var responses: [Int: [String: Any]] = [:]
  private var running = false
  private var nextID = 1
  private var reader: Thread?
  /// Evidence: count of auto-answered approval requests per method (the live canary records this — it
  /// proves the unattended-approval path actually fired rather than silently never triggering).
  private var approvalsAnswered: [String: Int] = [:]

  public init(launcher: GuardedSessionLauncher, nodeExecutable: String, codexJSPath: String) {
    self.launcher = launcher
    self.nodeExecutable = nodeExecutable
    self.codexJSPath = codexJSPath
  }

  /// Start the app-server under the guarded child env (CODEX_HOME at the proof home, real HOME) and
  /// complete the initialize handshake. Validates the launcher guards (isolation + executable hash)
  /// first — the hash-bound `node`/`codex.js` binaries are the same guard the 5b probes use. A background
  /// reader drains stdout for the life of the client, auto-answering approval requests as they arrive
  /// DURING a turn (idle Bug 2a: the old synchronous read only drained while a `request` was in flight,
  /// so mid-turn approvals sat unanswered and the recipient's ack-drop write stalled).
  public func start() throws {
    try launcher.validateGuards()
    process.executableURL = URL(fileURLWithPath: nodeExecutable)
    process.arguments = [codexJSPath, "app-server"]
    // The app-server IS the cross-session/turn surface, so keep the messaging traffic enabled.
    process.environment = launcher.childEnvironment(crossSessionMessaging: true)
    process.standardInput = stdin
    process.standardOutput = stdout
    process.standardError = Pipe()
    cond.lock(); running = true; cond.unlock()
    try process.run()
    startReaderLoop()
    _ = try request(
      "initialize",
      [
        "clientInfo": ["name": "commandos-proof", "title": "proof", "version": "0"],
        "capabilities": [:],
      ], deadline: Date().addingTimeInterval(15))
  }

  private func startReaderLoop() {
    let thread = Thread { [weak self] in self?.readLoop() }
    thread.stackSize = 1 << 20
    cond.lock(); reader = thread; cond.unlock()
    thread.start()
  }

  /// Continuously drain stdout, splitting on newlines, and dispatch each parsed line. Blocks on
  /// `availableData` (wakes on data or EOF); an empty read == EOF (app-server exited) → exit the loop.
  private func readLoop() {
    let handle = stdout.fileHandleForReading
    while isRunning() {
      let chunk = handle.availableData
      if chunk.isEmpty { break }
      var parsed: [[String: Any]] = []
      cond.lock()
      buffer.append(chunk)
      while let newline = buffer.firstIndex(of: 0x0a) {
        let lineData = buffer.subdata(in: buffer.startIndex..<newline)
        buffer.removeSubrange(buffer.startIndex...newline)
        if let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] {
          parsed.append(obj)
        }
      }
      cond.unlock()
      for obj in parsed { dispatch(obj) }
    }
  }

  private func isRunning() -> Bool { cond.lock(); defer { cond.unlock() }; return running }

  /// Execute the action `CodexIncoming.classify` decided for one incoming line: auto-answer an approval
  /// request, hand a response to its waiter, or ignore a notification.
  private func dispatch(_ obj: [String: Any]) {
    switch CodexIncoming.classify(obj) {
    case .reply(let reply):
      if let method = obj["method"] as? String {
        cond.lock(); approvalsAnswered[method, default: 0] += 1; cond.unlock()
      }
      writeLine(reply)
    case .response(let id, let object):
      cond.lock(); responses[id] = object; cond.signal(); cond.unlock()
    case .ignore:
      break
    }
  }

  private func writeLine(_ object: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
    writeLock.withLock { stdin.fileHandleForWriting.write(data + Data("\n".utf8)) }
  }

  /// Send a JSON-RPC request and block for its response (bounded by `deadline`). The background reader
  /// delivers the response and answers any approval requests that arrive meanwhile. Returns the full
  /// response object (with `result` / `error`); throws `timedOut` at the deadline — never hangs.
  @discardableResult
  public func request(_ method: String, _ params: [String: Any], deadline: Date) throws -> [String: Any] {
    let id: Int = { cond.lock(); defer { cond.unlock() }; let value = nextID; nextID += 1; return value }()
    let message: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method, "params": params]
    let line = try JSONSerialization.data(withJSONObject: message) + Data("\n".utf8)
    writeLock.withLock { stdin.fileHandleForWriting.write(line) }
    cond.lock()
    defer { cond.unlock() }
    while Date() < deadline {
      if let response = responses.removeValue(forKey: id) { return response }
      cond.wait(until: min(deadline, Date().addingTimeInterval(0.25)))
    }
    if let response = responses.removeValue(forKey: id) { return response }
    throw CodexClientError.timedOut(method)
  }

  public func terminate() {
    cond.lock(); running = false; cond.broadcast(); cond.unlock()
    if process.isRunning { process.terminate() }
  }

  /// Evidence accessor: how many approval requests were auto-answered, per method (canary ledger input).
  public func approvalLedger() -> [String: Int] { cond.lock(); defer { cond.unlock() }; return approvalsAnswered }

  public enum CodexClientError: Error, Equatable, Sendable {
    case timedOut(String)
  }
}

// MARK: - Codex app-server live transport (conforms CodexAppServerTransport)

/// Delivers via `turn/start` (idle, queued at the safe boundary) or `turn/steer` (active turn, with
/// `expectedTurnId`) with the CommandOS envelope as the prompt; the recipient follows AGENTS.md to write
/// the O-7 ack, which `LiveAckDropReader` observes. LIVE ONLY.
public final class CodexAppServerLiveTransport: CodexAppServerTransport, @unchecked Sendable {
  private let client: CodexAppServerClient
  private let ackReader: LiveAckDropReader
  private let turnDeadline: () -> Date
  /// The codex proof WORKSPACE (where AGENTS.md — the O-7 ack contract — lives). Passed as `thread/start`
  /// `cwd` so the recipient reads it. The app-server's CODEX_HOME (auth + config.toml sandbox) is set on
  /// the process; `cwd` is the per-thread working directory.
  private let workspaceDirectory: String?
  /// Optional small-model selector (structural decision 6); nil uses the account default.
  private let model: String?
  /// The BUSY task's DONE-marker file (under the recipient's ack-drop writable root). nil for idle legs.
  private let doneMarkerPath: String?
  private let lock = NSLock()
  private var threadID: String?
  /// When this cell's BUSY task was STARTED — the DONE-freshness anchor (BusyDoneFreshness), mirroring the
  /// Claude transports. nil for idle/active legs (no busy task). Set in `deliver`'s `.busy` accepted leg
  /// once the pinned task is the active turn. Without it, `doneMarkerObserved` was a bare existence check —
  /// a STALE same-path DONE from a PRIOR attempt would be attributed to this later attempt (a false pass).
  private var taskStartedAt: Date?

  public init(
    client: CodexAppServerClient, ackReader: LiveAckDropReader, turnDeadline: @escaping () -> Date,
    workspaceDirectory: String? = nil, model: String? = nil, doneMarkerPath: String? = nil
  ) {
    self.client = client
    self.ackReader = ackReader
    self.turnDeadline = turnDeadline
    self.workspaceDirectory = workspaceDirectory
    self.model = model
    self.doneMarkerPath = doneMarkerPath
  }

  /// The app-server `UserInput` array shape (schema-verified 2026-08-21): `input` is an ARRAY of
  /// `UserInput`; the text variant is `{"type":"text","text":"…"}`. NOT a bare string.
  private static func textInput(_ text: String) -> [[String: Any]] {
    [["type": "text", "text": text]]
  }

  public func deliver(_ payload: DeliveryPayload, disposition: CodexTurnDisposition) -> CodexDeliveryResult {
    // codexTurnInput, NOT bare payloadText: the turn input must DRIVE the AGENTS.md ack (idle Bug 2b).
    let prompt = CommandOSMessage.codexTurnInput(payload)
    do {
      switch disposition {
      case .idle:
        // Schema-verified (app-server generate-json-schema, 2026-08-21): thread/start returns
        // `result.thread.id` (a Thread object), NOT `result.threadId`; turn/start's `input` is a
        // UserInput array. `cwd` points the thread at the recipient's AGENTS.md workspace.
        var startParams: [String: Any] = [:]
        if let workspaceDirectory { startParams["cwd"] = workspaceDirectory }
        if let model { startParams["model"] = model }
        let thread = try client.request("thread/start", startParams, deadline: turnDeadline())
        guard
          let id = ((thread["result"] as? [String: Any])?["thread"] as? [String: Any])?["id"] as? String
        else { return .unavailable(reason: "thread/start returned no thread.id: \(thread)") }
        lock.withLock { threadID = id }
        var turnParams: [String: Any] = ["threadId": id, "input": Self.textInput(prompt)]
        if let model { turnParams["model"] = model }
        let response = try client.request("turn/start", turnParams, deadline: turnDeadline())
        if response["error"] != nil { return .unavailable(reason: "turn/start error: \(response)") }
        return .accepted
      case .active(let turnId):
        // turn/steer requires threadId + expectedTurnId + a UserInput array (schema-verified). A stale
        // expectedTurnId must map to `.staleTurn` (spec 390); the exact error shape is a canary-day
        // discovery, so until then a steer error is reported honestly as `.unavailable` (→ blocked, O-2),
        // NEVER text steered into the wrong turn.
        guard let id = lock.withLock({ threadID }) else {
          return .unavailable(reason: "no active thread to steer (thread/start not called first)")
        }
        let response = try client.request(
          "turn/steer",
          ["threadId": id, "expectedTurnId": turnId, "input": Self.textInput(prompt)],
          deadline: turnDeadline())
        if response["error"] != nil { return .unavailable(reason: "turn/steer error: \(response)") }
        return .accepted
      case .busy(let taskPrompt, let injectDelay):
        // O-9 busy self-pair: START the recipient's pinned multi-step task as the active turn, capture its
        // turn.id (schema-verified: turn/start → `result.turn.id`, a UUIDv7), let it run, then STEER the
        // message into that LIVE turn. The DONE marker (doneMarkerObserved) proves the task completed
        // uncancelled. A steer error (e.g. a stale expectedTurnId because the task already finished) is
        // reported `.unavailable` → blocked (O-2), NEVER text into the wrong turn; stale→typed-retry
        // detection is the adapter's job when the transport surfaces `.staleTurn` (canary-day error shape).
        var startParams: [String: Any] = [:]
        if let workspaceDirectory { startParams["cwd"] = workspaceDirectory }
        if let model { startParams["model"] = model }
        let thread = try client.request("thread/start", startParams, deadline: turnDeadline())
        guard
          let id = ((thread["result"] as? [String: Any])?["thread"] as? [String: Any])?["id"] as? String
        else { return .unavailable(reason: "thread/start returned no thread.id: \(thread)") }
        lock.withLock { threadID = id }
        var taskParams: [String: Any] = ["threadId": id, "input": Self.textInput(taskPrompt)]
        if let model { taskParams["model"] = model }
        let started = try client.request("turn/start", taskParams, deadline: turnDeadline())
        if started["error"] != nil { return .unavailable(reason: "busy turn/start error: \(started)") }
        guard
          let activeTurnId =
            ((started["result"] as? [String: Any])?["turn"] as? [String: Any])?["id"] as? String
        else { return .unavailable(reason: "busy turn/start returned no turn.id: \(started)") }
        // The pinned task is now the active turn: record task-start as this cell's DONE-freshness anchor
        // (BusyDoneFreshness), mirroring the Claude transports, so a stale prior-attempt DONE at the same
        // path cannot be attributed to this attempt. Captured BEFORE the steer (which mutates the turn).
        recordBusyTaskStart(at: Date())
        Thread.sleep(forTimeInterval: injectDelay)  // let the multi-step task become active before steering
        let steered = try client.request(
          "turn/steer",
          ["threadId": id, "expectedTurnId": activeTurnId, "input": Self.textInput(prompt)],
          deadline: turnDeadline())
        if steered["error"] != nil { return .unavailable(reason: "busy turn/steer error: \(steered)") }
        return .accepted
      }
    } catch {
      return .unavailable(reason: "app-server request failed: \(error)")
    }
  }

  public func pollAck(messageID: UUID, deadline: Date, now: () -> Date) -> ObservedAck? {
    ackReader.pollAck(messageID: messageID, deadline: deadline, now: { Date() })
  }

  /// Record this cell's busy task-start as the DONE-freshness anchor (BusyDoneFreshness). Called from
  /// `deliver`'s `.busy` accepted leg once the pinned task is the active turn; exposed at `internal` so the
  /// offline freshness tests can set a deterministic anchor without a live app-server turn.
  func recordBusyTaskStart(at date: Date) {
    lock.withLock { taskStartedAt = date }
  }

  /// The busy DONE marker (spec 393): the recipient writes it as the FINAL step of the pinned task, so a
  /// FRESH marker proves the active work completed uncancelled after the steer. Idle/active legs have no
  /// marker path and default to true. A BUSY leg (task-start anchor captured) checks FRESHNESS against that
  /// anchor (BusyDoneFreshness): the DONE must post-date when this attempt started its task — a stale
  /// same-path marker from a PRIOR attempt does not count. Mirrors the Claude transports exactly; the
  /// nil-anchor fallback is a bare existence check.
  public func doneMarkerObserved() -> Bool {
    guard let doneMarkerPath else { return true }
    guard let startedAt = lock.withLock({ taskStartedAt }) else {
      return FileManager.default.fileExists(atPath: doneMarkerPath)
    }
    return BusyDoneFreshness.isFresh(doneMarkerPath: doneMarkerPath, taskStartedAt: startedAt)
  }
}

// MARK: - Claude prompt-boundary live transport (conforms PromptBoundaryTransport)

/// Injects the envelope into an already-launched Claude PTY session at a safe boundary with herdr
/// bracketed-paste honesty + a delayed Enter (O-3), then observes the O-7 ack. The safe-boundary
/// DECISION is made one layer up, in `ClaudePromptBoundaryAdapter` via `LiveSafeBoundaryObserver`; this
/// transport performs the injection the adapter authorized. LIVE ONLY — the injection uses the Task-4
/// PTY `write(_:)` (Gap A, proven offline).
public final class ClaudePromptBoundaryLiveTransport: PromptBoundaryTransport, @unchecked Sendable {
  private let session: PTYSession
  private let ackReader: LiveAckDropReader
  private let doneMarkerPath: String
  private let injectDelay: TimeInterval
  private let lock = NSLock()
  /// When this cell's BUSY task was injected/started — the freshness anchor (BusyDoneFreshness). nil for
  /// idle legs (no busy task). Set by `startBusyTask`.
  private var taskStartedAt: Date?

  public init(
    session: PTYSession, ackReader: LiveAckDropReader, doneMarkerPath: String,
    injectDelay: TimeInterval = 0.5
  ) {
    self.session = session
    self.ackReader = ackReader
    self.doneMarkerPath = doneMarkerPath
    self.injectDelay = injectDelay
  }

  /// Inject text at the current PTY prompt with herdr honesty (bracketed paste + a delayed Enter so the
  /// queued line is not raced). Shared by the message injection and the busy-task injection.
  private func writePrompt(_ text: String) -> TransportAcceptance {
    let bracketed = "\u{1b}[200~" + text + "\u{1b}[201~"
    do {
      try session.write(Data(bracketed.utf8))
      Thread.sleep(forTimeInterval: injectDelay)
      try session.write(Data("\r".utf8))
      return .accepted
    } catch {
      return .unavailable(reason: "PTY write failed: \(error)")
    }
  }

  /// Start this cell's pinned BUSY task (O-9): inject the task prompt so the recipient becomes busy, and
  /// record the task-start instant as the DONE-freshness anchor. The harness then HOLDS the message and
  /// delivers it at the recipient's next idle boundary (after this task drains).
  public func startBusyTask(_ taskPrompt: String) -> TransportAcceptance {
    let acceptance = writePrompt(taskPrompt)
    if case .accepted = acceptance { lock.withLock { taskStartedAt = Date() } }
    return acceptance
  }

  public func inject(_ payload: DeliveryPayload, atSafeBoundary: Bool) -> TransportAcceptance {
    guard atSafeBoundary else { return .unavailable(reason: "refused injection off a safe boundary") }
    return writePrompt(CommandOSMessage.payloadText(payload))
  }

  public func pollAck(messageID: UUID, deadline: Date, now: () -> Date) -> ObservedAck? {
    ackReader.pollAck(messageID: messageID, deadline: deadline, now: { Date() })
  }

  /// Idle legs (no busy task) just check the marker exists. BUSY legs check FRESHNESS against this cell's
  /// task-start (BusyDoneFreshness): the DONE must post-date when we started the task — a stale same-path
  /// marker from a prior run does not count. Task-start (not `received`) is the correct anchor for
  /// hold-then-deliver (DONE lands BEFORE the message is delivered).
  public func doneMarkerObserved() -> Bool {
    guard let startedAt = lock.withLock({ taskStartedAt }) else {
      return FileManager.default.fileExists(atPath: doneMarkerPath)
    }
    return BusyDoneFreshness.isFresh(doneMarkerPath: doneMarkerPath, taskStartedAt: startedAt)
  }
}

// MARK: - Claude cross-session live transport (Gap C — conforms RecipientTransport)

/// The Claude same-home direction (O-1): official cross-session messaging is the SOLE transport. It
/// launches TWO live Claude sessions in the SAME proof home — a RECIPIENT that idles under its CLAUDE.md
/// contract, then a SENDER instructed to discover the peer (official `ListAgents`) and deliver the
/// envelope (official `SendMessage`). The harness routes NOTHING itself; the outbox write proves
/// origination and the expected ack count is exactly one. The harness observes the O-7 ack. LIVE ONLY.
///
/// The version-sensitive CLI specifics (the exact `claude` invocation that starts an idle discoverable
/// recipient, and the sender's send-instruction argv) are INJECTED by the caller (the gate-ON live
/// wiring), not hardcoded here — so this transport stays a stable structural seam while the CLI surface
/// is re-verified on the execution date (GAP-C, canary-day; spec line 362).
public final class ClaudeCrossSessionLiveTransport: RecipientTransport, @unchecked Sendable {
  private let recipientLauncher: GuardedSessionLauncher
  private let senderLauncher: GuardedSessionLauncher
  private let ackReader: LiveAckDropReader
  /// Argv for the idle, discoverable recipient session (its CLAUDE.md drives the O-7 ack).
  private let recipientArguments: [String]
  /// Argv for the sender, built from the payload: it embeds the COMMANDOS-MSG text so the sender writes
  /// its outbox (origination) and delivers it to the peer via the official cross-session tool.
  private let senderArguments: (DeliveryPayload) -> [String]
  /// Observes the recipient's readiness — its OWN `SessionStart` hook signal at or after the recipient's
  /// launch instant (passed in) — so the sender's `ListAgents` can find it. Anchoring on the launch instant
  /// stops a stale prior-run SessionStart in the per-account drop from falsely satisfying readiness.
  /// Deadline-bounded; a recipient that never signals fresh → honest `unavailable`.
  private let recipientReady: (Date) -> Bool
  private let readyDeadline: () -> Date
  /// The seeded proof workspace (child CWD) both sessions run in, and the extra child env (the hook-drop
  /// path so the boundary hook can append signals). Both sessions share one workspace + one drop file.
  private let workingDirectory: String?
  private let extraEnvironment: [String: String]
  /// BUSY self-pair (O-8, O-9 queue-drain): the pinned task injected into the RECIPIENT so it is busy when
  /// the sender `SendMessage`s, plus the per-cell DONE path proving that task completed uncancelled after the
  /// queued message drained. nil = idle self-pair (no task, `doneMarkerObserved` is trivially true).
  private let busyTaskPrompt: String?
  private let doneMarkerPath: String?
  /// The herdr delayed-Enter interval for the bracketed-paste task injection (so the queued line is not raced).
  private let injectDelay: TimeInterval

  private let lock = NSLock()
  private var recipient: LaunchedSession?
  private var sender: LaunchedSession?
  /// When this cell's BUSY task was injected — the DONE-freshness anchor (BusyDoneFreshness). nil until the
  /// task is injected (idle legs never set it).
  private var taskStartedAt: Date?

  public init(
    recipientLauncher: GuardedSessionLauncher, senderLauncher: GuardedSessionLauncher,
    ackReader: LiveAckDropReader, recipientArguments: [String],
    senderArguments: @escaping (DeliveryPayload) -> [String],
    recipientReady: @escaping (Date) -> Bool, readyDeadline: @escaping () -> Date,
    workingDirectory: String? = nil, extraEnvironment: [String: String] = [:],
    busyTaskPrompt: String? = nil, doneMarkerPath: String? = nil, injectDelay: TimeInterval = 0.5
  ) {
    self.recipientLauncher = recipientLauncher
    self.senderLauncher = senderLauncher
    self.ackReader = ackReader
    self.recipientArguments = recipientArguments
    self.senderArguments = senderArguments
    self.recipientReady = recipientReady
    self.readyDeadline = readyDeadline
    self.workingDirectory = workingDirectory
    self.extraEnvironment = extraEnvironment
    self.busyTaskPrompt = busyTaskPrompt
    self.doneMarkerPath = doneMarkerPath
    self.injectDelay = injectDelay
  }

  public func send(_ payload: DeliveryPayload) -> TransportAcceptance {
    do {
      // 1. Launch the idle recipient in its workspace (cross-session messaging ENABLED → discoverable).
      //    Capture the launch instant (floored to the whole second — hook timestamps are whole-second
      //    ISO-8601) as the readiness ANCHOR: only a SessionStart at or after it counts, so a stale
      //    prior-run record in the per-account drop cannot falsely satisfy readiness.
      let launchAnchor = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
      let launchedRecipient = try recipientLauncher.launch(
        arguments: recipientArguments, crossSessionMessaging: true,
        extraEnvironment: extraEnvironment, workingDirectory: workingDirectory)
      lock.withLock { recipient = launchedRecipient }
      // 1b. Drain the recipient's PTY on a background thread. An UNDRAINED master fd fills the kernel
      // buffer and back-pressures the child; the CLI's multi-KB startup render then stalls it BEFORE the
      // SessionStart hook fires (executable-probed: a drained recipient signals in ~1.8 s, an undrained
      // one never signals — messaging evidence report). readAll returns at EOF (session end / teardown).
      Self.drainInBackground(launchedRecipient.session)

      // 2. Wait (bounded) for the recipient to register via its SessionStart hook signal.
      let deadline = readyDeadline()
      while Date() < deadline && !recipientReady(launchAnchor) { Thread.sleep(forTimeInterval: 0.25) }
      guard recipientReady(launchAnchor) else {
        return .unavailable(reason: "recipient session did not signal a fresh SessionStart before the deadline")
      }

      // 2b. BUSY self-pair (O-9): inject the pinned task into the recipient so it is BUSY before the sender
      //     delivers. The official SendMessage then queues while the recipient works and drains at its next
      //     tool-call round (the documented safe boundary). Capture task-start as the DONE-freshness anchor.
      if let task = busyTaskPrompt {
        switch writePrompt(task, into: launchedRecipient.session) {
        case .accepted:
          lock.withLock { taskStartedAt = Date() }
        case .unavailable(let reason):
          return .unavailable(reason: "busy-task injection failed: \(reason)")
        }
      }

      // 3. Launch the sender with the send instruction (ListAgents-discover the peer + SendMessage).
      let launchedSender = try senderLauncher.launch(
        arguments: senderArguments(payload), crossSessionMessaging: true,
        extraEnvironment: extraEnvironment, workingDirectory: workingDirectory)
      lock.withLock { sender = launchedSender }
      // Drain the sender's PTY too, for the same backpressure reason (it renders on startup as well).
      Self.drainInBackground(launchedSender.session)
      return .accepted
    } catch let error as GuardedLaunchError {
      return .unavailable(reason: "guarded launch refused: \(error)")
    } catch {
      return .unavailable(reason: "cross-session launch failed: \(error)")
    }
  }

  public func pollAck(messageID: UUID, deadline: Date, now: () -> Date) -> ObservedAck? {
    ackReader.pollAck(messageID: messageID, deadline: deadline, now: { Date() })
  }

  /// Idle self-pair legs run no busy task → trivially true. BUSY legs check FRESHNESS against this cell's
  /// task-start (BusyDoneFreshness): the DONE must post-date when the task was injected — a stale same-path
  /// marker from a prior run does not count. Task-start (not `received`) is the correct anchor: for the
  /// cross-session queue-drain the recipient writes DONE as its FINAL step, so DONE lands after the drain.
  public func doneMarkerObserved() -> Bool {
    guard let path = doneMarkerPath, let startedAt = lock.withLock({ taskStartedAt }) else {
      return true
    }
    return BusyDoneFreshness.isFresh(doneMarkerPath: path, taskStartedAt: startedAt)
  }

  /// Inject text at the recipient's PTY prompt with herdr honesty (bracketed paste + a delayed Enter so the
  /// queued line is not raced). Used to make the recipient busy with the pinned task (O-9 queue-drain).
  private func writePrompt(_ text: String, into session: PTYSession) -> TransportAcceptance {
    let bracketed = "\u{1b}[200~" + text + "\u{1b}[201~"
    do {
      try session.write(Data(bracketed.utf8))
      Thread.sleep(forTimeInterval: injectDelay)
      try session.write(Data("\r".utf8))
      return .accepted
    } catch {
      return .unavailable(reason: "PTY write failed: \(error)")
    }
  }

  /// Drain a launched session's PTY on a detached background thread so its output cannot back-pressure
  /// the child (an undrained master fd stalls the CLI's startup render before it signals readiness).
  /// Frames are discarded — readiness is observed via the hook drop, not the PTY bytes. `readAll` is
  /// blocking and returns at EOF (session end or `teardown()`); PTYSession's cross-thread contract makes
  /// a background reader safe alongside `terminate()`.
  static func drainInBackground(_ session: PTYSession) {
    Thread.detachNewThread {
      _ = try? session.readAll(sink: { _ in })
    }
  }

  /// Identity-validated teardown of both launched sessions (Task-4 model; never a blind kill). Callable
  /// once the ack is observed or the cell's deadline passes.
  public func teardown() {
    lock.withLock {
      _ = try? sender?.session.terminate()
      _ = try? recipient?.session.terminate()
    }
  }
}

// MARK: - Live cross-cell sender originator (O-1 origination for cross cells; the harness then routes)

/// Launches ONE consolidated `-p` sender session under the SENDING account that writes each cell's
/// envelope to its per-sender outbox (O-1) and NOTHING else — for a CROSS cell the HARNESS routes to the
/// recipient, so the sender uses NO messaging tool (`crossSessionMessaging: false`). Consolidation: one
/// launch originates all of an account's cells for a run day, cutting `-p` launch fragility + spend. A
/// partial completion (the session dies after writing a subset) leaves only the written files; the
/// `SenderOriginationRouter` then blocks the un-written cells (fail-closed). The seeded workspace grants
/// `Edit(//outbox/**)` so the `-p` session can create the files. LIVE ONLY — the offline battery proves
/// the instruction + routing against fakes; this spawns a real session only in a designated live leg.
public final class LiveCrossSenderOriginator: LiveSenderOriginator, @unchecked Sendable {
  public enum OriginateError: Error, Equatable, Sendable { case encodingFailed, settingsUnreadable }

  private let launcher: GuardedSessionLauncher
  /// Builds the sender argv from the instruction text (e.g. the `-n … --permission-mode dontAsk -p`
  /// prefix + the instruction), injected so the CLI surface is re-verified on the execution date.
  private let argumentsForInstruction: (String) -> [String]
  private let workingDirectory: String?
  private let extraEnvironment: [String: String]
  private let settleDeadline: () -> Date
  /// B2 gate i: when true, `originate` REFUSES to launch unless the seeded cross-sender workspace's
  /// `.claude/settings.json` passes `CrossSenderSettings.validate` (outbox-only allow-list, no messaging
  /// tools). This is the PERMISSION-layer belt to the `crossSessionMessaging: false` env-flag suspenders —
  /// a mis-seeded or tampered workspace (one that still grants SendMessage/ListAgents) never spawns. The
  /// check reads the settings under `workingDirectory` and validates the outbox path against `outbox`, so
  /// it needs no extra configuration. Off by default so existing (non-cross-sender) construction is
  /// unchanged; the day-2 claude-cross wiring turns it on and points `workingDirectory` at the seeded
  /// cross-sender workspace. Its REFUSE path is offline-provable (throws before any spawn).
  private let validatesCrossSenderSettings: Bool
  private let lock = NSLock()
  private var launched: LaunchedSession?

  public init(
    launcher: GuardedSessionLauncher, argumentsForInstruction: @escaping (String) -> [String],
    workingDirectory: String? = nil, extraEnvironment: [String: String] = [:],
    validatesCrossSenderSettings: Bool = false, settleDeadline: @escaping () -> Date
  ) {
    self.launcher = launcher
    self.argumentsForInstruction = argumentsForInstruction
    self.workingDirectory = workingDirectory
    self.extraEnvironment = extraEnvironment
    self.validatesCrossSenderSettings = validatesCrossSenderSettings
    self.settleDeadline = settleDeadline
  }

  public func originate(_ payloads: [DeliveryPayload], to outbox: SenderOutbox) throws {
    // B2 gate i (PERMISSION belt): before any spawn, refuse a cross-sender workspace whose seeded
    // settings still grant a cross-session messaging tool or cannot write the outbox. Throws — no launch.
    if validatesCrossSenderSettings, let workingDirectory {
      let settingsPath = "\(workingDirectory)/.claude/settings.json"
      guard let settingsData = FileManager.default.contents(atPath: settingsPath) else {
        throw OriginateError.settingsUnreadable
      }
      try CrossSenderSettings.validate(settingsJSON: settingsData, outboxPathFragment: outbox.directory)
    }
    guard let instruction = CrossOrigination.instruction(for: payloads, outbox: outbox) else {
      throw OriginateError.encodingFailed
    }
    let session = try launcher.launch(
      arguments: argumentsForInstruction(instruction), crossSessionMessaging: false,
      extraEnvironment: extraEnvironment, workingDirectory: workingDirectory)
    lock.withLock { launched = session }
    // Drain the sender PTY so its startup render cannot back-pressure the child before it writes + exits
    // (same backpressure class as the cross-session recipient drain).
    Thread.detachNewThread { [session] in _ = try? session.session.readAll(sink: { _ in }) }
    // Bounded wait for the expected outbox files (the `-p` session writes them, then exits). Partial or
    // none → return anyway; the router blocks whatever is missing. Never hangs.
    let expected = payloads.map { outbox.path(for: $0.envelope.messageID) }
    let deadline = settleDeadline()
    while Date() < deadline {
      if expected.allSatisfy({ FileManager.default.fileExists(atPath: $0) }) { return }
      Thread.sleep(forTimeInterval: 0.25)
    }
  }

  /// Identity-validated teardown (Task-4 model): signal only the harness-launched sender.
  public func teardown() {
    lock.withLock { _ = try? launched?.session.terminate() }
  }
}

/// Codex cross-cell origination via the documented app-server (a Codex sender has no PTY `-p` origination
/// path — its non-interactive surface is the app-server). Starts a thread in the seeded proof workspace,
/// then runs ONE turn whose input is the `CrossOrigination` instruction; the agent writes each envelope's
/// outbox file (the `ack-drop`/`outbox` writable_roots + the AGENTS.md contract keep it in-sandbox). The
/// same `CodexAppServerClient` auto-answers approval requests. LIVE ONLY.
public final class CodexCrossSenderOriginator: LiveSenderOriginator, @unchecked Sendable {
  public enum OriginateError: Error, Equatable, Sendable { case encodingFailed, noThread(String) }

  private let client: CodexAppServerClient
  private let workspaceDirectory: String?
  private let model: String?
  private let turnDeadline: () -> Date
  private let settleDeadline: () -> Date

  public init(
    client: CodexAppServerClient, workspaceDirectory: String?, model: String?,
    turnDeadline: @escaping () -> Date, settleDeadline: @escaping () -> Date
  ) {
    self.client = client
    self.workspaceDirectory = workspaceDirectory
    self.model = model
    self.turnDeadline = turnDeadline
    self.settleDeadline = settleDeadline
  }

  public func originate(_ payloads: [DeliveryPayload], to outbox: SenderOutbox) throws {
    guard let instruction = CrossOrigination.instruction(for: payloads, outbox: outbox) else {
      throw OriginateError.encodingFailed
    }
    var startParams: [String: Any] = [:]
    if let workspaceDirectory { startParams["cwd"] = workspaceDirectory }
    if let model { startParams["model"] = model }
    let thread = try client.request("thread/start", startParams, deadline: turnDeadline())
    guard
      let id = ((thread["result"] as? [String: Any])?["thread"] as? [String: Any])?["id"] as? String
    else { throw OriginateError.noThread("\(thread)") }
    var turnParams: [String: Any] = [
      "threadId": id, "input": [["type": "text", "text": instruction]],
    ]
    if let model { turnParams["model"] = model }
    _ = try client.request("turn/start", turnParams, deadline: turnDeadline())
    // Bounded wait for the expected outbox files (the turn writes them). Partial → the router blocks the
    // rest. Never hangs.
    let expected = payloads.map { outbox.path(for: $0.envelope.messageID) }
    let deadline = settleDeadline()
    while Date() < deadline {
      if expected.allSatisfy({ FileManager.default.fileExists(atPath: $0) }) { return }
      Thread.sleep(forTimeInterval: 0.25)
    }
  }

  public func teardown() { client.terminate() }
}
