import Foundation

/// What happens in the app that Corc reacts to. The host sends these; the director answers with commands.
public enum CorcInput: Equatable, Sendable {
  case appOpened
  /// The user clicked Corc or started typing.
  case userEngaged
  case userDisengaged
  case helpSearching(Bool)
  case modelWaitStarted
  case answerAppeared(wordCount: Int)
  case cannotAnswer
  case newAsk
  case askAnswered
  case rotationFinished
  /// A pane stopped on a changed contract (A7) or the breaker (A6), or the usage limit hit.
  case paneHeld
  /// Hover or click on Corc while it sleeps.
  case wake
  /// The owner is active somewhere else in the app. It resets the 10-minute sleep clock and plays nothing (not
  /// `listening`), and it does not wake a sleeping Corc. The app sends none today: whether an open ask or typing in
  /// a pane counts is Chase's open question, and U1 wires his answer to this input.
  case ownerActive
  /// The web page reported that a one-shot finished (the bridge's `ended` event).
  case animationEnded(String)
  /// False when Reduce Motion is on or Animate Corc is off: stills and blinks only.
  case motionAllowed(Bool)
  /// False when the panel is hidden or occluded, the main window is minimized with floating off, or the screen is locked.
  case visible(Bool)
  case tick
}

/// What the web host does. Playback mode is always `reset`, so a one-shot returns to the still pose by itself.
public enum CorcCommand: Equatable, Sendable {
  case play(String)
  /// Back to the exact still pose.
  case stop
  case pause
  case resume
  /// The animation is missing or disabled in the snapshot: show the still pose and log `reason`. Never a throw.
  case showStill(reason: String)
}

/// Chase's state-to-animation mapping (step 6 plan §4.6) as a state machine with an injected clock.
/// It owns no timer: the host sends `.tick` about once a second, and also at `nextDeadline` when that comes sooner.
public final class CorcDirector {
  public struct Timing: Sendable {
    public var blinkInterval: TimeInterval = 5
    public var idleInterval: TimeInterval = 30
    public var flourishInterval: TimeInterval = 60
    /// The first inflate-throat after a start or a wake. Off the idle's 30 s beat, so the two never pair up.
    public var flourishFirstDelay: TimeInterval = 45
    /// Inflate-throat never starts this close to an idle's start or end; it is skipped to the next rest gap.
    public var flourishIdleClearance: TimeInterval = 5
    public var inactivityBeforeSleep: TimeInterval = 10 * 60
    public var sleepLoopSeconds: TimeInterval = 30
    public var talkingSecondsPerWord: TimeInterval = 0.04
    public var talkingRange: ClosedRange<TimeInterval> = 1...4
    /// One cycle of the continuous animations that the mapping stops after one pass (the design's durations).
    public var idleCycle: TimeInterval = 6.4
    public var confusedCycle: TimeInterval = 3.6
    /// If the page never reports a one-shot's end, move on after this long (the longest one-shot is 3.4 s).
    public var oneShotWatchdog: TimeInterval = 10
    public init() {}
  }

  /// Every animation name the mapping can play. The mapping test checks each one against the manifest.
  public static let usedAnimationNames: Set<String> = [
    "wave", "blink", "idle", "inflate-throat", "listening", "reading-lens", "thinking", "talking", "confused",
    "notification", "happy", "tiny-hop", "surprised", "yawn", "sleep", "arm-stretch", "settle",
  ]

  private enum Base { case rest, listening, readingLens, thinking, asleep }

  private struct Playing {
    let name: String
    let isOneShot: Bool
    var startedAt: TimeInterval
    var endsAt: TimeInterval?
  }

  private let timing: Timing
  private let clock: () -> TimeInterval
  private let catalog: [String: CorcRuntime.Animation]

  private var base = Base.rest
  private var current: Playing?
  private var queue: [String] = []
  private var motionAllowed = true
  private var isVisible = true
  private var hiddenAt: TimeInterval = 0
  private var changedWhileHidden = false
  private var sleepPaused = false
  private var lastActivity: TimeInterval
  private var nextBlinkAt: TimeInterval
  private var nextIdleAt: TimeInterval
  private var nextFlourishAt: TimeInterval

  public init(animations: [CorcRuntime.Animation], timing: Timing = Timing(), clock: @escaping () -> TimeInterval) {
    self.timing = timing
    self.clock = clock
    catalog = Dictionary(animations.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
    let now = clock()
    lastActivity = now
    nextBlinkAt = now + timing.blinkInterval
    nextIdleAt = now + timing.idleInterval
    nextFlourishAt = now + timing.flourishFirstDelay
  }

  /// The earliest time, on the injected clock, at which a `.tick` can change something; nil when only an input
  /// can (a sustained loop, or hidden). The host's timer fires at the earlier of its next tick and this, so a
  /// one-cycle animation stops at its cycle end, not up to a tick later. Read it again after every `send`.
  public var nextDeadline: TimeInterval? {
    guard isVisible else { return nil }
    if let playing = current {
      var due: [TimeInterval] = []
      if let end = playing.endsAt { due.append(end) }
      if playing.isOneShot { due.append(playing.startedAt + timing.oneShotWatchdog) }
      if playing.name == "sleep", !sleepPaused { due.append(playing.startedAt + timing.sleepLoopSeconds) }
      return due.min()
    }
    guard base == .rest else { return nil }
    guard motionAllowed else { return nextBlinkAt }
    return min(nextBlinkAt, nextIdleAt, nextFlourishAt, lastActivity + timing.inactivityBeforeSleep)
  }

  public func send(_ input: CorcInput) -> [CorcCommand] {
    let now = clock()
    switch input {
    case .visible(let shown): return setVisible(shown, now: now)
    case .motionAllowed(let allowed): return setMotion(allowed, now: now)
    default: break
    }
    guard isVisible else {
      // Hidden: keep the state current, send nothing, and rebuild the picture on return.
      guard input != .tick else { return [] }
      if !handle(input, now: now).isEmpty {
        changedWhileHidden = true
        current = nil
        queue = []
      }
      return []
    }
    return handle(input, now: now)
  }

  // MARK: - Inputs

  private func handle(_ input: CorcInput, now: TimeInterval) -> [CorcCommand] {
    switch input {
    case .appOpened:
      touch(now)
      base = .rest
      return begin("wave", now: now)
    case .userEngaged:
      touch(now)
      let wasAsleep = base == .asleep
      base = .listening
      if wasAsleep {
        resetCadence(now)
        return begin("arm-stretch", then: ["settle"], now: now)
      }
      // A click while a wake plays: listening follows when the settle ends, so the wake plays whole.
      if isWaking { return [] }
      return current?.name == "listening" ? [] : begin("listening", now: now)
    case .userDisengaged:
      return leave(.listening, playing: "listening", now: now)
    case .helpSearching(true):
      touch(now)
      base = .readingLens
      return current?.name == "reading-lens" ? [] : begin("reading-lens", now: now)
    case .helpSearching(false):
      return leave(.readingLens, playing: "reading-lens", now: now)
    case .modelWaitStarted:
      touch(now)
      base = .thinking
      return current?.name == "thinking" ? [] : begin("thinking", now: now)
    case .answerAppeared(let words):
      touch(now)
      base = .rest
      let seconds = min(max(Double(words) * timing.talkingSecondsPerWord, timing.talkingRange.lowerBound), timing.talkingRange.upperBound)
      return begin("talking", then: ["blink"], cycle: seconds, now: now)
    case .cannotAnswer:
      touch(now)
      base = .rest
      return begin("confused", cycle: timing.confusedCycle, now: now)
    case .newAsk:
      return begin("notification", now: now)
    case .askAnswered:
      touch(now)
      if base == .asleep { base = .rest }
      return begin("happy", now: now)
    case .rotationFinished:
      return begin("tiny-hop", now: now)
    case .paneHeld:
      return begin("surprised", now: now)
    case .wake:
      guard base == .asleep else { return [] }
      touch(now)
      resetCadence(now)
      base = .rest
      return begin("arm-stretch", then: ["settle"], now: now)
    case .ownerActive:
      touch(now)
      return []
    case .animationEnded(let name):
      guard let playing = current, playing.isOneShot, playing.name == name else { return [] }
      return advance(now: now)
    case .tick:
      return tick(now: now)
    case .motionAllowed, .visible:
      return []
    }
  }

  private func tick(now: TimeInterval) -> [CorcCommand] {
    if let playing = current {
      if let end = playing.endsAt, now >= end {
        if playing.name == "idle", nextFlourishAt < now + timing.flourishIdleClearance {
          // Fell due during this idle, or would start right after it: skip it.
          nextFlourishAt = flourishAfterNextIdle()
        }
        return [.stop] + advance(now: now)
      }
      if playing.isOneShot, now - playing.startedAt >= timing.oneShotWatchdog { return advance(now: now) }
      if playing.name == "sleep", !sleepPaused, now - playing.startedAt >= timing.sleepLoopSeconds {
        sleepPaused = true
        return [.pause]
      }
      return []
    }
    guard base == .rest else { return [] }
    if motionAllowed, now - lastActivity >= timing.inactivityBeforeSleep {
      base = .asleep
      return begin("yawn", then: ["sleep"], now: now)
    }
    if motionAllowed, now >= nextIdleAt {
      nextIdleAt = now + timing.idleInterval
      return begin("idle", cycle: timing.idleCycle, now: now)
    }
    if motionAllowed, now >= nextFlourishAt {
      if nextIdleAt - now < timing.flourishIdleClearance {
        // Due just before an idle: skip it, so the idle never waits on it.
        nextFlourishAt = flourishAfterNextIdle()
      } else {
        nextFlourishAt = now + timing.flourishInterval
        return begin("inflate-throat", now: now)
      }
    }
    if now >= nextBlinkAt {
      nextBlinkAt = now + timing.blinkInterval
      return begin("blink", now: now)
    }
    return []
  }

  private func setMotion(_ allowed: Bool, now: TimeInterval) -> [CorcCommand] {
    guard allowed != motionAllowed else { return [] }
    motionAllowed = allowed
    if !allowed {
      queue = []
      if base == .asleep { base = .rest }
      touch(now)
    }
    guard isVisible else {
      // Hidden: the page's paused loop no longer matches. The show stops it and enters the base state under the
      // setting in force then (motion off: the still pose and blinks; motion on: the base loop again).
      changedWhileHidden = true
      current = nil
      queue = []
      return []
    }
    if allowed {
      guard current == nil else { return [] }
      return enterBase(now: now)
    }
    guard let playing = current, playing.name != "blink" else { return [] }
    current = nil
    return [.stop]
  }

  private func setVisible(_ shown: Bool, now: TimeInterval) -> [CorcCommand] {
    guard shown != isVisible else { return [] }
    isVisible = shown
    if !shown {
      hiddenAt = now
      return [.pause]
    }
    shiftDeadlines(by: now - hiddenAt)
    clampDeadlines(now)
    if changedWhileHidden {
      changedWhileHidden = false
      return [.stop] + (current == nil ? enterBase(now: now) : [])
    }
    // A sleeper's loop was paused by the director on purpose: it stays paused.
    return sleepPaused && current?.name == "sleep" ? [] : [.resume]
  }

  // MARK: - Playing

  /// Starts `name`; `then` plays after it ends. Reduce Motion allows `blink` only.
  private func begin(_ name: String, then: [String] = [], cycle: TimeInterval? = nil, now: TimeInterval) -> [CorcCommand] {
    if !motionAllowed && name != "blink" {
      current = nil
      queue = []
      return []
    }
    guard let animation = catalog[name], animation.enabled else {
      current = nil
      queue = []
      return [.showStill(reason: "Corc animation \(name) is missing or disabled; showing the still pose.")]
    }
    queue = then
    sleepPaused = false
    current = Playing(name: name, isOneShot: animation.kind == "one-shot", startedAt: now, endsAt: cycle.map { now + $0 })
    return [.play(name)]
  }

  private func advance(now: TimeInterval) -> [CorcCommand] {
    current = nil
    nextBlinkAt = max(nextBlinkAt, now + timing.blinkInterval)
    if !queue.isEmpty {
      let next = queue.removeFirst()
      let rest = queue
      let commands = begin(next, now: now)
      if current != nil { queue = rest }
      return commands
    }
    return enterBase(now: now)
  }

  /// The sustained animation of the current base state; nothing at rest (the still pose).
  private func enterBase(now: TimeInterval) -> [CorcCommand] {
    switch base {
    case .rest: return []
    case .listening: return begin("listening", now: now)
    case .readingLens: return begin("reading-lens", now: now)
    case .thinking: return begin("thinking", now: now)
    case .asleep: return begin("sleep", now: now)
    }
  }

  private func leave(_ state: Base, playing name: String, now: TimeInterval) -> [CorcCommand] {
    guard base == state else { return [] }
    base = .rest
    nextBlinkAt = max(nextBlinkAt, now + timing.blinkInterval)
    guard current?.name == name else { return [] }
    current = nil
    queue = []
    return [.stop]
  }

  private func touch(_ now: TimeInterval) { lastActivity = now }

  /// True while a wake's arm-stretch or settle plays (the only times the mapping plays them).
  private var isWaking: Bool { current.map { ["arm-stretch", "settle"].contains($0.name) } ?? false }

  /// The middle of the rest gap after the next idle: clear of both idles around it.
  private func flourishAfterNextIdle() -> TimeInterval { nextIdleAt + timing.idleInterval / 2 }

  /// A fresh rest cadence, so a long sleep does not end in a burst of overdue idle and flourish animations.
  private func resetCadence(_ now: TimeInterval) {
    nextBlinkAt = now + timing.blinkInterval
    nextIdleAt = now + timing.idleInterval
    nextFlourishAt = now + timing.flourishFirstDelay
  }

  private func shiftDeadlines(by delta: TimeInterval) {
    lastActivity += delta
    nextBlinkAt += delta
    nextIdleAt += delta
    nextFlourishAt += delta
    if var playing = current {
      playing.startedAt += delta
      playing.endsAt = playing.endsAt.map { $0 + delta }
      current = playing
    }
  }

  /// After the shift, an input or a cadence set while hidden would sit in the future by the whole hidden time:
  /// it counts from the show instead.
  private func clampDeadlines(_ now: TimeInterval) {
    lastActivity = min(lastActivity, now)
    nextBlinkAt = min(nextBlinkAt, now + timing.blinkInterval)
    nextIdleAt = min(nextIdleAt, now + timing.idleInterval)
    nextFlourishAt = min(nextFlourishAt, now + timing.flourishInterval)
  }
}
