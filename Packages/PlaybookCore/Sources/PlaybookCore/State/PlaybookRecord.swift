import Foundation

/// Why a playbook is paused (D9).
public enum PauseReason: String, Codable, Sendable {
  case byOwner
  /// Paused itself after `PlaybookTunables.failuresBeforePause` failed runs in a row.
  case failures
  /// Paused itself after a run broke the fence.
  case fenceBreach
  /// Paused itself after a run whose model the CLI does not know (R18, 2026-10-02).
  case modelNotFound
}

/// Whether a playbook runs on its schedule. Kept in Corc's state, never in the repo: turning a
/// schedule on must not dirty the repo, and an agent cannot turn one on by editing a file (§3.1).
public enum PlaybookMode: Codable, Equatable, Sendable {
  /// Every new playbook starts here, whoever added the file (D11).
  case off
  case on
  case paused(PauseReason)
  /// Its spend lines changed since Turn On (D9); approving puts back the mode it replaced (R20).
  case needsReview
}

/// What the library scan found in a playbook's folder.
public enum PlaybookScan: Equatable, Sendable {
  case valid(spendLinesHash: String)
  case invalid
  case missing
}

/// One playbook's state in `state.json` (plan §3.1). Every change returns a new record.
public struct PlaybookRecord: Codable, Equatable, Sendable {
  public let mode: PlaybookMode
  /// The spend-lines hash Turn On (or approve) accepted; nil while Off.
  public let approvedSpendHash: String?
  /// The last slot used, run or skipped, or when it was turned on (A8). nil while Off.
  public let watermark: Date?
  public let failuresInARow: Int
  /// The folder is gone (the row shows Missing). The mode is kept for when it comes back.
  public let isMissing: Bool
  /// The file is Invalid (the row shows Invalid). The mode is kept for when it is fixed.
  public let isInvalid: Bool
  /// The run in flight, written before anything spends (§3.3 step 4); nil when idle.
  public let runningRunID: String?
  /// The local day (`PlaybookScheduleClock.dayKey`) of `scheduledRunsOnDay`.
  public let scheduledRunDay: String?
  public let scheduledRunsOnDay: Int
  /// The pause a Needs review replaced (review L1): the window and the Approve confirm still say it,
  /// and a self-pause still lights the toolbar dot. nil unless the mode is Needs review.
  public let pausedBeforeReview: PauseReason?
  /// The approved spend lines as the file wrote them (`PlaybookDefinition.unresolvedSpendLinesHash`):
  /// Needs review says "its file did not change" only while the file still matches (re-review
  /// MED-A). nil when approved by a build before this field, or while Off.
  public let approvedUnresolvedSpendHash: String?
  /// The model name the CLI refused, for a pause a model not found made (R18): the newest refusal
  /// since then, so the pause note can tell a fixed name from the refused one whatever runs came
  /// after (review nit, 2026-10-02). nil in any other mode, and in records from before this field.
  public let refusedModel: String?

  public init(
    mode: PlaybookMode, approvedSpendHash: String? = nil, watermark: Date? = nil, failuresInARow: Int = 0,
    isMissing: Bool = false, isInvalid: Bool = false, runningRunID: String? = nil, scheduledRunDay: String? = nil,
    scheduledRunsOnDay: Int = 0, pausedBeforeReview: PauseReason? = nil, approvedUnresolvedSpendHash: String? = nil,
    refusedModel: String? = nil
  ) {
    self.mode = mode
    self.approvedSpendHash = approvedSpendHash
    self.watermark = watermark
    self.failuresInARow = failuresInARow
    self.isMissing = isMissing
    self.isInvalid = isInvalid
    self.runningRunID = runningRunID
    self.scheduledRunDay = scheduledRunDay
    self.scheduledRunsOnDay = scheduledRunsOnDay
    self.pausedBeforeReview = mode == .needsReview ? pausedBeforeReview : nil
    self.approvedUnresolvedSpendHash = approvedUnresolvedSpendHash
    let isModelPause = mode == .paused(.modelNotFound) || self.pausedBeforeReview == .modelNotFound
    self.refusedModel = isModelPause ? refusedModel : nil
  }

  private enum CodingKeys: String, CodingKey {
    case mode, approvedSpendHash, watermark, failuresInARow, isMissing, isInvalid, runningRunID, scheduledRunDay
    case scheduledRunsOnDay, pausedBeforeReview, approvedUnresolvedSpendHash, refusedModel
  }

  /// Reads a record, including one written before `isInvalid`, `pausedBeforeReview`,
  /// `approvedUnresolvedSpendHash` or `refusedModel` existed (read as not invalid, no kept pause, no
  /// written-form hash, no refused name).
  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      mode: try container.decode(PlaybookMode.self, forKey: .mode),
      approvedSpendHash: try container.decodeIfPresent(String.self, forKey: .approvedSpendHash),
      watermark: try container.decodeIfPresent(Date.self, forKey: .watermark),
      failuresInARow: try container.decode(Int.self, forKey: .failuresInARow),
      isMissing: try container.decode(Bool.self, forKey: .isMissing),
      isInvalid: try container.decodeIfPresent(Bool.self, forKey: .isInvalid) ?? false,
      runningRunID: try container.decodeIfPresent(String.self, forKey: .runningRunID),
      scheduledRunDay: try container.decodeIfPresent(String.self, forKey: .scheduledRunDay),
      scheduledRunsOnDay: try container.decode(Int.self, forKey: .scheduledRunsOnDay),
      pausedBeforeReview: try container.decodeIfPresent(PauseReason.self, forKey: .pausedBeforeReview),
      approvedUnresolvedSpendHash: try container.decodeIfPresent(String.self, forKey: .approvedUnresolvedSpendHash),
      refusedModel: try container.decodeIfPresent(String.self, forKey: .refusedModel))
  }

  /// A playbook the scan sees for the first time: Off (D11).
  public static let discovered = PlaybookRecord(mode: .off)

  // MARK: Controls

  /// Turn On: approves the current spend lines (`spendHash` resolved, `unresolvedSpendHash` as the
  /// file wrote them); the watermark is now, so no past slot runs at once.
  public func turningOn(now: Date, spendHash: String, unresolvedSpendHash: String? = nil) -> PlaybookRecord {
    changing(
      mode: .on, approvedSpendHash: .some(spendHash), watermark: .some(now), failuresInARow: 0,
      approvedUnresolvedSpendHash: .some(unresolvedSpendHash))
  }

  public func turningOff() -> PlaybookRecord {
    changing(
      mode: .off, approvedSpendHash: .some(nil), watermark: .some(nil), failuresInARow: 0,
      approvedUnresolvedSpendHash: .some(nil))
  }

  /// Pause: only an On playbook.
  public func pausing() -> PlaybookRecord {
    mode == .on ? changing(mode: .paused(.byOwner)) : self
  }

  /// Resume a paused playbook, whatever paused it: failures start over, the watermark is now.
  public func resuming(now: Date) -> PlaybookRecord {
    guard case .paused = mode else { return self }
    return changing(mode: .on, watermark: .some(now), failuresInARow: 0)
  }

  /// Approve a Needs-review playbook's new spend lines. One that was On is back On, watermark now. One
  /// that was paused stays paused for the same reason: approving clears only the review (Chase's
  /// ruling R20, 2026-10-02), and Resume still sets the watermark when it turns it on.
  public func approving(now: Date, spendHash: String, unresolvedSpendHash: String? = nil) -> PlaybookRecord {
    guard mode == .needsReview else { return self }
    if let pause = pausedBeforeReview {
      return changing(
        mode: .paused(pause), approvedSpendHash: .some(spendHash), approvedUnresolvedSpendHash: .some(unresolvedSpendHash))
    }
    return changing(
      mode: .on, approvedSpendHash: .some(spendHash), watermark: .some(now), failuresInARow: 0,
      approvedUnresolvedSpendHash: .some(unresolvedSpendHash))
  }

  // MARK: Scheduler

  /// Record a slot as used (run or skipped), a missed slot, or a clock-error reset (A8).
  public func settingWatermark(to date: Date) -> PlaybookRecord {
    changing(watermark: .some(date))
  }

  /// What the library scan saw. Gone → Missing; an unparsable file → Invalid; the mode is kept for
  /// both. Back from Missing or Invalid → the watermark is now, so the slots that passed meanwhile
  /// do not run at once (fixing a typo never runs a past slot). Spend lines changed on an On or Paused
  /// playbook → Needs review (D9).
  public func scanned(_ scan: PlaybookScan, now: Date) -> PlaybookRecord {
    switch scan {
    case .missing: return changing(isMissing: true)
    case .invalid: return changing(isMissing: false, isInvalid: true)
    case .valid(let hash):
      let isBack = (isMissing || isInvalid) && watermark != nil
      let back = changing(watermark: isBack ? .some(now) : nil, isMissing: false, isInvalid: false)
      guard back.isApprovalNeeded, back.approvedSpendHash != hash else { return back }
      return back.changing(mode: .needsReview, pausedBeforeReview: .some(back.pauseReason))
    }
  }

  /// A run takes its slot: marked running before anything spends. A scheduled run counts toward the
  /// day's caps (D8).
  public func startingRun(id: String, trigger: RunTrigger, dayKey: String) -> PlaybookRecord {
    guard trigger == .scheduled else { return changing(runningRunID: .some(id)) }
    let count = scheduledRuns(onDay: dayKey) + 1
    return changing(runningRunID: .some(id), scheduledRunDay: .some(dayKey), scheduledRunsOnDay: count)
  }

  /// A run ended. Failures in a row count per D9. A fence breach pauses an On, Paused or Needs-review
  /// playbook, so the breach shows; a model not found (R18) and the failure limit pause an On one. An
  /// Off playbook keeps its mode: it runs only by Run Now, and Resume must never turn on what Chase
  /// never did. A model not found keeps the refused name while a model not found holds the pause.
  public func finishingRun(_ outcome: PlaybookRunOutcome) -> PlaybookRecord {
    let failures = outcome.result.countsAsFailure ? failuresInARow + 1 : (outcome.result.resetsFailures ? 0 : failuresInARow)
    let idle = changing(failuresInARow: failures, runningRunID: .some(nil))
    if outcome.isFenceBreach, mode != .off { return idle.changing(mode: .paused(.fenceBreach)) }
    if case .modelNotFound(let model) = outcome.result {
      // The initializer drops the name in any mode but a model-not-found pause.
      return idle.changing(mode: mode == .on ? .paused(.modelNotFound) : nil, refusedModel: .some(model))
    }
    guard mode == .on else { return idle }
    if failures >= PlaybookTunables.failuresBeforePause { return idle.changing(mode: .paused(.failures)) }
    return idle
  }

  /// A scheduled run takes its slot in one change (plan §3.3 step 4): the watermark moves to the slot
  /// and the run is marked in the same `state.json` write, so a crash in between never re-runs it.
  public func takingSlot(_ slot: Date, runID: String, dayKey: String) -> PlaybookRecord {
    settingWatermark(to: slot).startingRun(id: runID, trigger: .scheduled, dayKey: dayKey)
  }

  public func scheduledRuns(onDay dayKey: String) -> Int {
    scheduledRunDay == dayKey ? scheduledRunsOnDay : 0
  }

  /// Corc paused it.
  public var isSelfPaused: Bool {
    guard let reason = pauseReason else { return false }
    return reason != .byOwner
  }

  /// Why Corc paused it, also when a Needs review has replaced that pause since (review L1): the
  /// toolbar dot and the button's target. nil when it is not self-paused.
  public var selfPauseReason: PauseReason? {
    let reason = mode == .needsReview ? pausedBeforeReview : pauseReason
    return reason == .byOwner ? nil : reason
  }

  private var pauseReason: PauseReason? {
    if case .paused(let reason) = mode { return reason }
    return nil
  }

  /// Modes whose spend lines were approved and must stay the same.
  private var isApprovalNeeded: Bool {
    switch mode {
    case .on, .paused: true
    case .off, .needsReview: false
    }
  }

  /// A copy with some fields changed. A double optional sets an optional field, nil included.
  private func changing(
    mode: PlaybookMode? = nil, approvedSpendHash: String?? = nil, watermark: Date?? = nil, failuresInARow: Int? = nil,
    isMissing: Bool? = nil, isInvalid: Bool? = nil, runningRunID: String?? = nil, scheduledRunDay: String?? = nil,
    scheduledRunsOnDay: Int? = nil, pausedBeforeReview: PauseReason?? = nil, approvedUnresolvedSpendHash: String?? = nil,
    refusedModel: String?? = nil
  ) -> PlaybookRecord {
    PlaybookRecord(
      mode: mode ?? self.mode,
      approvedSpendHash: approvedSpendHash ?? self.approvedSpendHash,
      watermark: watermark ?? self.watermark,
      failuresInARow: failuresInARow ?? self.failuresInARow,
      isMissing: isMissing ?? self.isMissing,
      isInvalid: isInvalid ?? self.isInvalid,
      runningRunID: runningRunID ?? self.runningRunID,
      scheduledRunDay: scheduledRunDay ?? self.scheduledRunDay,
      scheduledRunsOnDay: scheduledRunsOnDay ?? self.scheduledRunsOnDay,
      // The initializer drops it once the mode is no longer Needs review.
      pausedBeforeReview: pausedBeforeReview ?? self.pausedBeforeReview,
      approvedUnresolvedSpendHash: approvedUnresolvedSpendHash ?? self.approvedUnresolvedSpendHash,
      // The initializer drops it once no model-not-found pause holds the playbook.
      refusedModel: refusedModel ?? self.refusedModel)
  }
}

extension PlaybookRunResult {
  /// Only a completed run starts the failure count over.
  var resetsFailures: Bool {
    if case .completed = self { return true }
    return false
  }
}
