import Foundation

/// A provider Corc can run work on. Convention elsewhere models this as a bare `String`
/// ("claude"/"codex"); this package introduces a small enum for type safety in the allocation
/// decision. Raw values match the existing string convention.
public enum Provider: String, Codable, Sendable, Equatable, CaseIterable {
  case claude
  case codex
}

/// The account a subscription belongs to. Provider-qualified identities stay independent (AP-10):
/// Claude Personal, Claude Work, Codex Personal, Codex Work are FOUR distinct subscriptions even
/// when their friendly labels match.
public enum Workspace: String, Codable, Sendable, Equatable, CaseIterable {
  case personal
  case work
}

/// A single subscription = provider + workspace. Mirrors the messaging proof's `MessagingAccount`
/// identity (claude/codex × personal/work) as a struct so provider comparison is direct. Hashable so
/// it keys quota facts and exclusion sets.
public struct Subscription: Codable, Sendable, Equatable, Hashable {
  public let provider: Provider
  public let workspace: Workspace

  public init(provider: Provider, workspace: Workspace) {
    self.provider = provider
    self.workspace = workspace
  }

  /// Stable label, matching the messaging proof convention, e.g. "claude-personal".
  public var label: String { "\(provider.rawValue)-\(workspace.rawValue)" }

  public static let claudePersonal = Subscription(provider: .claude, workspace: .personal)
  public static let claudeWork = Subscription(provider: .claude, workspace: .work)
  public static let codexPersonal = Subscription(provider: .codex, workspace: .personal)
  public static let codexWork = Subscription(provider: .codex, workspace: .work)
}
