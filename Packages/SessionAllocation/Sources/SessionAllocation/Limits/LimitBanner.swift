import Foundation

/// A reset as a banner shows it: a time, or a date when the reset is 12 hours or more after the hit
/// (a weekly reset can be days away — plan §6, gate advisory 15). Decided here, so every banner and
/// notification about one hit agrees.
public struct LimitResetTime: Sendable, Equatable {
  public let date: Date
  public let showsDate: Bool

  public init(_ date: Date, after hitAt: Date) {
    self.date = date
    showsDate = date.timeIntervalSince(hitAt) >= Self.dateAfter
  }

  /// "at 3:10 PM", or the date as the caller formats it: "Mon Oct 12, 9:00 AM".
  public func text(formatTime: (Date) -> String, formatDate: (Date) -> String) -> String {
    showsDate ? formatDate(date) : "at \(formatTime(date))"
  }

  static let dateAfter: TimeInterval = 12 * 60 * 60
}

/// What a limit banner says after the account and window (plan §6). No banner ever tells the owner to
/// press Enter: on Claude's limit screen Enter can pick a paid option (fold A).
public enum LimitBannerDetail: Sendable, Equatable {
  case handingOff(to: String, model: String)
  /// Claude's own auto-continue should resume it (A2). "Should": the setting is unconfirmed until it
  /// fires.
  case shouldContinue(LimitResetTime)
  /// Claude's auto-continue is known off or not offered: it waits at its limit screen.
  case limitScreen
  /// The stale path: Claude did not continue on its own.
  case didNotContinue
  /// Corc types "continue" after the reset (Codex, after C0b).
  case resumes(LimitResetTime)
  /// Banner only: the owner resumes.
  case resets(LimitResetTime)
  /// The CLI gave no reset time. Banner only.
  case resetUnknown
  /// The reset's time has passed, and the session still waits, so the words don't read as still to come (Codex: CX5, I5).
  case resetPassed(LimitResetTime)
}

/// A pane's limit banner (plan §6). Times are formatted by the caller.
public struct LimitBanner: Sendable, Equatable {
  /// The blocked account: "Claude", or "Claude Work" when this Mac has two Claude accounts.
  public let subject: String
  public let window: UsageLimitWindow
  public let detail: LimitBannerDetail
  /// A last sentence: why no handoff happened.
  public let note: String?

  public init(subject: String, window: UsageLimitWindow, detail: LimitBannerDetail, note: String? = nil) {
    self.subject = subject
    self.window = window
    self.detail = detail
    self.note = note
  }

  /// "Claude 5-hour limit reached. Claude should continue on its own at 3:10 PM.",
  /// "Claude is waiting at its limit screen — choose in the pane.",
  /// "Codex weekly limit reached. Resets Mon Oct 12, 9:00 AM."
  public func text(formatTime: (Date) -> String, formatDate: (Date) -> String) -> String {
    let headline = "\(subject) \(window.label) limit reached"
    func when(_ reset: LimitResetTime) -> String { reset.text(formatTime: formatTime, formatDate: formatDate) }
    let sentence: String
    switch detail {
    case .handingOff(let target, let model): sentence = "\(headline) — handing off to \(target) (\(model))."
    case .shouldContinue(let reset): sentence = "\(headline). \(subject) should continue on its own \(when(reset))."
    case .limitScreen: sentence = "\(subject) is waiting at its limit screen — choose in the pane."
    case .didNotContinue: sentence = "\(subject) didn't continue on its own — check the pane and choose there."
    case .resumes(let reset): sentence = "\(headline). Resumes \(when(reset))."
    case .resets(let reset): sentence = "\(headline). Resets \(when(reset))."
    case .resetUnknown: sentence = "\(headline). Resets: unknown."
    case .resetPassed(let reset): sentence = "\(headline). It was due to reset \(when(reset))."
    }
    return note.map { "\(sentence) \($0)" } ?? sentence
  }
}

/// A button on a limit banner (plan §6).
public enum LimitButton: Sendable, Equatable {
  /// Move the session to this target now (after the confirm that says what goes to the other vendor).
  case handOffNow(FailoverTarget)
  /// Ask me.
  case doNothing
  /// Shown where Hand Off would be while usage is off (P3-Q5). Corc never turns usage on by itself.
  case turnOnUsage
  /// The stale path: focuses the pane, nothing else. Corc types nothing.
  case showPane

  public var title: String {
    switch self {
    case .handOffNow(let target): "Hand Off to \(target.name) Now"
    case .doNothing: "Do Nothing"
    case .turnOnUsage: "Turn On Usage"
    case .showPane: "Show Pane"
    }
  }
}
