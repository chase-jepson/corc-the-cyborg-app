import Foundation

/// One provider's model facts for a failover: the owner's default from Settings ▸ Agents, Corc's
/// built-in default, and the provider's own model list when Corc can read it (Codex's
/// `models_cache.json`; Claude has none). All passed in: this package reads no settings.
public struct ProviderModelDefaults: Sendable, Equatable {
  public let settingsDefault: String
  public let builtInDefault: String
  /// The provider's own list; nil when it is not known.
  public let listedModels: Set<String>?

  public init(settingsDefault: String, builtInDefault: String, listedModels: Set<String>? = nil) {
    self.settingsDefault = settingsDefault
    self.builtInDefault = builtInDefault
    self.listedModels = listedModels
  }
}

/// The model a moved session runs on (plan S4 #5). A move to the other provider takes that provider's
/// default model from Settings; a default the provider does not list, or a blank one, takes its
/// built-in default. A move within one provider keeps the session's model (P1-Q7) — a model bucket at
/// its limit never becomes an automatic switch to another model of the same provider.
public struct FailoverModelMapping: Sendable, Equatable {
  public let claude: ProviderModelDefaults
  public let codex: ProviderModelDefaults

  public init(claude: ProviderModelDefaults, codex: ProviderModelDefaults) {
    self.claude = claude
    self.codex = codex
  }

  public func model(sessionModel: String, from source: Provider, to target: Provider) -> String {
    let defaults = self.defaults(for: target)
    let session = sessionModel.trimmingCharacters(in: .whitespacesAndNewlines)
    if source == target, !session.isEmpty { return session }
    let chosen = defaults.settingsDefault.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !chosen.isEmpty else { return defaults.builtInDefault }
    if let listed = defaults.listedModels, !listed.contains(chosen) { return defaults.builtInDefault }
    return chosen
  }

  private func defaults(for provider: Provider) -> ProviderModelDefaults {
    switch provider {
    case .claude: claude
    case .codex: codex
    }
  }
}
