import SessionAllocation

/// The Agents… sheet's provider and model, and what it asks about the provider (provider parity PP4 #4,
/// review L3; Chase's rulings R11–R14, 2026-10-02). The sheet starts on the Settings defaults each time
/// it opens. It asks when it opens (`LaunchProviderPrompt`), and again when Chase picks a provider: the
/// same ask for a hand pick as for the default. The account stays the app's (`LaunchSelectionState`): a
/// call that changes the provider says so, and the app re-picks the account.
public struct AgentSheetPick: Sendable, Equatable {
  public private(set) var provider: Provider
  public private(set) var model: String
  private var prompt = LaunchProviderPrompt()

  public init(provider: Provider, model: String) {
    self.provider = provider
    self.model = model
  }

  /// What the sheet says about its provider: nothing, or the ask.
  public var start: LaunchProviderStart { prompt.start }

  /// Why the last "Use <other>" click did not switch (R13), shown under the ask; nil otherwise.
  public var switchFailure: String? { prompt.switchFailure }

  /// The ask shows, so Launch Agent is off (corc, review-ask MED b).
  public var holdsLaunch: Bool { prompt.start.isAsk }

  /// The sheet opened: decide what to ask, once per sheet. Returns whether it asks, so the app reads
  /// usage again (R2).
  @discardableResult
  public mutating func opened(readiness: LaunchReadiness) -> Bool {
    guard !prompt.isOpen else { return false }
    return prompt.opened(provider: provider, readiness: readiness)
  }

  /// Chase picked `newProvider` in the picker. The provider already shown is no pick at all (a menu
  /// picker can report it, review L3). Another one takes its default model, and the sheet decides
  /// again. Returns whether the provider changed.
  public mutating func pickProvider(_ newProvider: Provider, defaultModel: (Provider) -> String) -> Bool {
    guard newProvider != provider else { return false }
    change(to: newProvider, defaultModel: defaultModel)
    return true
  }

  /// Chase typed a model.
  public mutating func typeModel(_ newModel: String) {
    model = newModel
  }

  /// The ask's "Use <other>" (R11): that provider with its default model, after a check of the facts of
  /// `now` (R13 — when it fails, nothing moves and `switchFailure` says why). `makeDefault` is the "Make
  /// <other> my default" checkbox (R14): checked, the other provider also becomes the Settings default,
  /// the one Settings ▸ Agents shows. Returns the new provider, or nil when nothing moved.
  @MainActor
  public mutating func startOnOther(now: LaunchReadiness, makeDefault: Bool, settings: SettingsStore) -> Provider? {
    guard let other = prompt.useOther(now: now) else { return nil }
    change(to: other, defaultModel: settings.launchDefaults.model(for:))
    if makeDefault { settings.defaultProvider = other }
    return other
  }

  /// The ask's "Sign In to <provider>…": the provider to sign in, or nil when the sheet is not offering it.
  public var signInProvider: Provider? {
    guard case .ask(let ask) = prompt.start, ask.fix == .signIn else { return nil }
    return ask.provider
  }

  /// Newer facts while the sheet shows: they may only withdraw a stale ask (R2), or add "Use <other>"
  /// once the other provider can take the session.
  public mutating func readinessChanged(_ readiness: LaunchReadiness) {
    prompt.readinessChanged(readiness, provider: provider)
  }

  /// A new provider takes its default model, and the sheet decides again what to ask.
  private mutating func change(to newProvider: Provider, defaultModel: (Provider) -> String) {
    provider = newProvider
    model = defaultModel(newProvider)
    prompt.picked(provider: provider)
  }
}
