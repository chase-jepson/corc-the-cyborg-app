import CommandOSShell
import Foundation
import Observation
import PlaybookCore
import SessionAllocation
import WorktreeCore

/// The Playbooks seam (unpublished plan "playbooks" §3.12, O1): what the app shell, the Playbooks
/// window, the Worktrees sheet and the Git panel call. The shared files (`AppModel`, `AppDelegate`,
/// `ContentView`, `CommandOSApp`, `AgentNoticePresenter`) reach Playbooks only through this folder, so
/// the lanes that fill it never edit them. `PlaybookService` conforms in a normal launch;
/// `FakePlaybooks` stands in for a snapshot run.
///
/// The seam is whole (O1): lane PB3 fills `PlaybookService`'s bodies and PB4 fills `FakePlaybooks`';
/// neither adds a requirement or changes a signature. Each line below names who fills the real body
/// and who calls it. The window's routes into the main window need no call here: Edit Playbook opens
/// `PlaybookRow.fileURL`, Show in Git Panel shows `PlaybookCopy.launchDirectory` through
/// `AppModel.gitPanelFocus`, and Show in Finder is `NSWorkspace` (PB4's view code, off while a sheet
/// is up).
///
/// A conformer is `@Observable`: the window and the toolbar dot read `library` and `runToReveal` in
/// their bodies. A control that fails throws, and the window shows the error's `localizedDescription`.
@MainActor
protocol PlaybooksProviding: AnyObject, Observable {
  // MARK: Launch and quit (AppDelegate)

  /// Once, after launch (never in a snapshot run): the launch sweep under the scheduler lock (plan
  /// §3.3, A5), then the scheduler (§3.10). PB3 fills.
  func startAfterLaunch()

  /// On quit, before the sessions shut down: SIGTERM a running audit's process group (§3.10). Its
  /// 0.5 s grace runs while the sessions shut down, so quitting stays inside the ~1.5 s bound. PB3.
  func beginQuit()

  /// On quit, after the sessions shut down: SIGKILL the group if it still runs (after waiting out
  /// what is left of the 0.5 s grace) and record the run `stopped` (§3.10). PB3.
  func finishQuit()

  // MARK: The list (Playbooks window, toolbar dot)

  /// Every playbook of every recent project, as the last library scan and `state.json` left them.
  /// PB3 fills; PB4's window and toolbar dot read it.
  var library: PlaybookLibrary { get }

  /// Scans the recents' playbook folders now (§3.10); `library` changes when the scan ends. PB3
  /// fills; PB4 calls it when the window opens.
  func rescan()

  /// Scans only when a playbook file changed since the last scan: a cheap look at the files, with no
  /// git. The window calls it every few seconds while it is open, so a saved edit to a `PLAYBOOK.md`
  /// shows there within seconds (QA pass 3 B2).
  func rescanIfChanged()

  /// The model names Corc knows (R19, 2026-10-02): the detail pane warns beside any other. The
  /// service reads the Codex accounts' model lists again at each `rescan()`.
  var knownModels: PlaybookKnownModels { get }

  // MARK: Controls (§3.10 manual fallback, §3.11 detail pane) — PB3 fills, PB4 calls

  /// Run Now: queues a run that ignores the spend guard's limits (§3.8–§3.9). Returns once the run
  /// is queued or started, not when it ends. Throws when it cannot run (Invalid, Missing, Codex off,
  /// already queued, `state.json` unreadable, another Corc busy). `confirmedSpendLinesHash` is
  /// the confirm's `PlaybookRunNowPreview.spendLinesHash`: the run skips, spending nothing, when the
  /// file's spend lines differ at its start (review L4).
  func runNow(_ playbook: PlaybookKey, confirmedSpendLinesHash: String) async throws

  /// What Run Now would use: the account, the model and that account's usage now, shown before it
  /// starts (§3.8). nil when the playbook cannot run.
  func runNowPreview(for playbook: PlaybookKey) async -> PlaybookRunNowPreview?

  /// Stop: ends the running run's process group (SIGTERM, then SIGKILL) and records it `stopped`, or
  /// drops a queued Run Now (PB3 #2).
  func stop(_ playbook: PlaybookKey) async throws

  /// Pause an On playbook (`PlaybookRecord.pausing`).
  func pause(_ playbook: PlaybookKey) async throws

  /// Resume a paused playbook, whatever paused it; its watermark is now (A8).
  func resume(_ playbook: PlaybookKey) async throws

  /// Turn On: approves the current spend lines and sets the watermark to now (A8). Asks for
  /// notification permission the first time only (PB3 #5).
  func turnOn(_ playbook: PlaybookKey) async throws

  /// Turn Off.
  func turnOff(_ playbook: PlaybookKey) async throws

  /// Approves a Needs-review playbook's changed spend lines (D9): back On with the watermark at now
  /// (A8), or back to the pause the review replaced (R20).
  func approveChanges(_ playbook: PlaybookKey) async throws

  /// Pause All Schedules on or off. Off sets every On playbook's watermark to now (A8). Run Now
  /// still works while it is on.
  func setPauseAll(_ isPaused: Bool) async throws

  /// Move Aside and Start Fresh (A15): renames the unreadable `state.json` to
  /// `state.json.unreadable-<stamp>`, never deletes it; every playbook then starts Off.
  func moveStateAside() async throws

  // MARK: Runs (detail pane) — PB3 fills, PB4 calls

  /// A playbook's runs, skipped slots included, newest first.
  func runs(of playbook: PlaybookKey) async throws -> [PlaybookRunSummary]

  /// One run's report and findings; nil when its record is gone.
  func runDetail(_ run: PlaybookRunRef) async throws -> PlaybookRunDetail?

  /// The run's report was shown: it no longer counts toward the toolbar dot. Writes the run record.
  func markRead(_ run: PlaybookRunRef) async throws

  // MARK: Add Starter Playbooks… (§3.11, §4) — PB3 fills, PB4's sheet calls

  /// The 4 starters for `project`, each with the folder it would add and whether that folder is
  /// already there. Throws when the starters bundle is missing (`StarterPlaybooksError`).
  func starterOptions(for project: ProjectContext) async throws -> [PlaybookStarterOption]

  /// Writes the chosen starters' folders and returns the ones added. A folder that is already there
  /// is skipped, never overwritten. Added playbooks start Off (D11).
  func addStarters(_ ids: [String], to project: ProjectContext) async throws -> [URL]

  // MARK: Own copies (Worktrees sheet, Git panel) — PB3 fills and calls (PB3 #7)

  /// Every copy a playbook run holds (running, locked) or kept (a fence breach, a failed removal),
  /// from EVERY run record in the data folder, not only the recent projects': otherwise a clean kept
  /// copy of a project dropped from recents would read as a removable lost copy. The Worktrees sheet
  /// and the Git panel treat each as recorded, never as lost (`PlaybookCopy` says how). Throws when
  /// the run records can't be read: the sheet then treats its recorded copies as `.unreadable`, as it
  /// does for unreadable saved sessions.
  func worktreeCopies() async throws -> [PlaybookCopy]

  /// Why this Corc can't mark a playbook's copy removed now (another Corc runs the
  /// playbooks, it is quitting, the lock fails); nil when it can. The Worktrees sheet asks BEFORE it
  /// removes a playbook's copy; removed first and then refused, the run would say it kept a copy that
  /// is gone (review L7).
  func copyRemovalBlocker() async -> PlaybookCopyRemovalBlocker?

  /// The Worktrees sheet removed the kept copy at `path`: marks its run record, so the run no longer
  /// lists a kept copy.
  func markCopyRemoved(at path: String) async throws

  // MARK: Notification click (O2)

  /// The run a playbook notification names: PB3's `PlaybookNotifier` writes it into the request
  /// identifier. nil when the identifier names none. PB3 fills; `PlaybookNotificationRoute` calls it.
  func run(forNotificationID id: String) -> PlaybookRunRef?

  /// The run the Playbooks window should show next, set by a notification click until the window
  /// shows it and clears it. PB3 stores it; PB4's route sets it and PB4's window reads it.
  var runToReveal: PlaybookRunRef? { get }

  /// Sets `runToReveal`; nil clears it.
  func reveal(_ run: PlaybookRunRef?)
}

// MARK: - The list

/// Everything the Playbooks window lists (plan §3.11) and the toolbar dot reads.
struct PlaybookLibrary: Equatable, Sendable {
  /// One group per recent project whose folder is there, in recents order (the window puts the open
  /// project first).
  let projects: [PlaybookProjectGroup]
  /// Pause All Schedules is on: no scheduled run starts; Run Now still works.
  let isPauseAll: Bool
  /// Another copy of Corc holds the scheduler lock (A7), so this one schedules nothing: the window says
  /// "Schedules are run by another copy of Corc.".
  let isSchedulerElsewhere: Bool
  /// Usage is on. When it is off every scheduled run skips (D8), and Turn On warns.
  let isUsageOn: Bool
  /// Why `state.json` can't be read (A15): nothing runs until Move Aside and Start Fresh. nil when
  /// it reads.
  let unreadableState: String?
  /// The toolbar dot: a run with unread new or reopened findings, a fence breach, or a self-paused
  /// playbook (D2, §3.11).
  let hasUnread: Bool
  /// An unread run, not only a self-paused playbook (`PlaybookLibrarySnapshot.hasUnreadRun`).
  let hasUnreadRun: Bool
  /// The run the toolbar button opens the window at (`PlaybookLibrarySnapshot.toolbarRun`): the newest
  /// unread run of every playbook, across every project; with none, the run that paused the newest
  /// self-paused playbook, so that playbook is selected. nil with neither; the window then shows what
  /// it showed last.
  let toolbarRun: PlaybookRunRef?
  /// When the last library scan ended; nil before the first.
  let lastScanned: Date?

  static let empty = PlaybookLibrary(
    projects: [], isPauseAll: false, isSchedulerElsewhere: false, isUsageOn: false, unreadableState: nil,
    hasUnread: false, hasUnreadRun: false, toolbarRun: nil, lastScanned: nil)
}

/// One recent project's playbooks: a sidebar group.
struct PlaybookProjectGroup: Equatable, Sendable, Identifiable {
  let project: ProjectContext
  /// Why its playbooks can't run or can't be scheduled; nil when they can.
  let limit: PlaybookProjectLimit?
  let playbooks: [PlaybookRow]

  var id: ProjectContext.ID { project.id }
}

/// Why a project's playbooks can't run as usual.
enum PlaybookProjectLimit: Equatable, Sendable {
  /// Not in a Git repository: a run needs its own copy (§3.3 step 5), so none runs.
  case notInGitRepository
  /// A linked worktree of a repository already listed (a `cos/` copy opened as a project): listed
  /// read-only, never scheduled (§3.1). Every control is DISABLED on its rows. A row shows the copy's
  /// own `PLAYBOOK.md`, but a run always uses the main folder's. Its rows share the listed project's
  /// `PlaybookKey`s, so runs and reveals belong to the listed project's playbook.
  case copyOfListedRepository
  /// Its `.commandos/playbooks/` folder couldn't be read, and why.
  case unreadable(String)
  /// A repository Corc can't copy (bare, a submodule), with which kind it is: a run needs its own
  /// copy (§3.3 step 5), so none runs.
  case unsupportedRepository(String)
}

/// One playbook's sidebar row and the facts its detail pane shows.
struct PlaybookRow: Equatable, Sendable, Identifiable {
  /// Which playbook the controls, runs and `state.json` mean. Not unique in the library: a
  /// `.copyOfListedRepository` group's rows share the listed project's keys (a key names the
  /// repository's main worktree). A reveal selects the row whose group has no such limit.
  let key: PlaybookKey
  /// `<project>/.commandos/playbooks/<id>/PLAYBOOK.md`: Edit Playbook and Show in Finder. Unique in the
  /// library (one per recent project and folder), so it is the row's `id`.
  let fileURL: URL
  /// The parsed file (role, target, schedule, account, model); nil when Invalid or Missing.
  let definition: PlaybookDefinition?
  /// Why it is Invalid, with the line (`PlaybookParseError.description`); nil otherwise.
  let problem: String?
  /// Its `state.json` record: mode, failures in a row, the run in flight.
  let record: PlaybookRecord
  /// Running from the moment this Corc's run starts getting ready (`PlaybookRowSnapshot.chip`).
  let chip: PlaybookChip
  /// A run (Run Now or scheduled) waits behind another run (one run at a time, A7).
  let isQueued: Bool
  /// When the run in flight started (the chip's elapsed time); nil when idle.
  let runningSince: Date?
  /// The next slot the scheduler will take; nil when none will (manual, not On, Pause All, another
  /// Corc schedules, a project limit).
  let nextRun: Date?
  /// The latest run, a skipped slot included ("2 new · 5 open"); nil before the first.
  let lastRun: PlaybookRunSummary?

  var id: URL { fileURL }
}

// MARK: - Runs

/// One run of one playbook: what a notification names and the window selects.
struct PlaybookRunRef: Hashable, Sendable {
  let playbook: PlaybookKey
  /// The run's id, as the run store names it.
  let runID: String
}

/// One run in a playbook's history (a skipped slot is one too).
struct PlaybookRunSummary: Equatable, Sendable, Identifiable {
  let run: PlaybookRunRef
  let trigger: RunTrigger
  let startedAt: Date
  /// nil while it runs.
  let endedAt: Date?
  /// How it ended, with the fence flag; nil while it runs.
  let outcome: PlaybookRunOutcome?
  /// The account and model it used; nil when it skipped before choosing.
  let account: Subscription?
  let model: String?
  /// The commit it audited (HEAD, D6); nil when it made no copy.
  let commit: String?
  /// Its report has news (D2) that has not been shown yet.
  let isUnread: Bool
  /// The copy it kept (Show in Git Panel); nil when it kept none.
  let keptCopy: PlaybookCopy?
  /// What its record says the fence check and the copy's removal left: a breach's sentence says only
  /// that (QA pass 4 MED-1).
  let fence: PlaybookFenceFacts

  var id: PlaybookRunRef { run }
}

/// One run's report and findings: the detail pane's selected run.
struct PlaybookRunDetail: Equatable, Sendable {
  let summary: PlaybookRunSummary
  /// `report.md`: Corc's header plus the agent's report, shown read-only (links open only when
  /// `https`). nil when the run wrote none.
  let report: String?
  /// nil unless the run completed: a run that did not complete leaves the ledger unchanged (§3.3).
  let findings: PlaybookRunFindings?
  /// The run's folder in Corc's data folder: Show in Finder.
  let folder: URL
}

/// A completed run's findings in the window's sections (plan §3.7, §3.11). Not `FindingsDiffResult`:
/// that has no public initializer and is not `Codable`, so PB3 could not rebuild it from a saved run.
struct PlaybookRunFindings: Equatable, Sendable {
  let new: [LedgerFinding]
  let reopened: [LedgerFinding]
  let stillOpen: [LedgerFinding]
  let resolved: [LedgerFinding]
  /// Sent in the prompt, not mentioned: still open.
  let notRechecked: [LedgerFinding]
  /// Past the prompt's 100-item cap: still open.
  let notSent: [LedgerFinding]
  /// Plain-language notes about ids the agent misused.
  let warnings: [String]
}

/// What Run Now would use (plan §3.8). Usage never blocks Run Now, so the window shows these numbers
/// before it starts.
struct PlaybookRunNowPreview: Equatable, Sendable {
  /// nil: this Mac has no account the playbook may use.
  let account: Subscription?
  let model: String
  /// The run's time limit, named as Turn On names it (QA pass 5 B8).
  let timeLimitMinutes: Int
  /// The account's usage now; nil when usage is off or has no reading for it.
  let quota: LaunchQuota?
  /// The spend lines this preview shows; Run Now passes it back (review L4).
  let spendLinesHash: String
}

// MARK: - Starters

/// One starter in the Add Starter Playbooks sheet (plan §3.11, §4).
struct PlaybookStarterOption: Equatable, Sendable, Identifiable {
  /// The starter's id, which is also its folder name (`StarterPlaybooks.ids`).
  let id: String
  let name: String
  let role: String
  /// `<project>/.commandos/playbooks/<id>/`: the folder the sheet names before it adds it.
  let folder: URL
  /// The folder is already there, so this starter is not added.
  let isAlreadyThere: Bool
}

// MARK: - Own copies

/// A playbook run's own copy of the repository (plan §3.3 step 5): branch `cos/playbook-<id>` at
/// `<repo>.worktrees/playbook-<id>`, locked while its run is in flight, and kept afterwards only when
/// the run could not remove it. Its run record names it BEFORE `git worktree add` runs, so a copy
/// being made, or one a crash left half made, is never a lost copy. PB3 joins it to what the saved
/// agent sessions record:
/// - the Worktrees sheet adds `recordedCopy` to its `RecordedCopies`, a running copy's `ownerID` to
///   the live agent ids (so its lock blocks removal), and this project's copies' `ownerID`s to the
///   project's agent ids (so the copy counts and lists as the project's). After removing one it calls
///   `markCopyRemoved(at:)`, not the saved sessions' mark;
/// - the Git panel adds `savedCopy` to the saved sessions' copies for its "Showing:" list.
struct PlaybookCopy: Equatable, Sendable {
  let playbook: PlaybookKey
  /// The playbook's name, for the Worktrees sheet's row.
  let playbookName: String
  let runID: String
  /// The id the run locks the copy under (`WorktreeLocker.reason(agentID:)`), which its record names.
  let ownerID: UUID
  /// The project the playbook belongs to (`ProjectContext.id`).
  let projectID: String
  /// The copy's root folder, as `git worktree list` prints it.
  let worktreePath: String
  let branch: String
  /// The commit the branch was made at.
  let baseCommit: String
  /// The project folder's branch when the copy was made; nil on a detached HEAD.
  let baseBranch: String?
  /// The copy's root plus the project's path inside the repository.
  let launchDirectory: String
  /// Its run is in flight, read from the shared `state.json` (`PlaybookRecord.runningRunID`), not
  /// from this process's queue: a run another Corc started counts too.
  let isRunning: Bool
  /// `HeldPlaybookCopy.isInUse`: running, or its run hasn't released the copy yet (being made, in
  /// use). Its owner then counts as a live agent, so the Worktrees sheet never offers it for removal.
  let isInUse: Bool
  /// Why a finished run kept the copy (a fence breach, a failed removal); nil while it runs.
  let keptReason: String?

  var recordedCopy: RecordedCopy {
    RecordedCopy(
      path: worktreePath, branch: branch, baseCommit: baseCommit, baseBranch: baseBranch, agentIDs: [ownerID])
  }

  var savedCopy: SavedCopy {
    SavedCopy(projectID: projectID, branch: branch, worktreePath: worktreePath, launchDirectory: launchDirectory)
  }
}
