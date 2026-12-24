import AppKit
import CommandOSShell
import CoreGraphics
import Foundation
import OrchestrationCore
import SessionAllocation
import UsageCore

/// The app's live usage (plan §3, S2.3/S2.4): a thin main-actor wrapper over UsageCore's tested
/// `UsageMonitor`. It builds one probe per account this Mac has (`AgentToolchain.accounts`, never a
/// fixed two), runs them through the bounded `ProcessProbeRunner`, and forwards wake-from-sleep.
/// Reads go straight to the monitor, so a view that reads them is observed through it.
///
/// Off until Chase turns it on ("Show usage", `UsageOptIn`). While off, no probe runs.
///
/// It also holds the sign-in check (provider parity PP5, `SignInMonitor`), which runs with usage on OR
/// off (Chase, Q6): at app launch, after wake (once the screen is unlocked), when Settings ▸ Agents
/// shows, when a sign-in session ends, on "Refresh now" (which a launch form that asks calls), and when
/// usage starts reading a plan after a "signed out" check. A snapshot run never checks.
///
/// It also holds the Codex update note (R25, `CodexUpdateCheck`), also with usage on or off: Settings ▸
/// Agents showing reads Codex's version and the newest one known. A snapshot run never checks.
@MainActor
@Observable
final class UsageStore {
  @ObservationIgnored private let monitor: UsageMonitor
  @ObservationIgnored private let signIn: SignInMonitor
  @ObservationIgnored private var wakeObserver: (any NSObjectProtocol)?
  @ObservationIgnored private var unlockObserver: (any NSObjectProtocol)?
  @ObservationIgnored private var activeObserver: (any NSObjectProtocol)?
  /// Holds a wake's sign-in check until the screen is unlocked (review-pp5 LOW-3).
  @ObservationIgnored private var wakeGate = SignInWakeGate()
  /// nil in a snapshot run: it never reads Codex's files or asks an index.
  @ObservationIgnored private let codexUpdate: CodexUpdateCheck?

  /// Settings ▸ Agents' quiet note when a newer Codex is out (R25); nil when Codex is current, or
  /// Corc cannot tell (yet).
  private(set) var codexUpdateNote: CodexUpdateNote?

  /// `launchEnvironment` is the app's real login environment; each probe and sign-in check strips it
  /// with the agent launch rules (`AgentLaunchResolver`) plus UsageCore's own, then sets the account's
  /// folder (A2). `checksSignIn` and `checksCodexUpdate` are false in a snapshot run: it never checks a
  /// sign-in or a Codex version.
  init(
    launchEnvironment: ProcessLaunchEnvironment, toolchain: AgentToolchain = AgentToolchainConfiguration.current,
    defaults: UserDefaults = AppDefaults.store, checksSignIn: Bool = !SnapshotMode.isActive,
    checksCodexUpdate: Bool = !SnapshotMode.isActive
  ) {
    let workingDirectory = Self.probeWorkingDirectory()
    let probes = toolchain.accounts.map { account in
      UsageAccountProbe.make(
        subscription: account.subscription, executablePath: account.executablePath,
        configHome: account.configHome, claudeDefaultConfigDir: toolchain.claudeDefaultConfigDir,
        baseEnvironment: launchEnvironment.baseEnvironment,
        removingPrefixes: AgentLaunchResolver.removedEnvironmentPrefixes, workingDirectory: workingDirectory)
    }
    monitor = UsageMonitor(probes: probes, runner: ProcessProbeRunner(), optIn: UsageOptIn(defaults: defaults))
    let checks = toolchain.accounts.map { account in
      SignInProbe.make(
        subscription: account.subscription, executablePath: account.executablePath,
        configHome: account.configHome, claudeDefaultConfigDir: toolchain.claudeDefaultConfigDir,
        baseEnvironment: launchEnvironment.baseEnvironment,
        removingPrefixes: AgentLaunchResolver.removedEnvironmentPrefixes, workingDirectory: workingDirectory)
    }
    signIn = SignInMonitor(probes: checks, runner: ProcessSignInRunner(), runsChecks: checksSignIn)
    // A plan reading after a "signed out" check means a sign-in since (from a terminal): check again.
    monitor.didFinishProbe = { [signIn] account in signIn.usageDidRead(account) }
    codexUpdate =
      checksCodexUpdate
      ? CodexUpdateCheck(
        executablePath: toolchain.codexExecutablePath, codexHomes: toolchain.codexHomeByWorkspace.values.sorted(),
        store: CodexLatestCheckStore(defaults: defaults), fetcher: URLSessionCodexReleaseFetcher())
      : nil
  }

  // MARK: Read by the usage sidebar (S3) and the launch advice (S4)

  var isEnabled: Bool { monitor.isEnabled }
  /// One row per account, in toolchain order.
  var accounts: [AccountUsage] { monitor.accounts }
  /// For `LaunchAdvisor`: only a fresh reading maps to `.exact` facts.
  var quotaFacts: [Subscription: MappedQuota] {
    #if DEBUG
      // Debug ▸ Simulate Usage Reading: applied on read, so a real refresh never wipes it.
      return simulatedReadings.applied(
        to: monitor.quotaFacts, accounts: monitor.subscriptions, now: Date())
    #else
      return monitor.quotaFacts
    #endif
  }
  #if DEBUG
    /// Memory only; gone at quit.
    private(set) var simulatedReadings = SimulatedUsageReadings()
    var simulatedSubscriptions: [Subscription] { monitor.subscriptions }
    func simulate(_ window: SimulatedUsageReadings.Window, of subscription: Subscription, percent: Double) {
      simulatedReadings = simulatedReadings.setting(window, of: subscription, toPercent: percent)
    }
    func clearSimulatedReadings() { simulatedReadings = SimulatedUsageReadings() }
  #endif
  /// The age limits the accounts are classified with; the sidebar dates its rows by the same ones.
  var freshnessPolicy: FreshnessPolicy { monitor.freshnessPolicy }
  /// A new subscription to threshold crossings (75 %, 90 %), once per account, window and threshold
  /// — for the opt-in notifier (S3.3). Each call is its own stream; ending its task ends only it.
  func makeThresholdAlerts() -> AsyncStream<ThresholdAlert> {
    monitor.makeThresholdAlerts()
  }

  func account(for subscription: Subscription) -> AccountUsage? {
    monitor.account(for: subscription)
  }

  /// What the newest sign-in check says about `subscription` (`unknown` before one has answered).
  func signInCheck(for subscription: Subscription) -> SignInSignal {
    signIn.signal(for: subscription)
  }

  /// When that answer came; nil when it is unknown. Readiness lets the newer of two disagreeing answers
  /// count (review-pp5 LOW-1).
  func signInCheckDate(for subscription: Subscription) -> Date? {
    signIn.checkedAt(for: subscription)
  }

  // MARK: Controls

  /// "Show usage" (true) / "Turn usage off" (false, A8). Remembered across launches.
  func setEnabled(_ enabled: Bool) {
    monitor.setEnabled(enabled)
  }

  /// "Refresh now": joins a running probe, else polls (debounced). It also checks every account's
  /// sign-in again (PP5), with usage on or off: a launch form that asks calls it, so a stale "signed
  /// out" does not stand, as a stale "not signed in" does not (R2). Returns when both finish.
  func refresh() async {
    async let check: Void = signIn.checkAll()
    await monitor.refresh()
    await check
  }

  /// The limit watch needs `subscription`'s reading after a wake (core-three F4, review-f4 B2): its next
  /// poll comes now, within its failure backoff (A7) and the refresh debounce. No sign-in check, unlike
  /// "Refresh now". Off: nothing.
  func requestReading(for subscription: Subscription) {
    monitor.requestReading(subscription)
  }

  /// A sign-in session for `subscription` just ended (provider parity PP4, R2): read that account now,
  /// past "Refresh now"'s debounce and its failure backoff, and check its sign-in again (PP5) — an old
  /// "signed out" must not outlive the sign-in. Returns when both end.
  func refreshAfterSignIn(_ subscription: Subscription) async {
    async let check: Void = signIn.checkAfterSignIn(subscription)
    await monitor.refreshAfterSignIn(subscription)
    await check
  }

  /// Checks every account's sign-in again (PP5): app launch, after wake, Settings ▸ Agents showing. Joins
  /// a check already running; returns at once.
  func checkSignIn() {
    Task { await signIn.checkAll() }
  }

  /// Settings ▸ Agents showing (R25): reads Codex's version and the newest one known, with usage on or
  /// off. The index is asked at most once a day, off the main actor, and a failure is silent. Joins a
  /// check already running; returns at once.
  func checkCodexUpdate() {
    guard let codexUpdate else { return }
    Task { codexUpdateNote = await codexUpdate.note() }
  }

  /// App launch: subscribes the opt-in alert notifier first — a crossing sent before anyone listens is
  /// marked fired and never sent again — then starts the poll loops (none while usage is off), checks
  /// every account's sign-in (with usage on or off), and listens for wake from sleep, which does both
  /// again. A wake's sign-in check waits for the screen unlock (`SignInWakeGate`): a locked login
  /// keychain must never prompt or read as "signed out". Corc becoming active also releases it once
  /// the screen reads unlocked, in case an unlock path never posts the notification (review-pp5 LOW-B).
  /// The notifier ignores a repeat call.
  func start() {
    UsageAlertNotifier.shared.start(following: self)
    monitor.start()
    checkSignIn()
    guard wakeObserver == nil else { return }
    wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.monitor.didWake()
        if self.wakeGate.didWake(isScreenLocked: Self.isScreenLocked()) { self.checkSignIn() }
      }
    }
    unlockObserver = DistributedNotificationCenter.default().addObserver(
      forName: Self.screenUnlockedNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, self.wakeGate.screenDidUnlock() else { return }
        self.checkSignIn()
      }
    }
    activeObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, self.wakeGate.appDidBecomeActive(isScreenLocked: Self.isScreenLocked()) else { return }
        self.checkSignIn()
      }
    }
  }

  /// Stops the poll loops and any running sign-in check, and stops listening for wake, unlock and
  /// activation. Usage stays on; `start()` resumes.
  func stop() {
    monitor.stop()
    signIn.stop()
    if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
    if let unlockObserver { DistributedNotificationCenter.default().removeObserver(unlockObserver) }
    if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
    wakeObserver = nil
    unlockObserver = nil
    activeObserver = nil
  }

  /// Posted by macOS when the screen is unlocked.
  private static let screenUnlockedNotification = Notification.Name("com.apple.screenIsUnlocked")

  /// The login session's screen is locked (the lock screen shows). Absent from the session dictionary
  /// while unlocked.
  private static func isScreenLocked() -> Bool {
    guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
    return session["CGSSessionScreenIsLocked"] as? Bool ?? false
  }

  /// A neutral folder for the probes to run in — never a project, so no repo config applies. If it
  /// cannot be created, the probes fail to start and show "unavailable"; nothing else breaks.
  private static func probeWorkingDirectory() -> URL {
    let directory = CommandOSDataFolder.url.appendingPathComponent("usage-probe", isDirectory: true)
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }
}
