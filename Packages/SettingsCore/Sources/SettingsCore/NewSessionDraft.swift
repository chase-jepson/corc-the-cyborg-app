import Observation
import SessionAllocation

/// How a provider change picks the New Session account (A9): the toolchain's account for the new
/// provider, or the usage advice's suggestion. The app supplies both; they need the live toolchain and
/// usage, which this package does not have.
public struct NewSessionAccounts {
  /// The toolchain's account for `provider`, on `current`'s personal/work side when it has one.
  public let seed: @MainActor (_ provider: Provider, _ current: Workspace?) -> Workspace?
  /// The advice's account for `provider` with `model`, on `anchor`'s personal/work side; nil for none.
  public let suggestion: @MainActor (_ provider: Provider, _ anchor: Workspace?, _ model: String) -> Workspace?

  public init(
    seed: @escaping @MainActor (_ provider: Provider, _ current: Workspace?) -> Workspace?,
    suggestion: @escaping @MainActor (_ provider: Provider, _ anchor: Workspace?, _ model: String) -> Workspace?
  ) {
    self.seed = seed
    self.suggestion = suggestion
  }
}

/// What the New Session form was last set to — Shell or Agent, the command, provider, account and
/// model — shared by every project, so the form keeps the last pick (owner ruling 2026-09-30). Each
/// field starts on its Settings default and follows it while Chase has not picked one
/// (`DefaultFollowing`). Where an agent works and an Own copy's name stay per project
/// (`ProjectSessionsView`).
///
/// It also says what each opening of the agent controls asks about the provider (PP4, plan §5.3, A8;
/// Chase's rulings R11–R14, 2026-10-02): `LaunchProviderPrompt` decides; the draft never switches the
/// provider on its own. "Use <other>" switches this session only, unless Chase also checks "Make <other>
/// my default" — then it changes the same setting Settings ▸ Agents does.
@MainActor
@Observable
public final class NewSessionDraft {
  private var launchKindField: DefaultFollowing<LaunchKind>
  private var commandField: DefaultFollowing<String>
  private var providerField: DefaultFollowing<Provider>
  private var modelField: DefaultFollowing<String>
  /// The account pick, seeded from the accounts this Mac actually has (`nil` when the provider has
  /// none). Advice may set it only the first time the agent controls open, or when the provider
  /// changes (A9, `LaunchSelectionState`).
  public var selection: LaunchSelectionState
  /// What the open form says about its provider; `.quiet` while it is closed.
  private var prompt = LaunchProviderPrompt()
  /// The account pick the ask's switch replaced. The next opening puts it back with the preferred
  /// provider (review L1), rather than re-seeding it from the other provider's account.
  private var selectionBeforeSwitch: LaunchSelectionState?

  @ObservationIgnored private let settings: SettingsStore
  @ObservationIgnored private let accounts: NewSessionAccounts
  /// Reads usage again now (the app's `UsageStore.refresh`): a "not signed in" has no age and backs off
  /// for up to 30 minutes, so an ask reads it again rather than trust it (R2).
  @ObservationIgnored private let refreshUsage: @MainActor () -> Void

  public init(
    settings: SettingsStore, selection: LaunchSelectionState, accounts: NewSessionAccounts,
    refreshUsage: @escaping @MainActor () -> Void = {}
  ) {
    self.settings = settings
    self.selection = selection
    self.accounts = accounts
    self.refreshUsage = refreshUsage
    let defaults = settings.launchDefaults
    launchKindField = DefaultFollowing(default: defaults.launchKind)
    commandField = DefaultFollowing(default: defaults.shellProgram)
    providerField = DefaultFollowing(default: defaults.provider)
    modelField = DefaultFollowing(default: defaults.model(for: defaults.provider))
    settings.onChange(of: [.launchKind, .shellProgram, .defaultProvider, .claudeModel, .codexModel]) {
      [weak self] change in
      self?.defaultChanged(change.key)
    }
  }

  // What the form's controls read and write: a write is Chase's pick.

  public var launchKind: LaunchKind {
    get { launchKindField.value }
    set { launchKindField.pick(newValue) }
  }

  public var commandName: String {
    get { commandField.value }
    set { commandField.pick(newValue) }
  }

  public var provider: Provider {
    get { providerField.value }
    set {
      // The provider already shown is no change: a shown "Use <other>" stays (R13), and the picker
      // reporting the provider "Use <other>" switched to is no hand pick (R14).
      guard newValue != providerField.value else { return }
      providerField.pick(newValue)
      selectionBeforeSwitch = nil
      providerChanged()
      prompt.picked(provider: provider)
    }
  }

  public var model: String {
    get { modelField.value }
    set { modelField.pick(newValue) }
  }

  // MARK: Provider readiness (PP4)

  /// What the open form says about its provider: nothing, or the ask (R11).
  public var providerStart: LaunchProviderStart { prompt.start }

  /// Why the last "Use <other>" click did not switch (R13), shown under the ask; nil otherwise.
  public var switchFailure: String? { prompt.switchFailure }

  /// The agent controls show the ask, so Launch is off (corc, review-ask MED b): the ask's fix, "Use
  /// <other>" or another provider pick comes first. A shell never waits on it.
  public var holdsLaunch: Bool { launchKind == .agent && prompt.start.isAsk }

  /// Chase picked the provider or the model by hand: the next opening keeps the pick rather than go back
  /// to the default (owner ruling 2026-09-30). The ask is the same either way (R11). Taking the ask's
  /// switch is not a hand pick.
  private var isHandPicked: Bool { providerField.isPicked || modelField.isPicked }

  /// The agent controls opened: the popover showed on Agent, or switched to Agent while it shows. Once
  /// per showing. A switch the last ask made was for that session only, so an untouched provider is
  /// back on its default with the account it had (A8: a fallback is not a hand pick; L1); then the form
  /// decides what to ask, and an ask refreshes usage (R2).
  public func agentControlsOpened(readiness: LaunchReadiness) {
    guard !prompt.isOpen else { return }
    let preferred = settings.launchDefaults.provider
    if !isHandPicked, providerField.value != preferred {
      providerField.reset(to: preferred)
      if let selectionBeforeSwitch {
        modelField.reset(to: settings.launchDefaults.model(for: preferred))
        selection = selectionBeforeSwitch
      } else {
        providerChanged()
      }
    }
    selectionBeforeSwitch = nil
    if prompt.opened(provider: provider, readiness: readiness) {
      refreshUsage()
    }
  }

  /// The popover closed, or its view went away with it (a project switch while it shows, review M2):
  /// the next opening decides again. Safe to call more than once.
  public func closed() {
    prompt.closed()
  }

  /// Newer facts while the form shows: they may only withdraw a stale ask (R2), or add "Use <other>"
  /// once the other provider can take the session; never add an ask, never take a button away (R13).
  public func readinessChanged(_ readiness: LaunchReadiness) {
    prompt.readinessChanged(readiness, provider: provider)
  }

  /// The ask's "Use <other>" (R11): that provider with its default model and an account pick. It checks
  /// the facts of `now` first (R13): when the other provider is now known not ready or at its limit,
  /// nothing moves and `switchFailure` says why. `makeDefault` is the "Make <other> my default" checkbox
  /// (R14): checked, the other provider also becomes the Settings default — the one Settings ▸ Agents
  /// shows — so the next opening starts on it too. Unchecked, the switch is for this session only: the
  /// field still follows the default, so the next opening is back on it.
  public func startOnOtherProvider(now: LaunchReadiness, makeDefault: Bool) {
    guard let other = prompt.useOther(now: now) else { return }
    selectionBeforeSwitch = selection
    providerField.reset(to: other)
    providerChanged()
    prompt.picked(provider: provider)
    guard makeDefault else { return }
    // After the switch: the field already shows the new default, so the change moves nothing again.
    selectionBeforeSwitch = nil
    settings.defaultProvider = other
  }

  /// The ask's "Sign In to <provider>…": the account to sign in — the form's provider and account — or
  /// nil when the form is not offering it. The app runs the provider's own sign-in command and reads the
  /// account again when it ends (review M1): a refresh here, before the login, would only move the
  /// debounce.
  public func signIn() -> Subscription? {
    guard case .ask(let ask) = prompt.start, ask.fix == .signIn else { return nil }
    return selection.workspace.map { Subscription(provider: ask.provider, workspace: $0) }
  }

  /// A new provider — picked in the form, or an untouched one following a new Settings default — takes
  /// that provider's default model, which then follows its default again, and an account pick: the
  /// toolchain's seed, or the advice's suggestion on the old pick's personal/work side. Here, not in a
  /// project's pane: a default that changes while no project is open must re-pick the account too.
  private func providerChanged() {
    modelField.reset(to: settings.launchDefaults.model(for: provider))
    // The old pick anchors the personal/work side the suggestion must stay on.
    let anchor = selection.workspace
    selection.providerChanged(
      to: provider, seeded: accounts.seed(provider, anchor), suggestion: accounts.suggestion(provider, anchor, model))
  }

  /// A changed Settings default reaches the one field it is for, when Chase has not picked it (review
  /// M3: another setting never moves the provider or a typed model). A new default provider moves an
  /// untouched provider, which then re-picks its model and account — unless Chase typed a model, which
  /// keeps its provider (A8).
  private func defaultChanged(_ key: SettingKey) {
    let defaults = settings.launchDefaults
    switch key {
    case .launchKind:
      launchKindField.defaultChanged(to: defaults.launchKind)
    case .shellProgram:
      commandField.defaultChanged(to: defaults.shellProgram)
    case .defaultProvider:
      guard !modelField.isPicked else { return }
      let oldProvider = providerField.value
      providerField.defaultChanged(to: defaults.provider)
      guard providerField.value != oldProvider else { return }
      selectionBeforeSwitch = nil
      providerChanged()
      prompt.picked(provider: provider)
    case .claudeModel, .codexModel:
      modelField.defaultChanged(to: defaults.model(for: provider))
    default:
      return
    }
  }
}
