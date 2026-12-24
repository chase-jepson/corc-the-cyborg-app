import AgentSignalsCore
import Foundation
import SessionAllocation

/// The limit watch's words (§6). The limit sentences are S4's (`LimitBanner`); the failed-turn hold is
/// AgentSignalsCore's (`InjectionHold`); this file only lays them on the board and in notifications.
/// No text here ever tells the owner to press Enter: on Claude's limit screen Enter can pick a paid
/// option (fold A).
enum LimitWatchText {
  /// The failed-turn hold (I31): its words have one owner, the verdict's hold reason.
  static var lastTurnFailed: String { InjectionHold.turnFailed(error: "").text }

  /// `note`: the pane's own note, after the banner's words.
  static func banner(_ shown: LimitShown, text: LimitTimeText, note: LimitPaneNote? = nil) -> PaneAutomationBanner {
    let response = shown.response
    let sentence = response.banner.text(formatTime: text.time, formatDate: text.date)
    return PaneAutomationBanner(
      source: .limit, text: note.map { "\(sentence) \($0.text)" } ?? sentence, detail: detail(shown, note: note),
      tone: tone(of: response.banner.detail), buttons: response.buttons.map(button))
  }

  /// The limit banner's detail (step 6 A0): the account and window as the banner names them, what happens next,
  /// whom Hand Off moves the session to, the reset the words name, and every note they add — the banner's own, then
  /// the pane's — split between the kind (the ones that ask Chase to act) and the numbers (F2).
  static func detail(_ shown: LimitShown, note: LimitPaneNote?) -> PaneAutomationBannerDetail {
    let banner = shown.response.banner
    let handOffTo = shown.response.buttons.lazy.compactMap { button -> String? in
      guard case .handOffNow(let target) = button else { return nil }
      return target.name
    }.first
    let next = LimitBannerNext(banner.detail)
    let notes = [shown.note, note?.note].compactMap { $0 }
    return PaneAutomationBannerDetail(
      .limit(
        account: banner.subject, window: banner.window, next: next, handOffTo: handOffTo,
        notes: notes.filter(\.isAsk)),
      numbers: PaneAutomationBannerNumbers(reset: banner.detail.reset, notes: notes.filter { !$0.isAsk }))
  }

  static func lastTurnFailedBanner() -> PaneAutomationBanner {
    PaneAutomationBanner(
      source: .limit, text: lastTurnFailed, detail: PaneAutomationBannerDetail(.lastTurnFailed), tone: .warning)
  }

  /// "Claude continued on its own at 3:10 PM." — after Claude's own resume or a turn after the limit.
  static func continuedBanner(subject: String, at date: Date, onItsOwn: Bool, text: LimitTimeText) -> PaneAutomationBanner {
    PaneAutomationBanner(
      source: .limit, text: continued(subject: subject, at: date, onItsOwn: onItsOwn, text: text),
      detail: PaneAutomationBannerDetail(
        .limitContinued(account: subject, onItsOwn: onItsOwn), numbers: PaneAutomationBannerNumbers(at: date)))
  }

  /// The one Codex resume (I14) while its outcome is not known; a recorded one shows "continued", a
  /// refused one says why (review-f4 B7).
  static func typingNote(_ resume: LimitResume) -> String {
    "Typing “\(resume.typedWords)”…"
  }

  static func typedFailedNote(_ failure: LimitContinueFailure, _ resume: LimitResume) -> String {
    let line = resume.typedWords
    switch failure {
    case .notWritten(let reason):
      let next = resume == .goalResume ? "Type “/goal resume” in the pane." : "Continue in the pane."
      return "Corc did not type “\(line)”.\(detail(reason)) \(next)"
    case .returnWithheld(let reason):
      return "Corc stopped before sending Return for “\(line)”.\(detail(reason)) Check the input box for text Corc may have left there."
    case .returnUnconfirmed(let reason):
      return "Corc couldn't confirm whether “\(line)” started a turn.\(detail(reason)) Check the pane and its input box before trying again."
    }
  }

  private static func detail(_ reason: String) -> String {
    let text = reason.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let first = text.first, let last = text.last else { return "" }
    let ending = ".!?".contains(last) ? "" : "."
    return " " + first.uppercased() + text.dropFirst() + ending
  }

  /// A due write the pane can't take yet (CX5).
  static func waitingForPaneNote(_ reason: String, _ resume: LimitResume) -> String {
    "Corc types “\(resume.typedWords)” once this session can take it: \(reason)"
  }

  /// A due "continue" on a screen Corc doesn't recognize (CX5, I3): its own words, never "once this session can take it". Not "by hand" yet:
  /// the screen may come back inside the wait, and Corc would type (N8). The give-up says that.
  static let screenNotCapturedNote = "Corc can't recognize this session's screen yet, so it isn't typing. It keeps checking."

  /// A goal the owner paused (N10): their choice, so it asks nothing.
  static let goalPausedByOwnerNote = "You paused this session's goal, so Corc types nothing here."

  /// The wait for a pane that could take the write ran out (CX5, I1): Corc types nothing more for this reset.
  static func continueGaveUpNote(_ resume: LimitResume) -> String {
    let next = resume == .goalResume ? "Type it by hand." : "Continue by hand."
    return "Corc stopped waiting to type “\(resume.typedWords)”. \(next)"
  }

  /// Keep working decided to hand off, but Corc's failover isn't running to take the move. It starts
  /// with the limit watch, so a running app never shows this: the banner never says "handing off" with
  /// nothing to do it (review-f4 B11).
  static let automaticHandOffUnavailable = "Automatic handoff isn't running, so this session waits."

  // MARK: Notifications

  /// "Claude Personal: 5-hour limit reached" / "claude·personal·opus 2 stopped at 3:05 PM. Claude should
  /// continue on its own at 3:10 PM."
  static func limitHitNotice(
    pane: UUID, paneName: String, hit: UsageLimitHit, response: LimitResponse, text: LimitTimeText
  ) -> LimitNotice {
    let sentence = response.banner.text(formatTime: text.time, formatDate: text.date)
    let headline = "\(response.banner.subject) \(hit.window.label) limit reached. "
    let detail = sentence.hasPrefix(headline) ? String(sentence.dropFirst(headline.count)) : sentence
    return LimitNotice(
      kind: .limitHit, id: noticeID("limit-hit", pane: pane, hit: hit),
      title: "\(accountName(hit.subscription)): \(hit.window.label) limit reached",
      body: "\(paneName) stopped at \(text.time(hit.observedAt)). \(detail)")
  }

  /// "Claude Personal: continued" / "claude·personal·opus 2 continued on its own at 3:10 PM."
  static func continuedNotice(
    pane: UUID, paneName: String, hit: UsageLimitHit, at date: Date, onItsOwn: Bool, text: LimitTimeText
  ) -> LimitNotice {
    LimitNotice(
      kind: .continued, id: noticeID("continued", pane: pane, hit: hit),
      title: "\(accountName(hit.subscription)): continued",
      body: "\(paneName) \(continuedPhrase(at: date, onItsOwn: onItsOwn, text: text))")
  }

  /// "Claude Personal", "Codex Work".
  static func accountName(_ subscription: Subscription) -> String {
    "\(subscription.provider.rawValue.capitalized) \(subscription.workspace.displayName)"
  }

  // MARK: Parts

  private static func continued(subject: String, at date: Date, onItsOwn: Bool, text: LimitTimeText) -> String {
    "\(subject) \(continuedPhrase(at: date, onItsOwn: onItsOwn, text: text))"
  }

  private static func continuedPhrase(at date: Date, onItsOwn: Bool, text: LimitTimeText) -> String {
    onItsOwn ? "continued on its own at \(text.time(date))." : "continued at \(text.time(date))."
  }

  private static func noticeID(_ kind: String, pane: UUID, hit: UsageLimitHit) -> String {
    "commandos.limit.\(kind).\(pane.uuidString).\(Int(hit.observedAt.timeIntervalSince1970))"
  }

  /// The limit screen and the stale path ask the owner to act in the pane; a wait only informs.
  private static func tone(of detail: LimitBannerDetail) -> PaneAutomationBanner.Tone {
    switch detail {
    case .limitScreen, .didNotContinue: .problem
    case .handingOff, .shouldContinue, .resumes, .resets, .resetUnknown, .resetPassed: .warning
    }
  }

  private static func button(_ button: LimitButton) -> AutomationBannerButton {
    switch button {
    case .handOffNow: AutomationBannerButton(button.title, action: .handOffNow)
    case .doNothing: AutomationBannerButton(button.title, action: .dismiss)
    case .turnOnUsage: AutomationBannerButton(button.title, action: .turnOnUsage)
    case .showPane: AutomationBannerButton(button.title, action: .showPane)
    }
  }
}

/// A limit decision as the pane shows it (step 6 A0 F2): the responder's response, and the note its banner's own
/// words end with (`LimitBanner.note`), typed by the path that chose it. The words stay the response's.
struct LimitShown: Sendable, Equatable {
  let response: LimitResponse
  let note: LimitBannerNote?

  init(_ response: LimitResponse, note: LimitBannerNote? = nil) {
    self.response = response
    self.note = note
  }
}

/// What the owner can know about a failed resume write. Neither uncertain case claims a full
/// draft remains or a turn ran; this value never changes the spent schedule or breaker.
public enum LimitContinueFailure: Sendable, Equatable {
  case notWritten(String)
  case returnWithheld(String)
  case returnUnconfirmed(String)

  init?(_ outcome: AutomationWriteOutcome) {
    switch outcome {
    case .recorded: return nil
    case .notWritten(let reason): self = .notWritten(reason)
    case .uncertain(let reason, let enterSent, _):
      self = enterSent ? .returnUnconfirmed(reason) : .returnWithheld(reason)
    }
  }
}

/// The limit watch's own note after the banner's words: the one Codex resume (I14).
enum LimitPaneNote: Sendable, Equatable {
  case typingContinue(LimitResume)
  case typedContinueFailed(LimitContinueFailure, resume: LimitResume = .continueLine)
  case waitingForPane(why: String, resume: LimitResume = .continueLine)
  case screenNotCaptured
  case goalPausedByOwner
  case continueGaveUp(LimitResume)

  init(_ hold: LimitContinueHold, typing resume: LimitResume) {
    switch hold {
    case .pane(let why): self = .waitingForPane(why: why, resume: resume)
    case .screenNotCaptured: self = .screenNotCaptured
    case .goalPausedByOwner: self = .goalPausedByOwner
    }
  }

  /// A note about the wait itself: it goes when the wait does.
  var isAboutTheWait: Bool {
    switch self {
    case .waitingForPane, .screenNotCaptured, .goalPausedByOwner: true
    case .typingContinue, .typedContinueFailed, .continueGaveUp: false
    }
  }

  var text: String {
    switch self {
    case .typingContinue(let resume): LimitWatchText.typingNote(resume)
    case .typedContinueFailed(let failure, let resume): LimitWatchText.typedFailedNote(failure, resume)
    case .waitingForPane(let why, let resume): LimitWatchText.waitingForPaneNote(why, resume)
    case .screenNotCaptured: LimitWatchText.screenNotCapturedNote
    case .goalPausedByOwner: LimitWatchText.goalPausedByOwnerNote
    case .continueGaveUp(let resume): LimitWatchText.continueGaveUpNote(resume)
    }
  }

  /// The note as the banner's detail carries it.
  var note: LimitBannerNote {
    switch self {
    case .typingContinue(let resume): .typingContinue(resume)
    case .typedContinueFailed(let failure, let resume): .typedContinueFailed(failure, resume: resume)
    case .waitingForPane(let why, let resume): .waitingForPane(why: why, resume: resume)
    case .screenNotCaptured: .screenNotCaptured
    case .goalPausedByOwner: .goalPausedByOwner
    case .continueGaveUp(let resume): .continueGaveUp(resume)
    }
  }
}
