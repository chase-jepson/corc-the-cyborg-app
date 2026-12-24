import CommandOSShell
import Foundation
import Observation
import PlaybookCore
import SessionAllocation

/// A fixed stand-in for Playbooks: a snapshot run's (it never scans, runs, takes the scheduler lock or
/// posts a notification, plan §3.10) and the fixture rows of the window's snapshots (lane PB4 owns
/// this body, PB4 #1; O1: bodies only). PB4 may add fake-only members and initializers for per-shot
/// variants (O11); the seam's members stay as they are.
///
/// Its data is fixed at init: every query answers from it and every control does nothing, so a shot
/// never changes while it renders. A snapshot run picks the data with the `commandos.snapshot.playbooks`
/// default in its spec (`Fixture`); with none it is empty, so the standard shots stay as they were.
@MainActor
@Observable
final class FakePlaybooks: PlaybooksProviding {
  /// Which data a snapshot run shows.
  enum Fixture: String {
    /// No playbooks and no starters, like the service before lane PB3: the window's empty state.
    case empty
    /// Every chip state, findings in all six sections, a kept copy, an unread run (revealed at open).
    case sample
    /// The sample, with an unreadable `state.json` (Move Aside and Start Fresh).
    case unreadable
    /// The sample, with Pause All on and another Corc running the schedules (both banners).
    case paused

    /// The snapshot spec's `defaults` key that picks the fixture.
    static let defaultsKey = "commandos.snapshot.playbooks"
  }

  private(set) var library: PlaybookLibrary
  private(set) var runToReveal: PlaybookRunRef?
  /// Fixed: no model list is ever read.
  let knownModels = PlaybookKnownModels.builtIn
  @ObservationIgnored private let runsByPlaybook: [PlaybookKey: [PlaybookRunSummary]]
  @ObservationIgnored private let details: [PlaybookRunRef: PlaybookRunDetail]
  @ObservationIgnored private let offersStarters: Bool

  /// A snapshot run's stand-in (`AppModel`): the fixture its spec names.
  convenience init() {
    let name = AppDefaults.store.string(forKey: Fixture.defaultsKey)
    self.init(fixture: name.flatMap(Fixture.init(rawValue:)) ?? .empty)
  }

  init(fixture: Fixture, now: Date = Date()) {
    offersStarters = fixture != .empty
    guard fixture != .empty else {
      library = .empty
      runsByPlaybook = [:]
      details = [:]
      return
    }
    let sample = PlaybooksSample(now: now)
    library = PlaybookLibrary(
      projects: sample.groups, isPauseAll: fixture == .paused, isSchedulerElsewhere: fixture == .paused,
      isUsageOn: false,
      unreadableState: fixture == .unreadable ? "The Playbooks state file can't be read: it is damaged" : nil,
      hasUnread: true, hasUnreadRun: true, toolbarRun: sample.newestUnread, lastScanned: now)
    runsByPlaybook = sample.runs
    details = sample.details
    runToReveal = sample.revealed
  }

  // MARK: Launch and quit

  func startAfterLaunch() {}

  func beginQuit() {}

  func finishQuit() {}

  // MARK: The list

  func rescan() {}

  func rescanIfChanged() {}

  // MARK: Controls

  func runNow(_ playbook: PlaybookKey, confirmedSpendLinesHash: String) async throws {}

  func runNowPreview(for playbook: PlaybookKey) async -> PlaybookRunNowPreview? {
    PlaybookRunNowPreview(
      account: .claudePersonal, model: PlaybookTunables.auditDefaultModel(for: .claude),
      timeLimitMinutes: PlaybookTunables.defaultTimeLimitMinutes, quota: nil, spendLinesHash: "fake")
  }

  func stop(_ playbook: PlaybookKey) async throws {}

  func pause(_ playbook: PlaybookKey) async throws {}

  func resume(_ playbook: PlaybookKey) async throws {}

  func turnOn(_ playbook: PlaybookKey) async throws {}

  func turnOff(_ playbook: PlaybookKey) async throws {}

  func approveChanges(_ playbook: PlaybookKey) async throws {}

  func setPauseAll(_ isPaused: Bool) async throws {}

  func moveStateAside() async throws {}

  // MARK: Runs

  func runs(of playbook: PlaybookKey) async throws -> [PlaybookRunSummary] {
    runsByPlaybook[playbook] ?? []
  }

  func runDetail(_ run: PlaybookRunRef) async throws -> PlaybookRunDetail? {
    details[run]
  }

  /// Kept unread, so the dot shows in every shot.
  func markRead(_ run: PlaybookRunRef) async throws {}

  // MARK: Add Starter Playbooks…

  func starterOptions(for project: ProjectContext) async throws -> [PlaybookStarterOption] {
    guard offersStarters else { return [] }
    let present = Set(library.projects.first { $0.project.id == project.id }?.playbooks.map(\.key.id) ?? [])
    return zip(StarterPlaybooks.ids, PlaybooksSample.starters).map { id, starter in
      PlaybookStarterOption(
        id: id, name: starter.name, role: starter.role,
        folder: project.url.appendingPathComponent(".commandos/playbooks/\(id)", isDirectory: true),
        isAlreadyThere: present.contains(id))
    }
  }

  func addStarters(_ ids: [String], to project: ProjectContext) async throws -> [URL] { [] }

  // MARK: Own copies

  func worktreeCopies() async throws -> [PlaybookCopy] {
    runsByPlaybook.values.flatMap { $0.compactMap(\.keptCopy) }
  }

  func copyRemovalBlocker() async -> PlaybookCopyRemovalBlocker? { nil }

  func markCopyRemoved(at path: String) async throws {}

  // MARK: Notification click

  func run(forNotificationID id: String) -> PlaybookRunRef? {
    runsByPlaybook.values.lazy.flatMap { $0 }.first { $0.run.runID == id }?.run
  }

  func reveal(_ run: PlaybookRunRef?) {
    runToReveal = run
  }
}

// MARK: - The sample

/// The `sample` fixture: the snapshot fixture's projects (`~/projects/<name>` under the run's own
/// home), with every chip state of plan §3.11, findings in all six sections, a kept copy, a skipped
/// slot and an unread run. Times are relative to `now`.
private struct PlaybooksSample {
  static let starters: [(name: String, role: String)] = [
    ("Architecture & scalability", "Senior system-design architect"),
    ("Security", "Application security reviewer"),
    ("New-engineer logic review", "New engineer reading the code for the first time"),
    ("Docs drift", "Technical writer checking docs against code"),
  ]

  let now: Date
  private(set) var groups: [PlaybookProjectGroup] = []
  private(set) var runs: [PlaybookKey: [PlaybookRunSummary]] = [:]
  private(set) var details: [PlaybookRunRef: PlaybookRunDetail] = [:]
  private(set) var revealed: PlaybookRunRef?
  /// The toolbar button's run: the newest of the two unread ones.
  private(set) var newestUnread: PlaybookRunRef?

  init(now: Date) {
    self.now = now
    let cockpit = Self.project("cockpit-demo")
    let api = Self.project("api-server")
    let landing = Self.project("landing-page")
    let security = key(cockpit, "security")
    let architecture = key(cockpit, "architecture-scalability")
    let breached = key(api, "security")

    let securityRuns = [
      summary(security, "0930-0800-a1b2", minutesAgo: 118, minutes: 6, outcome: .completed(counts(2, 1, 3, 2, 1, 1)), unread: true),
      summary(security, "0929-0800-c3d4", minutesAgo: 1_558, minutes: 0, outcome: .skipped(reason: SkipReason.usageOff.description)),
      summary(security, "0928-0800-e5f6", minutesAgo: 2_998, minutes: 5, outcome: .completed(counts(3, 0, 1, 0, 0, 0))),
    ]
    let breachRun = summary(
      breached, "0930-0900-k1l2", minutesAgo: 58, minutes: 3, outcome: .stopped, isFenceBreach: true, unread: true,
      kept: "A file changed in the copy: Sources/Server/Routes.swift")
    runs = [
      security: securityRuns,
      architecture: [summary(architecture, "0930-1004-g7h8", minutesAgo: 3, minutes: nil, outcome: nil)],
      breached: [breachRun],
    ]
    details[securityRuns[0].run] = detail(securityRuns[0], project: cockpit, findings: Self.findings)
    details[securityRuns[1].run] = detail(securityRuns[1], project: cockpit, findings: nil, report: nil)
    details[breachRun.run] = detail(breachRun, project: api, findings: nil)
    if let running = runs[architecture]?.first {
      details[running.run] = detail(running, project: cockpit, findings: nil, report: nil)
    }
    revealed = securityRuns[0].run
    newestUnread = breachRun.run

    groups = [
      PlaybookProjectGroup(project: cockpit, limit: nil, playbooks: [
        row(security, "Security", role: "Application security reviewer", mode: .on, next: 22 * 60, last: securityRuns[0]),
        row(architecture, "Architecture & scalability", role: "Senior system-design architect", mode: .on,
            runningSince: 192, last: runs[architecture]?.first),
        row(key(cockpit, "api-contracts"), "API contracts", role: "API reviewer", schedule: .manual, mode: .off),
        row(key(cockpit, "release-notes"), "Release notes", role: "Technical writer", mode: .needsReview,
            last: summary(key(cockpit, "release-notes"), "0927-0800-m3n4", minutesAgo: 4_438, minutes: 4,
                          outcome: .completed(counts(0, 0, 4, 1, 0, 0)))),
        invalidRow(key(cockpit, "dependency-audit")),
      ]),
      PlaybookProjectGroup(project: api, limit: nil, playbooks: [
        row(breached, "Security", role: "Application security reviewer", mode: .paused(.fenceBreach), last: breachRun),
        row(key(api, "performance"), "Performance", role: "Performance engineer", mode: .paused(.byOwner)),
        row(key(api, "codex-logic-review"), "Codex logic review", role: "New engineer", provider: .codex, mode: .off),
        missingRow(key(api, "old-audit")),
      ]),
      PlaybookProjectGroup(project: landing, limit: .notInGitRepository, playbooks: [
        row(key(landing, "copy-review"), "Copy review", role: "Editor", mode: .off),
      ]),
    ]
  }

  // MARK: Builders

  private static func project(_ name: String) -> ProjectContext {
    ProjectContext(url: URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("projects/\(name)", isDirectory: true))
  }

  private func key(_ project: ProjectContext, _ id: String) -> PlaybookKey {
    PlaybookKey(repository: project.url.path, projectSubpath: "", id: id)
  }

  private func fileURL(_ key: PlaybookKey) -> URL {
    URL(fileURLWithPath: key.repository).appendingPathComponent(".commandos/playbooks/\(key.id)/PLAYBOOK.md")
  }

  private func counts(_ new: Int, _ reopened: Int, _ stillOpen: Int, _ resolved: Int, _ notRechecked: Int, _ notSent: Int)
    -> FindingsCounts
  {
    FindingsCounts(
      new: new, reopened: reopened, stillOpen: stillOpen, resolved: resolved, notRechecked: notRechecked, notSent: notSent)
  }

  private func row(
    _ key: PlaybookKey, _ name: String, role: String, schedule: PlaybookSchedule = .weekly(.mon, TimeOfDay(hour: 8, minute: 0)),
    provider: Provider = .claude, mode: PlaybookMode, next minutesAhead: Int? = nil, runningSince secondsAgo: Int? = nil,
    last: PlaybookRunSummary? = nil
  ) -> PlaybookRow {
    let definition = PlaybookDefinition(
      id: key.id, name: name, role: role, targets: key.id == "security" ? ["Sources/", "App/"] : ["."],
      schedule: schedule, provider: provider, account: .auto, model: .auditDefault, timeLimitMinutes: 30,
      body: "Review the code.")
    let record = PlaybookRecord(mode: mode, runningRunID: secondsAgo == nil ? nil : last?.run.runID)
    return PlaybookRow(
      key: key, fileURL: fileURL(key), definition: definition, problem: nil, record: record,
      chip: PlaybookChip(record: record, scan: .valid(spendLinesHash: definition.spendLinesHash), provider: provider),
      isQueued: false, runningSince: secondsAgo.map { now.addingTimeInterval(-Double($0)) },
      nextRun: minutesAhead.map { now.addingTimeInterval(Double($0) * 60) }, lastRun: last)
  }

  private func invalidRow(_ key: PlaybookKey) -> PlaybookRow {
    let record = PlaybookRecord(mode: .off, isInvalid: true)
    return PlaybookRow(
      key: key, fileURL: fileURL(key), definition: nil, problem: "Line 4: unknown key `scheduel`", record: record,
      chip: PlaybookChip(record: record, scan: .invalid, provider: nil), isQueued: false, runningSince: nil,
      nextRun: nil, lastRun: nil)
  }

  private func missingRow(_ key: PlaybookKey) -> PlaybookRow {
    let record = PlaybookRecord(mode: .on, isMissing: true)
    return PlaybookRow(
      key: key, fileURL: fileURL(key), definition: nil, problem: nil, record: record,
      chip: PlaybookChip(record: record, scan: .missing, provider: nil), isQueued: false, runningSince: nil,
      nextRun: nil, lastRun: nil)
  }

  private func summary(
    _ key: PlaybookKey, _ runID: String, minutesAgo: Int, minutes: Int?, outcome: PlaybookRunResult?,
    isFenceBreach: Bool = false, unread: Bool = false, kept keptReason: String? = nil
  ) -> PlaybookRunSummary {
    let started = now.addingTimeInterval(-Double(minutesAgo) * 60)
    let isSkip: Bool = if case .skipped? = outcome { true } else { false }
    let copyPath = key.repository + ".worktrees/playbook-\(key.id)"
    let copy = keptReason.map { reason in
      PlaybookCopy(
        playbook: key, playbookName: "Security", runID: runID, ownerID: UUID(), projectID: key.repository,
        worktreePath: copyPath, branch: "cos/playbook-\(key.id)", baseCommit: "9f3c2a1", baseBranch: "main",
        launchDirectory: copyPath, isRunning: false, isInUse: false, keptReason: reason)
    }
    // A breach with a kept copy is the fence check's; without one, the stream watcher's.
    let fence = PlaybookFenceFacts(
      hasFenceProblems: isFenceBreach && keptReason != nil,
      copy: keptReason != nil ? .kept : isSkip ? .notOnRecord : .removed)
    return PlaybookRunSummary(
      run: PlaybookRunRef(playbook: key, runID: runID), trigger: minutesAgo < 60 ? .runNow : .scheduled,
      startedAt: started, endedAt: minutes.map { started.addingTimeInterval(Double($0) * 60) },
      outcome: outcome.map { PlaybookRunOutcome($0, isFenceBreach: isFenceBreach) },
      account: isSkip ? nil : .claudePersonal, model: isSkip ? nil : "opus", commit: isSkip ? nil : "9f3c2a1",
      isUnread: unread, keptCopy: copy, fence: fence)
  }

  private func detail(
    _ summary: PlaybookRunSummary, project: ProjectContext, findings: PlaybookRunFindings?, report: String? = Self.report
  ) -> PlaybookRunDetail {
    PlaybookRunDetail(
      summary: summary, report: report, findings: findings,
      folder: URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent("Library/Application Support/corc-the-cyborg/playbooks/\(project.name)/runs/\(summary.run.runID)"))
  }

  private static func finding(
    _ number: Int, _ severity: FindingSeverity, _ title: String, _ location: String, _ detail: String,
    status: FindingStatus = .open
  ) -> LedgerFinding {
    LedgerFinding(
      id: "F-\(number)", status: status, severity: severity, title: title, location: location, detail: detail,
      firstSeenRun: "0928-0800-e5f6", lastSeenRun: "0930-0800-a1b2", resolvedRun: status == .resolved ? "0930-0800-a1b2" : nil)
  }

  private static let findings = PlaybookRunFindings(
    new: [
      finding(14, .high, "Session token written to the debug log", "Sources/Auth/Session.swift:88",
              "The refresh path logs the whole response, including the token, at debug level."),
      finding(15, .medium, "Rate limit missing on password reset", "Sources/Server/Routes.swift:142",
              "POST /reset has no limiter, so an attacker can send unlimited reset emails."),
    ],
    reopened: [
      finding(9, .medium, "Temp files created world-readable", "Sources/Export/Exporter.swift:31",
              "The export writes to a temp file with default permissions before it moves it."),
    ],
    stillOpen: [
      finding(4, .low, "Error message names the internal host", "Sources/Server/Errors.swift:17",
              "A 500 response includes the database host name."),
      finding(6, .medium, "Cookie without SameSite", "Sources/Auth/Cookies.swift:12",
              "The session cookie sets Secure and HttpOnly but no SameSite attribute."),
      finding(7, .low, "Old TLS versions allowed in the test server", "Scripts/dev-server.sh:5", "TLS 1.0 is still enabled."),
    ],
    resolved: [
      finding(2, .high, "SQL built by string concatenation", "Sources/Store/Query.swift:54",
              "Now uses bound parameters.", status: .resolved),
      finding(5, .low, "Unused admin route", "Sources/Server/Routes.swift:201", "The route was removed.", status: .resolved),
    ],
    notRechecked: [
      finding(3, .medium, "Secrets file not in .gitignore", ".gitignore:1", "config/secrets.yml is not ignored."),
    ],
    notSent: [
      finding(1, .low, "Verbose server banner", "Sources/Server/Main.swift:9", "The banner prints the version."),
    ],
    warnings: ["The agent reused F-8 for a finding in another file, so Corc filed it as new (F-15)."])

  private static let report = """
    # Security audit — cockpit-demo

    Reviewed **Sources/** and **App/** at commit `9f3c2a1`.

    Two new problems, one old one back. See the [OWASP session guide](https://cheatsheetseries.owasp.org) \
    and the [internal notes](file:///private/tmp/notes.md) (not a web link, so it does not open).

    - F-14: the refresh path logs the token.
    - F-15: password reset has no rate limit.
    """
}
