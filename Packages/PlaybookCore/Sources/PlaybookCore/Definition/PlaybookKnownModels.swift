import SessionAllocation

/// The model names Corc knows (Chase's ruling R19, 2026-10-02). Claude's follow one rule
/// (`ClaudeModelName`): a family alias or a full id, as the runner's init check reads them. Codex's
/// are the slugs in the account's model list (`CodexModelCatalog`), which the app reads and fills in;
/// PlaybookCore reads no model list itself. A name it does not know is only a warning: the playbook
/// stays valid and runs, because a new model can come out before Corc knows it.
public struct PlaybookKnownModels: Equatable, Sendable {
  /// Codex slugs like `gpt-6-sol`, matched exactly.
  public let codex: [String]

  public init(codex: [String]) {
    self.codex = codex
  }

  /// Whether `model`, as a run of `provider` would ask for it, is a known name.
  public func knows(_ model: String, for provider: Provider) -> Bool {
    switch provider {
    case .claude: ClaudeModelName.isKnown(model)
    case .codex: codex.contains(model)
    }
  }
}
