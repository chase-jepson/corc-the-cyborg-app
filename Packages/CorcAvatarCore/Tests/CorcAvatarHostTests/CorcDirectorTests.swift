import XCTest

@testable import CorcAvatarHost

final class CorcDirectorTests: XCTestCase {
  private final class ManualClock {
    var now: TimeInterval = 1_000
    func advance(_ seconds: TimeInterval) { now += seconds }
  }

  private let clock = ManualClock()

  private func animations(disabled: Set<String> = [], missing: Set<String> = []) throws -> [CorcRuntime.Animation] {
    try CorcRuntime.manifest().animations
      .filter { !missing.contains($0.name) }
      .map { CorcRuntime.Animation(name: $0.name, kind: $0.kind, enabled: !disabled.contains($0.name)) }
  }

  private func makeDirector(disabled: Set<String> = [], missing: Set<String> = [], timing: CorcDirector.Timing = .init()) throws -> CorcDirector {
    let clock = clock
    return CorcDirector(animations: try animations(disabled: disabled, missing: missing), timing: timing, clock: { clock.now })
  }

  /// Advances the clock in one-second ticks and collects every command.
  private func run(_ director: CorcDirector, seconds: Int) -> [CorcCommand] {
    (0..<seconds).flatMap { _ -> [CorcCommand] in
      clock.advance(1)
      return director.send(.tick)
    }
  }

  // MARK: - The mapping, row by row

  func testEveryNameTheMappingUsesIsInTheManifestAndEnabled() throws {
    let enabled = Set(try CorcRuntime.manifest().animations.filter(\.enabled).map(\.name))
    XCTAssertTrue(CorcDirector.usedAnimationNames.isSubset(of: enabled), "\(CorcDirector.usedAnimationNames.subtracting(enabled))")
    XCTAssertFalse(CorcDirector.usedAnimationNames.contains("processing"), "the mapping does not use processing")
  }

  func testAppOpensWithWaveThenRestsStill() throws {
    let d = try makeDirector()
    XCTAssertEqual(d.send(.appOpened), [.play("wave")])
    XCTAssertEqual(d.send(.animationEnded("wave")), [])
  }

  func testAtRestBlinksEveryFiveSecondsAndNeverBeforeThatOrDuringAnimation() throws {
    let d = try makeDirector()
    XCTAssertEqual(run(d, seconds: 4), [])
    XCTAssertEqual(run(d, seconds: 1), [.play("blink")])
    XCTAssertEqual(d.send(.animationEnded("blink")), [])
    XCTAssertEqual(run(d, seconds: 4), [])
    XCTAssertEqual(run(d, seconds: 1), [.play("blink")])
  }

  func testIdleOncePerThirtySecondsStopsAfterOneCycle() throws {
    let d = try makeDirector()
    var commands: [CorcCommand] = []
    for _ in 0..<29 {
      commands += run(d, seconds: 1)
      if commands.last == .play("blink") { _ = d.send(.animationEnded("blink")) }
    }
    XCTAssertFalse(commands.contains(.play("idle")))
    commands = run(d, seconds: 1)
    XCTAssertEqual(commands, [.play("idle")])
    XCTAssertEqual(run(d, seconds: 6), [])
    XCTAssertEqual(run(d, seconds: 1), [.stop])
  }

  func testInflateThroatShowsUpNowAndThen() throws {
    let d = try makeDirector()
    var played: [String] = []
    for _ in 0..<100 {
      for case .play(let name) in run(d, seconds: 1) {
        played.append(name)
        if ["blink", "inflate-throat"].contains(name) { _ = d.send(.animationEnded(name)) }
      }
    }
    XCTAssertEqual(played.filter { $0 == "inflate-throat" }.count, 1)
  }

  func testClickingOrTypingListensUntilTheUserLeaves() throws {
    let d = try makeDirector()
    XCTAssertEqual(d.send(.userEngaged), [.play("listening")])
    XCTAssertEqual(d.send(.userEngaged), [], "a second click must not restart it")
    XCTAssertEqual(run(d, seconds: 20), [], "no blink or idle while listening")
    XCTAssertEqual(d.send(.userDisengaged), [.stop])
  }

  func testHelpSearchReadsWithTheLens() throws {
    let d = try makeDirector()
    XCTAssertEqual(d.send(.helpSearching(true)), [.play("reading-lens")])
    XCTAssertEqual(d.send(.helpSearching(false)), [.stop])
  }

  func testWaitingOnTheModelThinks() throws {
    let d = try makeDirector()
    XCTAssertEqual(d.send(.modelWaitStarted), [.play("thinking")])
  }

  func testAnswerTalksForAbout0Point4SecondsPer10WordsThenBlinks() throws {
    let d = try makeDirector()
    _ = d.send(.modelWaitStarted)
    XCTAssertEqual(d.send(.answerAppeared(wordCount: 50)), [.play("talking")])
    XCTAssertEqual(run(d, seconds: 1), [])
    XCTAssertEqual(run(d, seconds: 1), [.stop, .play("blink")], "50 words = 2 s")
    XCTAssertEqual(d.send(.animationEnded("blink")), [])
    XCTAssertEqual(run(d, seconds: 2), [], "back to the still pose, not to thinking")
  }

  func testTalkingLastsOneToFourSeconds() throws {
    let short = try makeDirector()
    _ = short.send(.answerAppeared(wordCount: 1))
    XCTAssertEqual(run(short, seconds: 1), [.stop, .play("blink")])
    let long = try makeDirector()
    _ = long.send(.answerAppeared(wordCount: 500))
    XCTAssertEqual(run(long, seconds: 3), [])
    XCTAssertEqual(run(long, seconds: 1), [.stop, .play("blink")])
  }

  func testCannotAnswerPlaysConfusedForOneCycle() throws {
    let d = try makeDirector()
    XCTAssertEqual(d.send(.cannotAnswer), [.play("confused")])
    XCTAssertEqual(run(d, seconds: 3), [])
    XCTAssertEqual(run(d, seconds: 1), [.stop])
  }

  func testEventOneShotsPlayOnceAndReturnToTheBaseState() throws {
    let rows: [(CorcInput, String)] = [
      (.newAsk, "notification"), (.askAnswered, "happy"), (.rotationFinished, "tiny-hop"), (.paneHeld, "surprised"),
    ]
    for (input, name) in rows {
      let d = try makeDirector()
      _ = d.send(.modelWaitStarted)
      XCTAssertEqual(d.send(input), [.play(name)], name)
      XCTAssertEqual(d.send(.animationEnded(name)), [.play("thinking")], "\(name) returns to the base state")
    }
  }

  func testAStaleEndedEventDoesNotEndTheNextOneShot() throws {
    let d = try makeDirector()
    _ = d.send(.modelWaitStarted)
    _ = d.send(.newAsk)
    _ = d.send(.askAnswered)
    XCTAssertEqual(d.send(.animationEnded("notification")), [])
    XCTAssertEqual(d.send(.animationEnded("happy")), [.play("thinking")])
  }

  func testAWatchdogEndsAOneShotThePageNeverReportedAsEnded() throws {
    let d = try makeDirector()
    _ = d.send(.appOpened)
    XCTAssertEqual(run(d, seconds: 9), [])
    XCTAssertEqual(run(d, seconds: 1), [])
    XCTAssertEqual(run(d, seconds: 5), [.play("blink")], "the wave was dropped and the rest cadence went on")
  }


  func testTheDirectorsCycleLengthsMatchTheDesignsDurations() throws {
    let script = try String(contentsOf: CorcRuntime.runtimeFolder().appendingPathComponent("corc-animations.js"), encoding: .utf8)
    func duration(of name: String) throws -> Double {
      let pattern = "(?:'\(name)'|\\b\(name)):\\{kind:'[a-z-]+',duration:(\\d+)"
      let range = try XCTUnwrap(script.range(of: pattern, options: .regularExpression), "\(name) not found")
      let digits = script[range].split(separator: ":").last.map(String.init) ?? ""
      return try XCTUnwrap(Double(digits)) / 1_000
    }
    let timing = CorcDirector.Timing()
    XCTAssertEqual(try duration(of: "idle"), timing.idleCycle)
    XCTAssertEqual(try duration(of: "confused"), timing.confusedCycle)
  }

  /// ⟲ LOW-3: over 10 minutes at rest, inflate-throat never starts while an idle plays or on a tick next to an
  /// idle's start or end, and it still plays about once a minute.
  func testOverTenMinutesAtRestTheFlourishNeverStartsNextToAnIdle() throws {
    let d = try makeDirector()
    var nearAnIdle = Set<Int>()
    var flourishes: [Int] = []
    var idleSince: Int?
    for second in 1...599 {
      clock.advance(1)
      let step = d.send(.tick)
      if step.contains(.play("idle")) { idleSince = second }
      if let since = idleSince, step == [.stop] {
        nearAnIdle.formUnion((since - 1)...(second + 1))
        idleSince = nil
      }
      if step.contains(.play("inflate-throat")) { flourishes.append(second) }
      for case .play(let name) in step where name != "idle" { _ = d.send(.animationEnded(name)) }
    }
    XCTAssertFalse(nearAnIdle.isEmpty, "the idle loop never played")
    XCTAssertGreaterThanOrEqual(flourishes.count, 8, "inflate-throat must still play now and then: \(flourishes)")
    XCTAssertEqual(flourishes.filter { nearAnIdle.contains($0) }, [], "flourishes at \(flourishes) pair with an idle")
  }

  /// Plays `seconds` one-second ticks at rest, ending every one-shot at once; returns when inflate-throat started.
  private func flourishSeconds(_ d: CorcDirector, seconds: Int) -> [Int] {
    var started: [Int] = []
    for second in 1...seconds {
      clock.advance(1)
      let step = d.send(.tick)
      if step.contains(.play("inflate-throat")) { started.append(second) }
      for case .play(let name) in step where name != "idle" { _ = d.send(.animationEnded(name)) }
    }
    return started
  }

  /// ⟲ LOW-3: a flourish that falls due during an idle is skipped, not played as the idle ends.
  func testAFlourishDueDuringAnIdleIsSkippedToTheMiddleOfTheNextGap() throws {
    var timing = CorcDirector.Timing()
    timing.flourishFirstDelay = 32
    let d = try makeDirector(timing: timing)
    XCTAssertEqual(flourishSeconds(d, seconds: 80), [75], "the idle runs 30–37; the next gap's middle is 75")
  }

  /// ⟲ LOW-3: a flourish that falls due just before an idle is skipped too, so the idle never waits on it.
  func testAFlourishDueJustBeforeAnIdleIsSkipped() throws {
    var timing = CorcDirector.Timing()
    timing.flourishFirstDelay = 27
    let d = try makeDirector(timing: timing)
    XCTAssertEqual(flourishSeconds(d, seconds: 50), [45], "due at 27, 3 s before the idle at 30: moved to 45")
  }

  // MARK: - The next deadline (F4)

  /// ⟲ F4: the host's timer fires at the director's next deadline, so a one-cycle animation stops at its cycle
  /// end exactly, not up to a tick later.
  func testATickAtTheNextDeadlineEndsAOneCycleAnimationWithNoOverrun() throws {
    let d = try makeDirector()
    let start = clock.now
    XCTAssertEqual(d.nextDeadline, start + 5, "at rest the next thing due is the blink")
    XCTAssertEqual(d.send(.cannotAnswer), [.play("confused")])
    let deadline = try XCTUnwrap(d.nextDeadline, "a one-cycle animation must report its cycle end")
    XCTAssertEqual(deadline, start + 3.6, accuracy: 1e-9)
    clock.now = deadline - 0.001
    XCTAssertEqual(d.send(.tick), [])
    clock.now = deadline
    XCTAssertEqual(d.send(.tick), [.stop], "confused stops at its cycle end")

    let talkStart = clock.now
    XCTAssertEqual(d.send(.answerAppeared(wordCount: 37)), [.play("talking")])
    let talkEnd = try XCTUnwrap(d.nextDeadline)
    XCTAssertEqual(talkEnd, talkStart + 1.48, accuracy: 1e-9)
    clock.now = talkEnd
    XCTAssertEqual(d.send(.tick), [.stop, .play("blink")])
  }

  func testTheNextDeadlineCoversTheIdleCycleAndIsNilForALoopOrWhileHidden() throws {
    let d = try makeDirector()
    for _ in 0..<29 {
      for case .play(let name) in run(d, seconds: 1) { _ = d.send(.animationEnded(name)) }
    }
    XCTAssertEqual(run(d, seconds: 1), [.play("idle")])
    let idleStart = clock.now
    XCTAssertEqual(try XCTUnwrap(d.nextDeadline), idleStart + 6.4, accuracy: 1e-9)
    clock.now = idleStart + 6.4
    XCTAssertEqual(d.send(.tick), [.stop])
    XCTAssertEqual(d.send(.modelWaitStarted), [.play("thinking")])
    XCTAssertNil(d.nextDeadline, "a sustained loop has no deadline: only an input ends it")
    _ = d.send(.userDisengaged)
    _ = d.send(.visible(false))
    XCTAssertNil(d.nextDeadline, "hidden: nothing is due")
  }

  // MARK: - Sleep and wake

  func testTenMinutesWithoutInputYawnsThenSleepsThenPausesTheLoopAfter30Seconds() throws {
    let d = try makeDirector()
    var commands: [CorcCommand] = []
    for _ in 0..<600 {
      let step = run(d, seconds: 1)
      commands += step
      for case .play(let name) in step where name != "yawn" { _ = d.send(.animationEnded(name)) }
    }
    XCTAssertEqual(commands.last, .play("yawn"))
    XCTAssertEqual(d.send(.animationEnded("yawn")), [.play("sleep")])
    XCTAssertEqual(run(d, seconds: 29), [])
    XCTAssertEqual(run(d, seconds: 1), [.pause])
    XCTAssertEqual(run(d, seconds: 120), [], "asleep: no blinks, no idle")
  }

  func testWakingPlaysArmStretchThenSettleThenRests() throws {
    let d = try makeDirector()
    try fallAsleep(d)
    XCTAssertEqual(d.send(.wake), [.play("arm-stretch")])
    XCTAssertEqual(d.send(.animationEnded("arm-stretch")), [.play("settle")])
    XCTAssertEqual(d.send(.animationEnded("settle")), [])
    XCTAssertEqual(run(d, seconds: 5), [.play("blink")], "awake again, the rest cadence is back")
  }

  func testWakeDoesNothingWhenAwake() throws {
    XCTAssertEqual(try makeDirector().send(.wake), [])
  }

  func testClickingASleepingCorcWakesItAndThenListens() throws {
    let d = try makeDirector()
    try fallAsleep(d)
    XCTAssertEqual(d.send(.userEngaged), [.play("arm-stretch")])
    XCTAssertEqual(d.send(.userEngaged), [], "a second click must not cut the wake")
    XCTAssertEqual(d.send(.animationEnded("arm-stretch")), [.play("settle")])
    XCTAssertEqual(d.send(.animationEnded("settle")), [.play("listening")])
    XCTAssertEqual(d.send(.userDisengaged), [.stop])
    XCTAssertEqual(run(d, seconds: 5), [.play("blink")], "a long sleep leaves no overdue idle behind")
  }

  /// ⟲ F2: a hover wakes Corc, a click 0.3 s later must not cut the arm stretch or skip the settle.
  func testAClickDuringAHoverWakeListensOnlyAfterTheSettle() throws {
    let d = try makeDirector()
    try fallAsleep(d)
    XCTAssertEqual(run(d, seconds: 31), [.pause])
    XCTAssertEqual(d.send(.wake), [.play("arm-stretch")])
    clock.advance(0.3)
    XCTAssertEqual(d.send(.userEngaged), [], "the click must not cut the arm stretch")
    XCTAssertEqual(d.send(.animationEnded("arm-stretch")), [.play("settle")])
    XCTAssertEqual(d.send(.userEngaged), [], "nor the settle")
    XCTAssertEqual(d.send(.animationEnded("settle")), [.play("listening")], "the settle's end enters listening")
    XCTAssertEqual(d.send(.userDisengaged), [.stop])
  }

  func testInputResetsTheInactivityClock() throws {
    let d = try makeDirector()
    var played: [String] = []
    for _ in 0..<25 {
      for case .play(let name) in run(d, seconds: 60) {
        played.append(name)
        _ = d.send(.animationEnded(name))
      }
      _ = d.send(.askAnswered)
      _ = d.send(.animationEnded("happy"))
    }
    XCTAssertFalse(played.contains("yawn"))
  }

  /// ⟲ F9: the owner-activity input resets the 10-minute clock and plays nothing, not even listening. The app
  /// sends none until Chase decides what counts; today an open ask does not keep Corc awake.
  func testOwnerActivityResetsTheSleepClockWithoutPlayingAnything() throws {
    let d = try makeDirector()
    var played: [String] = []
    func rest(_ seconds: Int) {
      for case .play(let name) in run(d, seconds: seconds) {
        played.append(name)
        if name != "yawn" { _ = d.send(.animationEnded(name)) }
      }
    }
    rest(9 * 60)
    XCTAssertEqual(d.send(.ownerActive), [], "the owner is busy elsewhere: no listening")
    rest(9 * 60)
    XCTAssertFalse(played.contains("yawn"), "18 minutes at rest, but only 9 since the owner was active")
    rest(2 * 60)
    XCTAssertTrue(played.contains("yawn"))
    _ = d.send(.animationEnded("yawn"))
    XCTAssertEqual(d.send(.ownerActive), [], "it does not wake a sleeping Corc either")
  }

  func testTodayAnOpenAskDoesNotKeepCorcAwake() throws {
    let d = try makeDirector()
    XCTAssertEqual(d.send(.newAsk), [.play("notification")])
    _ = d.send(.animationEnded("notification"))
    var played: [String] = []
    for case .play(let name) in run(d, seconds: 11 * 60) {
      played.append(name)
      if name != "yawn" { _ = d.send(.animationEnded(name)) }
    }
    XCTAssertTrue(played.contains("yawn"), "an ask alone is not owner activity until Chase rules otherwise")
  }

  private func fallAsleep(_ d: CorcDirector) throws {
    for _ in 0..<600 {
      for case .play(let name) in run(d, seconds: 1) where name != "yawn" { _ = d.send(.animationEnded(name)) }
    }
    XCTAssertEqual(d.send(.animationEnded("yawn")), [.play("sleep")])
  }

  // MARK: - Reduce Motion

  func testReduceMotionAllowsStillsAndBlinksOnly() throws {
    let d = try makeDirector()
    XCTAssertEqual(d.send(.motionAllowed(false)), [])
    for input: CorcInput in [
      .appOpened, .userEngaged, .helpSearching(true), .modelWaitStarted, .answerAppeared(wordCount: 20), .cannotAnswer,
      .newAsk, .askAnswered, .rotationFinished, .paneHeld,
    ] {
      XCTAssertEqual(d.send(input), [], "\(input) must not animate")
    }
    var played = Set<String>()
    _ = d.send(.userDisengaged)
    for _ in 0..<1_000 {
      for case .play(let name) in run(d, seconds: 1) {
        played.insert(name)
        _ = d.send(.animationEnded(name))
      }
    }
    XCTAssertEqual(played, ["blink"], "no idle, no flourish, no yawn or sleep")
  }

  func testTurningReduceMotionOnStopsWhatIsPlayingAndOffRestoresTheBaseState() throws {
    let d = try makeDirector()
    _ = d.send(.modelWaitStarted)
    XCTAssertEqual(d.send(.motionAllowed(false)), [.stop])
    XCTAssertEqual(d.send(.motionAllowed(true)), [.play("thinking")])
  }

  func testReduceMotionKeepsAPlayingBlink() throws {
    let d = try makeDirector()
    _ = run(d, seconds: 5)
    XCTAssertEqual(d.send(.motionAllowed(false)), [])
  }

  // MARK: - Missing or disabled names

  func testAMissingNameShowsTheStillPoseWithALogReasonAndNeverThrows() throws {
    let d = try makeDirector(missing: ["wave"])
    let commands = d.send(.appOpened)
    guard case .showStill(let reason) = commands.first, commands.count == 1 else { return XCTFail("\(commands)") }
    XCTAssertTrue(reason.contains("wave"))
  }

  func testADisabledNameIsNeverPlayed() throws {
    let d = try makeDirector(disabled: ["happy"])
    let commands = d.send(.askAnswered)
    XCTAssertFalse(commands.contains(.play("happy")))
    guard case .showStill = commands.first else { return XCTFail("\(commands)") }
  }

  func testAMissingBlinkAlsoFallsBackToStill() throws {
    let d = try makeDirector(missing: ["blink"])
    let commands = run(d, seconds: 5)
    guard case .showStill = commands.first, !commands.contains(.play("blink")) else { return XCTFail("\(commands)") }
  }

  // MARK: - Hidden

  func testHiddenPausesAndVisibleResumesWithoutABurstOfCatchUpAnimations() throws {
    let d = try makeDirector()
    _ = d.send(.modelWaitStarted)
    XCTAssertEqual(d.send(.visible(false)), [.pause])
    clock.advance(3_600)
    XCTAssertEqual(d.send(.tick), [], "no work while hidden")
    XCTAssertEqual(d.send(.visible(true)), [.resume])
    XCTAssertEqual(run(d, seconds: 1), [], "an hour hidden is not an hour of inactivity")
  }

  func testHiddenTimeDoesNotCountTowardSleep() throws {
    let d = try makeDirector()
    _ = d.send(.visible(false))
    clock.advance(3_600)
    _ = d.send(.visible(true))
    XCTAssertFalse(run(d, seconds: 4).contains(.play("yawn")))
  }

  func testASleepersPausedLoopStaysPausedAfterHiddenAndVisible() throws {
    let d = try makeDirector()
    try fallAsleep(d)
    XCTAssertEqual(run(d, seconds: 30), [.pause])
    XCTAssertEqual(d.send(.visible(false)), [.pause])
    XCTAssertEqual(d.send(.visible(true)), [], "resume would restart the paused sleep loop")
  }

  func testAnInputWhileHiddenIsShownWhenVisibleAgain() throws {
    let d = try makeDirector()
    XCTAssertEqual(d.send(.visible(false)), [.pause])
    XCTAssertEqual(d.send(.modelWaitStarted), [])
    XCTAssertEqual(d.send(.visible(true)), [.stop, .play("thinking")])
  }

  /// ⟲ F3: Reduce Motion turned on while hidden: the show stops the paused loop instead of resuming it.
  func testReduceMotionTurnedOnWhileHiddenIsHonouredOnShow() throws {
    let d = try makeDirector()
    XCTAssertEqual(d.send(.modelWaitStarted), [.play("thinking")])
    XCTAssertEqual(d.send(.visible(false)), [.pause])
    clock.advance(2)
    XCTAssertEqual(d.send(.motionAllowed(false)), [])
    clock.advance(2)
    XCTAssertEqual(d.send(.visible(true)), [.stop], "resume would restart the thinking loop with Reduce Motion on")
    var played = Set<String>()
    for case .play(let name) in run(d, seconds: 60) {
      played.insert(name)
      _ = d.send(.animationEnded(name))
    }
    XCTAssertTrue(played.isSubset(of: ["blink"]), "stills and blinks only: \(played)")
  }

  /// ⟲ F3: motion allowed again while hidden: the show plays the base loop again.
  func testMotionAllowedAgainWhileHiddenPlaysTheBaseLoopOnShow() throws {
    let d = try makeDirector()
    _ = d.send(.modelWaitStarted)
    XCTAssertEqual(d.send(.motionAllowed(false)), [.stop])
    XCTAssertEqual(d.send(.visible(false)), [.pause])
    clock.advance(2)
    XCTAssertEqual(d.send(.motionAllowed(true)), [])
    clock.advance(2)
    XCTAssertEqual(d.send(.visible(true)), [.stop, .play("thinking")])
  }

  /// ⟲ LOW-1: an input near the end of a long hide counts from the show, not from the show plus the hidden time.
  func testAnInputWhileHiddenDoesNotAddTheHiddenTime() throws {
    let d = try makeDirector()
    _ = d.send(.userEngaged)
    XCTAssertEqual(d.send(.visible(false)), [.pause])
    clock.advance(3 * 3_600 - 60)
    _ = d.send(.userDisengaged)
    _ = d.send(.askAnswered)
    clock.advance(60)
    XCTAssertEqual(d.send(.visible(true)), [.stop])
    XCTAssertEqual(run(d, seconds: 5), [.play("blink")], "the next blink is at most one interval away")
    _ = d.send(.animationEnded("blink"))
    var played: [String] = []
    for case .play(let name) in run(d, seconds: 11 * 60) {
      played.append(name)
      if name != "yawn" { _ = d.send(.animationEnded(name)) }
    }
    XCTAssertTrue(played.contains("yawn"), "sleep comes 10 minutes after the show, not 3 hours later")
  }
}
