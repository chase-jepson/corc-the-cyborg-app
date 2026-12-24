import Foundation

/// Drives the director for the panel (plan §4.6, §4.7; CT-200): the sleep and wake rules, the tick timing and the
/// owner-activity input. It owns no timer and no web view: the panel's service feeds it the app's events, applies the
/// commands it returns through `apply`, and asks `fireDelay()` when to call `tick()` next.
///
/// The rules, over the REAL director (`CorcAvatarConductorTests`):
/// - While an ask waits (`asksWaiting(n > 0)`) Corc never sleeps: each tick sends `.ownerActive` (resets the
///   10-minute clock) and `.wake` (a no-op unless he sleeps).
/// - A `newAsk()` or `paneHeld()` sends `.wake` first, whatever the count (a no-op unless he sleeps). While the wake
///   plays, the cue's own input waits for `.animationEnded("settle")`: the director's `begin` cuts the playing
///   one-shot and clears its queue, so the cue in the same turn would cut the wake.
/// - The greeting wave (`pageReady`) holds a cue the same way, until `.animationEnded("wave")`.
/// - Anything else the director starts (or a stop) ends the hold: the wake was cut, and a held cue plays at the next
///   tick.
/// - Two cues held at once play one: `paneHeld` (surprised) over `newAsk` (notification).
@MainActor
public final class CorcAvatarConductor {
  /// If the page never reports the end of the wake (each of its one-shots has a 10 s watchdog in the director) or of
  /// the wave, a held cue plays after this long anyway.
  public static let holdLimit: TimeInterval = 20
  /// The timer fires at least this often (plan: "min(1 s, nextDeadline)").
  public static let tickInterval: TimeInterval = 1
  /// The shortest wait the timer is given, so a deadline that has just passed fires at once without spinning.
  static let minimumDelay: TimeInterval = 0.01

  private let director: CorcDirector
  private let clock: () -> TimeInterval
  private let apply: ([CorcCommand]) -> Void
  private let didChange: () -> Void

  private var waiting = 0
  /// The one-shot whose end releases the held cues: "settle" while Corc wakes, "wave" while he greets.
  private var holdUntilEnd: String?
  private var holdStartedAt: TimeInterval = 0
  private var heldCues: [CorcInput] = []

  /// - Parameters:
  ///   - apply: runs the director's commands on the web host. Called only with a non-empty list.
  ///   - didChange: called after every input and tick, so the timer can read `fireDelay()` again.
  public init(
    director: CorcDirector, clock: @escaping () -> TimeInterval, apply: @escaping ([CorcCommand]) -> Void,
    didChange: @escaping () -> Void = {}
  ) {
    self.director = director
    self.clock = clock
    self.apply = apply
    self.didChange = didChange
  }

  /// True while the wake (arm stretch, settle) or the greeting wave plays: a cue waits for its end.
  public var isHoldingCues: Bool { holdUntilEnd != nil }
  public var heldCueCount: Int { heldCues.count }

  // MARK: - Inputs

  /// Any director input that has no rule of its own (click, field engagement, answers, visibility, motion).
  public func send(_ input: CorcInput) {
    dispatch(input)
    didChange()
  }

  /// A key press in any app window (CT-200(b)).
  public func paneActivity() {
    dispatch(.ownerActive)
    didChange()
  }

  /// The number of asks that wait for the owner.
  public func asksWaiting(_ count: Int) {
    waiting = max(count, 0)
    if waiting > 0 { dispatch(.wake) }
    didChange()
  }

  /// The page is ready: Corc waves (`.appOpened`). Asks that already wait (they came while the page loaded) get the
  /// new-ask cue once, after the wave.
  public func pageReady(asksWaiting count: Int) {
    waiting = max(count, 0)
    dispatch(.appOpened)
    if waiting > 0 { playOrHold(.newAsk) }
    didChange()
  }

  /// A new ask appeared (`.newAsk`), held until the wake ends when Corc sleeps.
  public func newAsk() { cue(.newAsk) }

  /// A pane was held, or a limit hit (`.paneHeld`), held until the wake ends when Corc sleeps.
  public func paneHeld() { cue(.paneHeld) }

  /// The timer fired: the director's tick, the sleep guard, and a held cue whose wake has ended.
  public func tick() {
    if waiting > 0 {
      dispatch(.ownerActive)
      dispatch(.wake)
    }
    if holdUntilEnd != nil, clock() - holdStartedAt >= Self.holdLimit { holdUntilEnd = nil }
    dispatch(.tick)
    playHeldCue()
    didChange()
  }

  /// How long the timer waits before the next `tick()`: one second at most, sooner at the director's own deadline.
  public func fireDelay() -> TimeInterval {
    guard let deadline = director.nextDeadline else { return Self.tickInterval }
    return min(Self.tickInterval, max(deadline - clock(), Self.minimumDelay))
  }

  // MARK: - Rules

  private func cue(_ input: CorcInput) {
    dispatch(.wake)
    playOrHold(input)
    didChange()
  }

  private func playOrHold(_ input: CorcInput) {
    if holdUntilEnd != nil {
      if !heldCues.contains(input) { heldCues.append(input) }
    } else {
      dispatch(input)
    }
  }

  private func dispatch(_ input: CorcInput) {
    var endsHold = false
    if case .animationEnded(let name) = input { endsHold = name == holdUntilEnd }
    let commands = director.send(input)
    if !commands.isEmpty { apply(commands) }
    if endsHold { holdUntilEnd = nil }
    for command in commands { noteHold(command) }
    // After the settle a click's listening may start; the held cue still plays now.
    if endsHold { playHeldCue() }
  }

  /// The wake and the wave start a hold; anything else the director starts, or a stop, cuts it.
  private func noteHold(_ command: CorcCommand) {
    switch command {
    case .play("arm-stretch"): hold(until: "settle")
    case .play("wave"): hold(until: "wave")
    case .play("settle"), .pause, .resume: break
    case .play, .stop, .showStill: holdUntilEnd = nil
    }
  }

  private func hold(until name: String) {
    holdUntilEnd = name
    holdStartedAt = clock()
  }

  private func playHeldCue() {
    guard holdUntilEnd == nil, !heldCues.isEmpty else { return }
    let cue = heldCues.contains(.paneHeld) ? CorcInput.paneHeld : heldCues[0]
    heldCues = []
    dispatch(cue)
  }
}
