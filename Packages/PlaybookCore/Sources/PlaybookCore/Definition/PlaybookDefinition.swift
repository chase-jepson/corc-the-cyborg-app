import CryptoKit
import Foundation
import SessionAllocation

/// A valid playbook: `<project>/.commandos/playbooks/<id>/PLAYBOOK.md`, parsed (plan §3.2).
public struct PlaybookDefinition: Equatable, Sendable {
  /// The folder name (`PlaybookID`).
  public let id: String
  /// What the Playbooks window shows; the folder name when the header has no `name`.
  public let name: String
  /// Who the reviewer is.
  public let role: String
  /// Relative paths the prompt asks the agent to focus on; `["."]` = the whole repository. Not a fence.
  public let targets: [String]
  public let schedule: PlaybookSchedule
  public let provider: Provider
  public let account: PlaybookAccount
  public let model: PlaybookModel
  public let timeLimitMinutes: Int
  /// The job, in Markdown: everything below the header.
  public let body: String

  public init(
    id: String, name: String, role: String, targets: [String], schedule: PlaybookSchedule, provider: Provider,
    account: PlaybookAccount, model: PlaybookModel, timeLimitMinutes: Int, body: String
  ) {
    self.id = id
    self.name = name
    self.role = role
    self.targets = targets
    self.schedule = schedule
    self.provider = provider
    self.account = account
    self.model = model
    self.timeLimitMinutes = timeLimitMinutes
    self.body = body
  }

  /// The model a run asks for: the header's, or the audit default (D13).
  public var resolvedModel: String { model.resolved(for: provider) }

  /// Whether the playbook looks at the whole repository (`target` absent or `.`).
  public var isWholeRepository: Bool { targets == [PlaybookParser.wholeRepositoryTarget] }

  /// The spend lines as values: schedule, provider, account, model and time limit (D9). A change to
  /// any of them makes an On or Paused playbook "Needs review". Values, not raw lines: writing out a
  /// default (`provider: claude`, `model: opus`) changes nothing, and dropping `time-limit: 60m` (back
  /// to 30) does. Every default is resolved — the parser fills in account and time limit, and the model
  /// is the one a run asks for — so a new audit default (sonnet → opus, 2026-10-01) puts an approved
  /// `model: default` playbook in Needs review instead of moving it to the new model silently.
  public var spendLines: String {
    spendLines(auditDefault: PlaybookTunables.auditDefaultModel)
  }

  /// SHA-256 of `spendLines`, lowercase hex: what Turn On approves and the library scan compares.
  public var spendLinesHash: String {
    spendLinesHash(auditDefault: PlaybookTunables.auditDefaultModel)
  }

  /// The spend lines as the file wrote them: `model: default` stays `default`. Approvals save it, so
  /// Needs review can tell a default move from a file edit (re-review MED-A); builds before the hash
  /// held the resolved model approved exactly this form.
  public var unresolvedSpendLinesHash: String {
    spendLinesHash(auditDefault: { _ in PlaybookModel.auditDefault.headerValue })
  }

  /// `spendLines` as it reads when `model: default` means `auditDefault(provider)`.
  public func spendLines(auditDefault: (Provider) -> String) -> String {
    [
      "schedule=\(schedule.headerValue)",
      "provider=\(provider.rawValue)",
      "account=\(account.headerValue)",
      "model=\(model.resolved(for: provider, auditDefault: auditDefault))",
      "time-limit=\(timeLimitMinutes)m",
    ].joined(separator: "\n")
  }

  /// `spendLinesHash` as it reads when `model: default` means `auditDefault(provider)`.
  public func spendLinesHash(auditDefault: (Provider) -> String) -> String {
    SHA256.hash(data: Data(spendLines(auditDefault: auditDefault).utf8)).map { String(format: "%02x", $0) }.joined()
  }
}

/// Which account a playbook runs on (plan §3.8).
public enum PlaybookAccount: Equatable, Sendable {
  /// This Mac's accounts for the provider; the guard and `Allocator` pick.
  case auto
  /// That account only; the guard still applies.
  case named(Workspace)

  public var headerValue: String {
    switch self {
    case .auto: "auto"
    case .named(let workspace): workspace.rawValue
    }
  }
}

/// The model a playbook asks for (plan §3.2, D13).
public enum PlaybookModel: Equatable, Sendable {
  /// `model: default` — the audit default, not the interactive one.
  case auditDefault
  case named(String)

  public var headerValue: String {
    switch self {
    case .auditDefault: "default"
    case .named(let name): name
    }
  }

  public func resolved(
    for provider: Provider, auditDefault: (Provider) -> String = PlaybookTunables.auditDefaultModel
  ) -> String {
    switch self {
    case .auditDefault: auditDefault(provider)
    case .named(let name): name
    }
  }
}

/// A playbook's id is its folder name (plan §3.1).
public enum PlaybookID {
  /// So the copy's task name `playbook-<id>` fits the 40-character worktree slug whole.
  public static let maximumLength = 31

  /// Why `id` is not a usable playbook id, or nil when it is: `[a-z0-9]` words joined by single
  /// dashes, 1–31 characters. The worktree slug folds a leading, trailing or double dash away, so
  /// such an id could share another playbook's copy branch.
  public static func problem(_ id: String) -> String? {
    guard !id.isEmpty, id.count <= maximumLength else {
      return "the folder name must be 1–\(maximumLength) characters"
    }
    let words = id.split(separator: "-", omittingEmptySubsequences: false)
    let isPlain = words.allSatisfy { word in
      !word.isEmpty && word.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) }
    }
    return isPlain ? nil : "the folder name may use only a–z, 0–9 and single dashes between words"
  }
}
