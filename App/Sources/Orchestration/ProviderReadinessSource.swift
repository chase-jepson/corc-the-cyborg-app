import CommandOSShell
import Foundation
import OrchestrationCore
import SessionAllocation
import SessionPaneCore
import TerminalCore
import UsageCore

/// Each account's and each provider's readiness now (provider parity PP4, plan §5.2): what was found at
/// launch, for every account Corc looks for (R3: a missing folder reads "no account"), what usage
/// says (`ReadinessSignalMapper`), and what the newest sign-in check says (PP5, `UsageStore`; with usage
/// on or off) — each with when it was learned, so the newer of two that disagree counts. Read where it
/// is used, so a view that reads it is observed through the usage store.
@MainActor
struct ProviderReadinessSource {
  let usage: UsageStore

  var board: ReadinessBoard {
    let facts = AgentToolchainConfiguration.current.readinessFacts(
      lookedFor: AgentToolchainConfiguration.accountChecks.map(\.subscription),
      usage: { ReadinessSignalMapper.signal(for: usage.account(for: $0)) },
      usageAt: { ReadinessSignalMapper.signalDate(for: usage.account(for: $0), policy: usage.freshnessPolicy) },
      signInCheck: { usage.signInCheck(for: $0) },
      signInCheckAt: { usage.signInCheckDate(for: $0) })
    return ReadinessBoard(facts: facts, forced: Date() >= Self.forcedFrom ? Self.forced : [:])
  }

  /// What the launch forms' ask reads (Chase's R11, R12): each provider's readiness, and the providers
  /// whose every account on this Mac is at its usage limit — known only while usage is on.
  var launchReadiness: LaunchReadiness {
    launchReadiness(board)
  }

  /// What a Relaunch of `subscription`'s session asks with (Chase's R23): that account's readiness, as a
  /// resume cannot move to another account, and the other provider's best.
  func relaunchReadiness(for subscription: Subscription) -> LaunchReadiness {
    let board = board
    return launchReadiness(board).relaunching(subscription, accountReadiness: board.accounts[subscription] ?? .unknown)
  }

  /// The account a Relaunch ask's "Use <other>" starts its new session on (R23): a ready account of
  /// `provider` on this Mac, the one on `side` first; else the toolchain's pick, as a launch form's.
  func newSessionAccount(on provider: Provider, keeping side: Workspace) -> Workspace? {
    let toolchain = AgentToolchainConfiguration.current
    return board.readyAccount(of: provider, preferring: side, among: toolchain.workspaces(for: provider))
      ?? toolchain.workspaceSelection(for: provider, keeping: side)
  }

  /// The account a Relaunch ask's "Use <other>" would start on, when it is on the other side from the
  /// exited session's (personal ↔ work): the note names it (corc LOW-4). nil when it is on the same side,
  /// when there is none, or when the popover offers no "Use <other>" (`RelaunchAskShown.otherSideAccount`).
  func otherSideAccount(for shown: RelaunchAskShown, from subscription: Subscription) -> Workspace? {
    shown.otherSideAccount(from: subscription) { newSessionAccount(on: $0, keeping: subscription.workspace) }
  }

  private func launchReadiness(_ board: ReadinessBoard) -> LaunchReadiness {
    LaunchReadiness(
      providers: board.providers,
      atLimit: LaunchAdvisor().providersAtLimit(
        accounts: AgentToolchainConfiguration.current.accounts.map(\.subscription),
        quotas: usage.quotaFacts.mapValues(\.launchQuota), isUsageOn: usage.isEnabled))
  }

  /// The Debug-only `--commandos-readiness claude=signedOut` argument (`ReadinessOverride`), for the
  /// headed and live checks: they must never sign out or edit Chase's real account folders. A Release
  /// build ignores it.
  private static let forced = ReadinessOverride.parse(CommandLine.arguments, isAllowed: isOverrideAllowed)
  /// When `forced` starts to apply: from the first read, or `--commandos-readiness-after` seconds after
  /// it, for a headed check of a Relaunch ask (R23). With no delay it is the distant past, so the first
  /// read is forced too, whichever clock read runs first (corc LOW-2).
  private static let forcedFrom = ReadinessOverride.start(
    delay: ReadinessOverride.delay(CommandLine.arguments, isAllowed: isOverrideAllowed), firstRead: Date())

  #if DEBUG
    private static let isOverrideAllowed = true
  #else
    private static let isOverrideAllowed = false
  #endif
}

/// The ask's "Sign in" (PP4): the provider's own sign-in command (`AgentSignInResolver`) in a shell pane
/// of the project, for the account's config folder. Corc only starts it — the CLI and the browser
/// handle every credential. One per account at a time: a second Sign In… gets the running one (review
/// L4). When the pane ends or closes, that account is read again at once, past "Refresh now"'s debounce
/// (review M1), and its sign-in is checked again (PP5), so the next opening sees the new sign-in instead
/// of the old "not signed in" or "signed out". A pane reused after its watch ran out is watched again
/// (PP4 N2); one pane never has two watches (`AgentSignInSessions.beginWatch`).
@MainActor
enum SignInPane {
  /// How long a sign-in pane is watched for its end; past that, the next asking opening refreshes, and
  /// reusing the pane watches it again.
  private static let watchLimit = Duration.seconds(15 * 60)
  private static let watchInterval = Duration.seconds(2)
  /// How often a held account checks whether the old sign-in's surviving processes have ended.
  private static let survivorPollInterval = Duration.seconds(2)
  private static var sessions = AgentSignInSessions()

  /// The account's sign-in session while it still runs, wherever it runs; nil when none does.
  static func running(_ subscription: Subscription, registry: SessionRegistry) -> UUID? {
    sessions.running(for: subscription, isRunning: { isRunning($0, in: registry) })
  }

  /// The account's running sign-in session, or a new one in `project`. Throws while the account's old
  /// session is still being closed for a new one (R15): two logins must never race on the credential
  /// files.
  static func launch(
    _ subscription: Subscription, project: ProjectContext, registry: SessionRegistry, usage: UsageStore
  ) throws -> UUID {
    guard !sessions.isClosing(subscription) else { throw AgentSignInError.stillClosing(subscription.provider) }
    if let running = sessions.running(for: subscription, isRunning: { isRunning($0, in: registry) }) {
      refreshUsageWhenItEnds(running, subscription: subscription, registry: registry, usage: usage)
      return running
    }
    let request = try AgentSignInResolver(toolchain: AgentToolchainConfiguration.current)
      .request(subscription: subscription, projectDirectory: project.url.path)
    let id = try registry.create(
      request: request,
      metadata: SessionPaneMetadata(
        kind: .shell, label: AgentSignInResolver.label(for: subscription), projectID: project.id))
    sessions.started(id, for: subscription)
    refreshUsageWhenItEnds(id, subscription: subscription, registry: registry, usage: usage)
    return id
  }

  /// "Start a New Sign-In Here" (R15): ends the account's sign-in session `old` — on a thread of its own,
  /// as closing a grid pane does: the teardown can take seconds — then starts a new one in `project`,
  /// but only once every process of the old one is gone (`SignInReplacement`): two logins must never
  /// race on the credential files. Returns the new session, or nil when the old one did not stop — the
  /// account then stays held until the processes that outlived the teardown end (review-ask LOW-3).
  static func replace(
    _ old: UUID, with subscription: Subscription, project: ProjectContext, registry: SessionRegistry,
    usage: UsageStore
  ) async throws -> UUID? {
    guard sessions.beginClosing(subscription) else { throw AgentSignInError.stillClosing(subscription.provider) }
    TerminalViewStore.shared.release(old)
    let report: TeardownReport? = await withCheckedContinuation { done in
      guard let pane = registry.detach(old) else { return done.resume(returning: nil) }
      DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: pane.close()) }
    }
    guard SignInReplacement.mayStartNew(after: report) else {
      holdWhileRunning(report?.survivors ?? [], subscription: subscription)
      return nil
    }
    // Before the launch, on the same main-actor turn: nothing else can start a sign-in in between.
    sessions.endClosing(subscription)
    return try launch(subscription, project: project, registry: registry, usage: usage)
  }

  /// Keeps `subscription` held — no new sign-in for it — while any of `pids` (processes that outlived
  /// the old session's teardown) still runs, then lets sign-ins start again (review-ask LOW-3). A loop
  /// pass always really waits; a recycled pid counts as gone (`SignInReplacement.isStillHeld`).
  private static func holdWhileRunning(_ pids: [pid_t], subscription: Subscription) {
    let survivors = pids.compactMap(ProcessIdentity.capture(pid:))
    Task {
      defer { sessions.endClosing(subscription) }
      while SignInReplacement.isStillHeld(by: survivors, live: ProcessIdentity.capture(pid:)) {
        do {
          try await Task.sleep(for: survivorPollInterval)
        } catch {
          return
        }
      }
    }
  }

  /// Registered and its program has not exited.
  private static func isRunning(_ id: UUID, in registry: SessionRegistry) -> Bool {
    registry.pane(id).map { $0.activity.snapshot().exit == nil } ?? false
  }

  /// Watches `id` until it ends, then refreshes the account — unless a watch is already on it.
  private static func refreshUsageWhenItEnds(
    _ id: UUID, subscription: Subscription, registry: SessionRegistry, usage: UsageStore
  ) {
    guard sessions.beginWatch(id) else { return }
    Task {
      defer { sessions.endWatch(id) }
      let deadline = ContinuousClock.now + watchLimit
      while ContinuousClock.now < deadline {
        // A cancelled sleep ends the watch: a loop pass must always really wait.
        do {
          try await Task.sleep(for: watchInterval)
        } catch {
          return
        }
        if isRunning(id, in: registry) { continue }
        await usage.refreshAfterSignIn(subscription)
        return
      }
    }
  }
}
