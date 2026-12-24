import Foundation

/// One look at a Claude pane's input box (`ScreenEcho.before`), and when it began (lane-rsafe). A look that
/// found the box empty — one row between Claude's rules, its plain prompt mark, the caret right after it — is
/// what the rotation's handoff request may stand on where only a turn could clear a hold before
/// (`AgentInputStateMachine.injectionVerdict`, `unsentInput(now:seen:)`). The time is taken BEFORE the screen
/// is read, on the clock the keystroke tap stamps keys with: a key stamped `DraftTracker.boxSettleSeconds`
/// before it had long been drawn when the screen was read.
public struct ClaudeBoxLook: Sendable, Equatable {
  public let box: ScreenEcho.Before
  /// When the look began, before the screen was read: never later than what the look shows.
  public let at: Date

  public init(box: ScreenEcho.Before, at: Date) {
    self.box = box
    self.at = at
  }

  /// The look at `screen` that began at `time`. A pane with no view shows no box.
  public init(on screen: PaneScreen?, at time: Date) {
    self.init(box: screen.map(ScreenEcho.before(on:)) ?? .notSeen, at: time)
  }

  /// A Codex pane's look (CX7, "same rule"): empty only on a positive read of its idle main box, so a trust dialog, a picker, an update
  /// dialog and any other screen never answer a hold. Rule 2 is the trust guard there: an Enter at that dialog trusts the folder.
  public init(codexOn screen: PaneScreen?, hasHadSubAgent: Bool, threadName: String?, isEverySubAgentV2: Bool = false, at time: Date) {
    let isIdle = CodexScreenReader.showsIdleMainBox(screen, hasHadSubAgent: hasHadSubAgent, threadName: threadName, isEverySubAgentV2: isEverySubAgentV2)
    self.init(box: isIdle ? .empty : .notSeen, at: time)
  }

  /// The same, with what the pane knows of its thread: the one way the App and the monitor look (#89).
  public init(codexOn screen: PaneScreen?, thread: CodexThreadWatch, at time: Date) {
    self.init(box: CodexScreenReader.showsIdleMainBox(screen, thread: thread) ? .empty : .notSeen, at: time)
  }
}
