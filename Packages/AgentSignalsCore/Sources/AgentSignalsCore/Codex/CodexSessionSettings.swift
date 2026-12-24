import Foundation

/// What a Codex session runs with now, as its own rollout says (Chase's Q119, CX8): its newest `turn_context`, written with
/// every turn, so a `/model` or `/permissions` change shows at the next one. Each is nil until a record says it. A record with no
/// word for one keeps the last word.
public struct CodexSessionSettings: Sendable, Equatable {
  public let model: String?
  /// The effort outside Plan mode. A Plan turn writes Plan's own (`plan_mode_reasoning_effort`, captured: `medium` over a session's `low`), and a fresh session never starts in Plan mode.
  public let effort: String?
  public let permissions: CodexPermissions?
  /// The newest turn ran in Plan mode (`collaboration_mode.mode`). No launch can start one there on 0.166.0, so a fresh session can't keep it (`RotationCoordinator`).
  public let isPlanMode: Bool
  /// What the session's first records said of its permissions, each field's first word: what it still says, the session never changed.
  private let firstPermissions: CodexPermissionRecord?
  /// Each field's last word: a record with no word for one keeps it (R5).
  private let lastPermissions: CodexPermissionRecord?

  public init(model: String? = nil, effort: String? = nil, permissions: CodexPermissions? = nil, isPlanMode: Bool = false) {
    self.model = model
    self.effort = effort
    self.permissions = permissions
    self.isPlanMode = isPlanMode
    firstPermissions = nil
    lastPermissions = nil
    planWord = nil
  }

  /// From a `turn_context` record's payload, as if it were the session's first.
  init(turnContext payload: JSONValue?) {
    let record = CodexPermissionRecord(turnContext: payload)
    let plan = Self.isPlan(payload)
    model = Self.word(payload?["model"])
    effort = plan == true ? nil : Self.word(payload?["effort"])
    permissions = record.flatMap { CodexPermissions($0, since: $0) }
    isPlanMode = plan ?? false
    firstPermissions = record
    lastPermissions = record
    planWord = plan
  }

  private init(
    model: String?, effort: String?, permissions: CodexPermissions?, isPlanMode: Bool, firstPermissions: CodexPermissionRecord?,
    lastPermissions: CodexPermissionRecord?
  ) {
    self.model = model
    self.effort = effort
    self.permissions = permissions
    self.isPlanMode = isPlanMode
    self.firstPermissions = firstPermissions
    self.lastPermissions = lastPermissions
    planWord = nil
  }

  /// What the rollout at `url` says the session ran with, by the same fold the live pane reads (`noting`); nil when it can't be read, or has no `turn_context`. For a Relaunch, which starts no pane
  /// watching until it runs (CX8d). Reads the whole file: call it off the main thread.
  public static func ofRollout(at url: URL) -> CodexSessionSettings? {
    guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
    let mark = Data("turn_context".utf8)
    var settings: CodexSessionSettings?
    var from = data.startIndex
    // From mark to mark, so a rollout of many megabytes is not walked byte by byte. A line that only says the words parses to no record.
    while let hit = data.range(of: mark, in: from..<data.endIndex) {
      let start = data[..<hit.lowerBound].lastIndex(of: 0x0A).map { $0 + 1 } ?? data.startIndex
      let end = data[hit.upperBound...].firstIndex(of: 0x0A) ?? data.endIndex
      if let found = CodexRolloutRecordParser.parse(line: Data(data[start..<end])).turnContext {
        settings = (settings ?? CodexSessionSettings()).noting(found)
      }
      from = end
    }
    return settings
  }

  /// `newer` is a record's own reading (`init(turnContext:)`).
  func noting(_ newer: CodexSessionSettings) -> CodexSessionSettings {
    let saying = newer.firstPermissions
    let first = saying.map { firstPermissions?.keeping($0) ?? $0 } ?? firstPermissions
    let last = saying.map { $0.keeping(lastPermissions ?? $0) } ?? lastPermissions
    let permissions = saying == nil ? nil : last.flatMap { record in first.flatMap { CodexPermissions(record, since: $0) } }
    return CodexSessionSettings(
      model: newer.model ?? model, effort: newer.effort ?? effort, permissions: permissions ?? self.permissions,
      isPlanMode: newer.planWord ?? isPlanMode, firstPermissions: first, lastPermissions: last)
  }

  /// What the record itself said of its mode; nil when it says nothing, so the last word stands.
  private let planWord: Bool?

  private static func isPlan(_ payload: JSONValue?) -> Bool? {
    payload?["collaboration_mode"]?["mode"]?.stringValue.map { $0 == "plan" }
  }

  private static func word(_ value: JSONValue?) -> String? {
    guard let text = value?.stringValue, !text.isEmpty else { return nil }
    return text
  }
}

/// A `turn_context` record's permission fields as they stand: what `CodexPermissions` reads, and compares with the session's first.
struct CodexPermissionRecord: Sendable, Equatable {
  let approval: JSONValue?
  let sandbox: JSONValue?
  let profile: JSONValue?

  /// nil when it says neither of the two (a short record).
  init?(turnContext payload: JSONValue?) {
    approval = payload?["approval_policy"]
    sandbox = payload?["sandbox_policy"]
    profile = payload?["active_permission_profile"]
    guard approval != nil || sandbox != nil else { return nil }
  }

  private init(approval: JSONValue?, sandbox: JSONValue?, profile: JSONValue?) {
    self.approval = approval
    self.sandbox = sandbox
    self.profile = profile
  }

  /// This record's words, and `other`'s for a field it doesn't say.
  func keeping(_ other: CodexPermissionRecord) -> CodexPermissionRecord {
    CodexPermissionRecord(approval: approval ?? other.approval, sandbox: sandbox ?? other.sandbox, profile: profile ?? other.profile)
  }
}

/// A Codex session's permission mode, as a fresh session can take it (Chase's Q119: it keeps the permission mode). Only the exact words a launch takes carry. What it can't carry is news
/// only if the session changed it: a value still as the session's first record said it starts the fresh session the same way, so there's nothing to say (a plain folder's `granular`, say).
/// The words still go by `-c` when unchanged: this session may hold one only because the one before it passed it on.
/// On the stand-in, 0.166.0 (`scratch/lane-cx8/rows/r04-perm.py`): these words reach the fresh session's first turn, with no dialog at launch. `untrusted` stops a
/// launch ("Error loading configuration"), and `on-failure` reads back as `on-request`: `codex --help` names neither any more, so neither is here.
/// A named profile takes no sandbox word (`scratch/lane-cx8c/rows/r06-profile.py`): `-c sandbox_mode` replaces it, `active_permission_profile` goes null, and a path it denies gets written. `-c approval_policy` alone leaves it.
public struct CodexPermissions: Sendable, Equatable {
  public static let approvalWords: Set<String> = ["on-request", noAsks]
  /// No approval is ever asked.
  public static let noAsks = "never"
  public static let sandboxWords: Set<String> = ["read-only", "workspace-write", fullAccess]
  /// Nothing sandboxes it. It carries as Claude's bypass permissions does (`RotationCoordinator.carriedCodexPermissions`).
  public static let fullAccess = "danger-full-access"

  public enum LeftBehind: Sendable, Equatable {
    /// `approval_policy` isn't one of the words: the object form a plain folder gets (`granular`), or a word Corc doesn't know.
    case approval
    /// `sandbox_policy` isn't one of the words.
    case sandbox
    /// The sandbox's word carries, and what one word can't say doesn't: extra writable folders, network access, or the temp folders taken out.
    case sandboxDetails
    /// A permission profile of the owner's own name. The built-in ones start with ":" and are the sandbox's word by another name.
    case namedProfile
  }

  public let approvalPolicy: String?
  public let sandboxMode: String?
  /// What the session changed and a fresh session won't keep.
  public let leftBehind: [LeftBehind]

  public init(approvalPolicy: String? = nil, sandboxMode: String? = nil, leftBehind: [LeftBehind] = []) {
    self.approvalPolicy = approvalPolicy
    self.sandboxMode = sandboxMode
    self.leftBehind = leftBehind
  }

  /// `record` read against `first`, the session's first.
  init(_ record: CodexPermissionRecord, since first: CodexPermissionRecord) {
    var left: [LeftBehind] = []
    if let word = record.approval?.stringValue, Self.approvalWords.contains(word) {
      approvalPolicy = word
    } else {
      approvalPolicy = nil
      if record.approval != nil, record.approval != first.approval { left.append(.approval) }
    }
    let isSandboxChanged = record.sandbox != first.sandbox
    let isNamedProfile = Self.isNamed(record.profile)
    if isNamedProfile {
      // No word: the fresh session keeps the profile from the owner's settings. One the session changed to says so, below.
      sandboxMode = nil
    } else if let word = record.sandbox?["type"]?.stringValue, Self.sandboxWords.contains(word) {
      sandboxMode = word
      if isSandboxChanged, Self.hasDetails(record.sandbox) { left.append(.sandboxDetails) }
    } else {
      sandboxMode = nil
      if record.sandbox != nil, isSandboxChanged { left.append(.sandbox) }
    }
    if record.profile != first.profile, isNamedProfile { left.append(.namedProfile) }
    leftBehind = left
  }

  /// What the policy says beyond its word. Each key's absence and its default say nothing (captured: `network_access`, `exclude_*` false, no `writable_roots`).
  private static func hasDetails(_ sandbox: JSONValue?) -> Bool {
    if case .array(let roots)? = sandbox?["writable_roots"], !roots.isEmpty { return true }
    return ["network_access", "exclude_tmpdir_env_var", "exclude_slash_tmp"].contains { sandbox?[$0] == .bool(true) }
  }

  /// Captured: `{"id":":workspace"}` on a plain launch, null with `-c` words. A built-in's id starts with ":".
  private static func isNamed(_ profile: JSONValue?) -> Bool {
    guard let id = profile?["id"]?.stringValue else { return false }
    return !id.hasPrefix(":")
  }
}
