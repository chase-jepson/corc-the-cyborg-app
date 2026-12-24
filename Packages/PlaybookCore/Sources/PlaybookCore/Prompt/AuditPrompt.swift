import Foundation

public enum AuditPromptError: Error, Equatable, Sendable, CustomStringConvertible {
  case tooLarge(bytes: Int)

  public var description: String {
    switch self {
    case .tooLarge(let bytes):
      "The prompt is \(bytes / 1024) KB, over the \(AuditPrompt.byteLimit / 1024) KB limit. Shorten the playbook or its reference files."
    }
  }
}

/// The prompt a run sends on stdin (plan §3.6). Pure, and its text is pinned by tests. In order: the
/// role; the read-only rule for the disposable copy at the audited commit; the targets; the job; the
/// reference files; the open findings (at most 100, newest first); the output contract. The
/// prompt is not a fence — the layers in plan §3.5 are.
public struct AuditPrompt: Equatable, Sendable {
  public static let byteLimit = 400 * 1024
  public static let openFindingsLimit = 100

  public let text: String
  /// The open findings the prompt lists: the diff's "Not re-checked" set comes from these.
  public let sentFindingIDs: [String]
  /// Open findings past the cap: the diff's "Not sent".
  public let notSentFindingIDs: [String]

  public static func build(
    playbook: PlaybookDefinition, commit: String, referenceFiles: [ReferenceFile], ledger: FindingsLedger
  ) throws -> AuditPrompt {
    let open = ledger.openNewestFirst
    let sent = Array(open.prefix(openFindingsLimit))
    let sections = [
      "Role: \(playbook.role)",
      readOnlyRule(commit: commit),
      focus(playbook),
      "## The job\n\n\(fenced(playbook.body))",
      references(referenceFiles),
      openFindings(sent),
      outputContract,
    ]
    let text = sections.compactMap { $0 }.joined(separator: "\n\n") + "\n"
    let bytes = text.utf8.count
    guard bytes <= byteLimit else { throw AuditPromptError.tooLarge(bytes: bytes) }
    return AuditPrompt(
      text: text, sentFindingIDs: sent.map(\.id), notSentFindingIDs: open.dropFirst(openFindingsLimit).map(\.id))
  }

  // MARK: Sections

  static func readOnlyRule(commit: String) -> String {
    """
    This is a read-only audit of a disposable copy of the repository at commit \(commit). Do not edit, \
    create or delete files. If a tool is refused, continue without it.
    """
  }

  static func focus(_ playbook: PlaybookDefinition) -> String {
    playbook.isWholeRepository
      ? "Look at the whole repository."
      : "Focus on these paths: \(playbook.targets.joined(separator: ", "))"
  }

  /// nil when the playbook has none, so the prompt has no empty section.
  static func references(_ files: [ReferenceFile]) -> String? {
    guard !files.isEmpty else { return nil }
    let sections = files.map { "### \($0.name)\n\n\(fenced($0.text))" }
    return (["## Reference files"] + sections).joined(separator: "\n\n")
  }

  /// `text` in a backtick fence longer than any backtick run inside it: an unclosed fence in a
  /// playbook or a reference file cannot swallow the sections after it (the pinned output contract).
  static func fenced(_ text: String) -> String {
    let longestRun = text.split { $0 != "`" }.map(\.count).max() ?? 0
    let fence = String(repeating: "`", count: max(minimumFence, longestRun + 1))
    return "\(fence)\n\(text)\n\(fence)"
  }

  static let minimumFence = 3

  static func openFindings(_ findings: [LedgerFinding]) -> String {
    let lines = findings.map { finding in
      "- \(finding.id) (\(finding.severity.rawValue)) \(oneLine(finding.title)) — \(oneLine(finding.location))"
    }
    return "## Open findings from earlier runs\n\n" + (lines.isEmpty ? "None." : lines.joined(separator: "\n"))
  }

  static let outputContract = """
    ## Your answer

    End your reply with a Markdown report, then exactly one block:
    ```\(FindingsBlock.tag)
    {"version":1,"findings":[
     {"id":"F-12" or null,"status":"open"|"resolved","severity":"high"|"medium"|"low",
      "title":"…","location":"path/to/file:line","detail":"…"}]}
    ```
    Reuse an id from the open list when it is the same issue. Mark "resolved" only if you checked that \
    it is fixed. Use null for a new finding.
    """

  /// A line break in a title or location would break the list.
  private static func oneLine(_ text: String) -> String {
    text.split(whereSeparator: \.isNewline).joined(separator: " ")
  }
}
