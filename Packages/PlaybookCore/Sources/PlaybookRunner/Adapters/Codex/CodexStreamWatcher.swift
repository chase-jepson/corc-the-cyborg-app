import CommandOSShell
import Darwin
import Foundation

/// What a Codex audit's run checks while it goes on and reads when it ends (PP8 #3–#4, #6).
public struct CodexEventExpectation: Equatable, Sendable {
  /// `--output-last-message`'s file, under the run folder: the report.
  public let reportFile: URL
  /// The root's working folder right after spawn, and the processes its tree may not run.
  public let processRules: AuditProcessRules

  public init(reportFile: URL, processRules: AuditProcessRules = .none) {
    self.reportFile = reportFile
    self.processRules = processRules
  }
}

/// Why the watcher stopped a Codex audit.
public enum CodexStreamViolation: Equatable, Sendable, AuditViolation {
  /// An item of a tool the pinned argv turns off (`mcp_tool_call`, `file_change`, `web_search`).
  case bannedItem(String)
  /// Codex said it is ignoring a setting it was given: a pinned safety key no longer works (PB0 X6,
  /// amendment 5). The CLI changed under the pin.
  case unrecognizedSetting
  /// An event type this watcher does not know (fail closed).
  case unknownEvent(String)
  /// An item type this watcher does not know, or an item event with no item (fail closed).
  case unknownItem(String)
  /// A collaboration tool's item (`collab_tool_call`), named by its tool: the locked tool list
  /// (R29) offers none, so Codex did not keep the lock. A failed run, not a breach: PP9.1 saw a
  /// sub-agent's shell sandboxed the same way.
  case collaborationTool(String)
  /// A line that is not a JSON object: garbled, or cut at the line cap. It cannot be checked.
  case unreadableEvent
  /// A second `thread.started`: an ephemeral exec run has one thread (review LOW-2).
  case secondThread

  /// A name the CLI printed is kept to this many characters.
  public static let maximumNameLength = 80

  /// Only a turned-off tool is a fence breach (it pauses the playbook, D9). The rest are failed
  /// runs: the CLI's contract changed, and the watcher stopped it.
  public var isFenceBreach: Bool {
    if case .bannedItem = self { true } else { false }
  }

  public var message: String {
    switch self {
    case .bannedItem(let type): "the agent used a tool it was not given (\(type))"
    case .unrecognizedSetting: "Codex ignored a setting Corc pins for audits, so the audit was stopped"
    case .unknownEvent(let type): "the CLI printed an event Corc does not know (\(type))"
    case .unknownItem(let type): "the CLI printed an item Corc does not know (\(type))"
    case .collaborationTool(let tool):
      "Codex used a collaboration tool (\(tool)) that the locked tool list turns off, so the audit was stopped"
    case .unreadableEvent: "the CLI printed a line Corc could not read (garbled or too long)"
    case .secondThread: "the CLI started a second thread, which an audit never does"
    }
  }
}

/// Watches a Codex audit's `--json` lines as they arrive (PP8 #3; PB0 amendment 5; plan §4.4). Fails
/// closed: every line must be a JSON object whose event type is known; every item must be of a type an
/// audit may show. An item of a turned-off tool is a breach, killed on the line that starts it.
/// "unrecognized configuration setting" in an error is a pin failure. Anything unknown is a kill.
/// After a violation every line answers `.kill`. Blank lines carry nothing and are skipped.
///
/// The report is read when the CLI has ended (`finalResult`): the `--output-last-message` file, else
/// the last `agent_message`; larger than `reportLimit`, it is no report rather than a cut one.
///
/// `receive` is called on the run's thread; the properties may be read from anywhere.
public final class CodexStreamWatcher: @unchecked Sendable {
  /// Every event type of 0.157.1's `exec --json` stream.
  public static let allowedEvents: Set<String> = [
    "thread.started", "turn.started", "turn.completed", "turn.failed", "item.started", "item.updated",
    "item.completed", "error",
  ]
  /// Items an audit may show: its text and reasoning, a shell command (the only way it reads files,
  /// inside the read fence), its plan, and an error.
  public static let allowedItems: Set<String> = [
    "agent_message", "reasoning", "command_execution", "todo_list", "error",
  ]
  /// Items of tools the pinned argv turns off: one is a fence breach (PB0's watcher, plan §4.4).
  public static let bannedItems: Set<String> = ["mcp_tool_call", "file_change", "web_search"]
  /// A collaboration tool's item. The locked tool list (R29, `CodexToolList`) offers no collaboration
  /// tool, so every such item kills, in any shape, named by its tool (`collaborationTool`, a failed
  /// run). No `wait` passes any more (D2 is gone): PP9.1 saw code mode's wait print no item, and
  /// `wait_agent` print C4-2's `wait` shape after a `spawn_agent` that printed nothing
  /// (`docs/evidence/codex-audit-fence-gaps/wait-and-spawn-shapes.json`).
  static let collabItem = "collab_tool_call"
  /// Codex's words when it ignores a `-c` key (PB0 X6: "Codex is ignoring 1 unrecognized
  /// configuration setting."), matched in any case.
  public static let unrecognizedSettingText = "unrecognized configuration setting"
  /// The largest report kept: as much as `agent.log` keeps (`LivePlaybookRunSteps.agentLogLimit`).
  public static let reportLimit = 4 * 1_024 * 1_024
  static let itemEvents: Set<String> = ["item.started", "item.updated", "item.completed"]

  private let expectation: CodexEventExpectation
  private let reportLimit: Int
  private let lock = NSLock()
  private var storedViolation: CodexStreamViolation?
  private var lastAgentMessage: String?
  /// An ephemeral exec run has one thread: a second `thread.started` is a kill.
  private var threadStarted = false
  private var turnCompleted = false
  private var turnFailed = false

  public init(expectation: CodexEventExpectation, reportLimit: Int = CodexStreamWatcher.reportLimit) {
    self.expectation = expectation
    self.reportLimit = reportLimit
  }

  public var violation: CodexStreamViolation? { lock.withLock { storedViolation } }

  public func receive(_ line: Data) -> BoundedProcessDecision {
    lock.withLock {
      guard storedViolation == nil else { return .kill }
      if let violation = inspect(line) {
        storedViolation = violation
        return .kill
      }
      return .proceed
    }
  }

  /// Called with the lock held.
  private func inspect(_ line: Data) -> CodexStreamViolation? {
    if line.allSatisfy({ $0 == 0x20 || $0 == 0x09 || $0 == 0x0D }) { return nil }
    guard let event = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return .unreadableEvent }
    guard let type = event["type"] as? String else { return .unknownEvent("untyped") }
    guard Self.allowedEvents.contains(type) else { return .unknownEvent(Self.shortened(type)) }
    switch type {
    case "thread.started":
      guard !threadStarted else { return .secondThread }
      threadStarted = true
    case "error":
      return Self.isUnrecognizedSetting(event["message"]) ? .unrecognizedSetting : nil
    case "turn.completed":
      turnCompleted = true
    case "turn.failed":
      turnFailed = true
    case _ where Self.itemEvents.contains(type):
      return inspectItem(event["item"], completed: type == "item.completed")
    default:
      break
    }
    return nil
  }

  private func inspectItem(_ value: Any?, completed: Bool) -> CodexStreamViolation? {
    guard let item = value as? [String: Any], let type = item["type"] as? String else { return .unknownItem("missing") }
    if Self.bannedItems.contains(type) { return .bannedItem(type) }
    if type == Self.collabItem { return .collaborationTool(Self.shortened(item["tool"] as? String ?? "missing")) }
    guard Self.allowedItems.contains(type) else { return .unknownItem(Self.shortened(type)) }
    if type == "error", Self.isUnrecognizedSetting(item["message"]) { return .unrecognizedSetting }
    if completed, type == "agent_message" { lastAgentMessage = item["text"] as? String }
    return nil
  }

  private static func isUnrecognizedSetting(_ message: Any?) -> Bool {
    (message as? String)?.lowercased().contains(unrecognizedSettingText) == true
  }

  private static func shortened(_ name: String) -> String {
    String(name.prefix(CodexStreamViolation.maximumNameLength))
  }

  /// What the agent reported: nil when no turn ended (killed, or the CLI quit early).
  public func finalResult() -> AuditRunResult? {
    let (completed, failed, message) = lock.withLock { (turnCompleted, turnFailed, lastAgentMessage) }
    guard completed || failed else { return nil }
    guard !failed else { return Self.result("turn_failed", isError: true) }
    switch Self.readReport(at: expectation.reportFile, limit: reportLimit) {
    case .text(let report) where !report.isEmpty:
      return Self.result("success", report: report)
    case .tooLong:
      return Self.result("report_too_long", isError: true)
    case .text, .missing:
      guard let message, !message.isEmpty else { return Self.result("no_report") }
      guard message.utf8.count <= reportLimit else { return Self.result("report_too_long", isError: true) }
      return Self.result("success", report: message)
    }
  }

  /// The report never keeps the word joiner the command put after each `$` of the prompt (PP9 D3).
  private static func result(_ subtype: String, isError: Bool = false, report: String? = nil) -> AuditRunResult {
    let report = report?.replacingOccurrences(of: CodexAuditCommand.mentionBreak, with: "")
    return AuditRunResult(subtype: subtype, isError: isError, report: report, deniedTools: [], turns: nil)
  }

  enum ReportFile: Equatable {
    case missing
    case tooLong
    case text(String)
  }

  /// A regular file only (a link is not followed), and never more than `limit` + 1 bytes read.
  static func readReport(at url: URL, limit: Int) -> ReportFile {
    let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard descriptor >= 0 else { return .missing }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return .missing }
    guard info.st_size <= off_t(limit) else { return .tooLong }
    let data: Data
    do {
      data = try handle.read(upToCount: limit + 1) ?? Data()
    } catch {
      return .missing
    }
    return data.count > limit ? .tooLong : .text(String(decoding: data, as: UTF8.self))
  }
}

extension CodexStreamWatcher: AuditStreamWatching {
  public var auditViolation: (any AuditViolation)? { violation }

  /// Every stdout line goes to `log` (the agent log), then here.
  public func hooks(
    didStart: @escaping @Sendable (ProcessStartIdentity) -> Void = { _ in }, log: (@Sendable (Data) -> Void)? = nil
  ) -> BoundedProcessHooks {
    BoundedProcessHooks(
      didStart: didStart,
      didReadLine: { [self] line in
        log?(line)
        return receive(line)
      })
  }
}
