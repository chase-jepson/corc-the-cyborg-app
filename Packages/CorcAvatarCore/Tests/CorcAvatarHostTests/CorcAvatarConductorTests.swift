import XCTest

@testable import CorcAvatarHost

/// U1's sleep and wake rules (CT-200, review-i0b (b)) against the REAL director with a manual clock.
@MainActor
final class CorcAvatarConductorTests: XCTestCase {
  private var now: TimeInterval = 1_000
  private var applied: [CorcCommand] = []
  private var changes = 0
  private var conductor: CorcAvatarConductor!

  override func setUp() async throws {
    now = 1_000
    applied = []
    changes = 0
    let animations = try CorcRuntime.manifest().animations
    let director = CorcDirector(animations: animations, clock: { [unowned self] in self.now })
    conductor = CorcAvatarConductor(
      director: director, clock: { [unowned self] in self.now }, apply: { [unowned self] in self.applied += $0 },
      didChange: { [unowned self] in self.changes += 1 })
  }

  /// Ticks once a second; a one-shot that the director starts is ended at once, as the page would report it.
  private func run(seconds: Int, feedEnds: Bool = true) {
    for _ in 0..<seconds {
      now += 1
      let before = applied.count
      conductor.tick()
      guard feedEnds else { continue }
      for case .play(let name) in applied[before...] where name != "yawn" && name != "sleep" && name != "idle" && name != "talking" {
        conductor.send(.animationEnded(name))
      }
    }
  }

  private func plays(_ name: String) -> Bool { applied.contains(.play(name)) }

  /// Runs the clock until Corc sleeps (the yawn plays, then its sleep loop).
  private func fallAsleep() {
    run(seconds: 700)
    conductor.send(.animationEnded("yawn"))
    XCTAssertTrue(plays("yawn") && plays("sleep"), "Corc must be asleep before the test goes on: \(applied.suffix(6))")
    applied = []
  }

  private var playedNames: [String] { applied.compactMap { if case .play(let name) = $0 { name } else { nil } } }

  // MARK: - Never sleeps while an ask waits

  /// ⟲ CT-200 Q-A: with an ask waiting, thirty minutes pass and Corc never yawns.
  func testCorcNeverSleepsWhileAnAskWaits() {
    conductor.asksWaiting(1)
    run(seconds: 1_800)
    XCTAssertFalse(plays("yawn"), "an ask waits: no yawn")
    XCTAssertFalse(plays("sleep"), "an ask waits: no sleep")
    XCTAssertTrue(plays("blink"), "he stays in the at-rest state: he blinks")
  }

  /// The control for the test above: with nothing waiting the same thirty minutes DO end in a yawn.
  func testWithNothingWaitingCorcSleeps() {
    conductor.asksWaiting(0)
    run(seconds: 1_800)
    XCTAssertTrue(plays("yawn"))
  }

  /// ⟲ The ask is answered or dismissed: the 10-minute clock counts from the last tick that saw it waiting.
  func testAfterTheLastAskGoesCorcSleepsTenMinutesLater() {
    conductor.asksWaiting(1)
    run(seconds: 1_200)
    conductor.asksWaiting(0)
    run(seconds: 590)
    XCTAssertFalse(plays("yawn"), "under ten minutes since the ask went")
    run(seconds: 30)
    XCTAssertTrue(plays("yawn"))
  }

  /// ⟲ CT-200(b): a key press anywhere in the app resets the sleep clock and plays nothing.
  func testPaneActivityResetsTheSleepClockAndPlaysNothing() {
    run(seconds: 540)
    applied = []
    conductor.paneActivity()
    XCTAssertEqual(applied, [], "owner activity plays nothing")
    run(seconds: 540)
    XCTAssertFalse(plays("yawn"), "the clock restarted at the key press")
    run(seconds: 100)
    XCTAssertTrue(plays("yawn"))
  }

  // MARK: - Wake first, the cue after settle

  /// ⟲ review-i0b (b): a new ask while Corc sleeps wakes him; the notification plays only after the settle ends.
  func testANewAskWhileAsleepWakesFirstAndPlaysAfterSettle() {
    fallAsleep()
    conductor.asksWaiting(1)
    XCTAssertEqual(playedNames, ["arm-stretch"], "the wake plays")
    conductor.newAsk()
    XCTAssertEqual(playedNames, ["arm-stretch"], "the cue waits: nothing cuts the wake")
    XCTAssertEqual(conductor.heldCueCount, 1)
    conductor.send(.animationEnded("arm-stretch"))
    XCTAssertEqual(playedNames, ["arm-stretch", "settle"])
    XCTAssertEqual(conductor.heldCueCount, 1, "still held while the settle plays")
    conductor.send(.animationEnded("settle"))
    XCTAssertEqual(playedNames, ["arm-stretch", "settle", "notification"], "the cue comes right after the settle ends")
    XCTAssertEqual(conductor.heldCueCount, 0)
    XCTAssertFalse(conductor.isHoldingCues)
  }

  /// ⟲ The same for a held pane or a usage limit.
  func testAPaneHeldWhileAsleepWakesFirstAndPlaysSurprisedAfterSettle() {
    fallAsleep()
    conductor.asksWaiting(1)
    conductor.paneHeld()
    XCTAssertEqual(playedNames, ["arm-stretch"])
    conductor.send(.animationEnded("arm-stretch"))
    conductor.send(.animationEnded("settle"))
    XCTAssertEqual(playedNames, ["arm-stretch", "settle", "surprised"])
  }

  /// ⟲ A cue that arrives while the wake already plays (the count rose first, as U2 calls it) is held too.
  func testACueDuringTheWakeIsHeldUntilSettleEnds() {
    fallAsleep()
    conductor.send(.wake)
    XCTAssertEqual(playedNames, ["arm-stretch"])
    conductor.asksWaiting(1)
    conductor.newAsk()
    XCTAssertEqual(playedNames, ["arm-stretch"])
    conductor.send(.animationEnded("arm-stretch"))
    conductor.send(.animationEnded("settle"))
    XCTAssertEqual(playedNames.last, "notification")
  }

  /// Two held cues play one: the pane held wins.
  func testTwoHeldCuesPlayThePaneHeldOne() {
    fallAsleep()
    conductor.asksWaiting(2)
    conductor.newAsk()
    conductor.paneHeld()
    conductor.send(.animationEnded("arm-stretch"))
    conductor.send(.animationEnded("settle"))
    XCTAssertEqual(playedNames, ["arm-stretch", "settle", "surprised"])
    XCTAssertEqual(conductor.heldCueCount, 0)
  }

  /// An awake Corc plays the cue at once.
  func testACueWhileAwakePlaysAtOnce() {
    conductor.asksWaiting(1)
    conductor.newAsk()
    XCTAssertEqual(playedNames, ["notification"])
    conductor.askAnswered()
  }

  /// If the page never reports the settle's end, the held cue plays when the hold limit passes.
  func testAHeldCuePlaysEvenIfTheSettleNeverReportsItsEnd() {
    fallAsleep()
    conductor.asksWaiting(1)
    conductor.newAsk()
    run(seconds: Int(CorcAvatarConductor.holdLimit) + 2, feedEnds: false)
    XCTAssertTrue(plays("notification"), "\(playedNames)")
    XCTAssertFalse(conductor.isHoldingCues)
  }

  /// ⟲ M3c: while an ask waits, the TICK wakes a sleeper, however he fell asleep. Here the director is ticked past
  /// the conductor's sleep guard (`send(.tick)` sends no `.ownerActive`), so only the tick's own `.wake` wakes him.
  func testATickWakesASleeperWhileAnAskWaits() {
    conductor.asksWaiting(1)
    for _ in 0..<700 {
      now += 1
      let before = applied.count
      conductor.send(.tick)
      for case .play(let name) in applied[before...] where !["yawn", "sleep", "idle", "talking"].contains(name) {
        conductor.send(.animationEnded(name))
      }
    }
    conductor.send(.animationEnded("yawn"))
    XCTAssertTrue(plays("sleep"), "the director must sleep before the tick: \(applied.suffix(4))")
    applied = []
    now += 1
    conductor.tick()
    XCTAssertEqual(playedNames, ["arm-stretch"], "the tick wakes him while an ask waits")
  }

  /// The control: with nothing waiting a tick leaves a sleeper asleep.
  func testATickLeavesASleeperAloneWhenNothingWaits() {
    fallAsleep()
    now += 1
    conductor.tick()
    XCTAssertEqual(playedNames, [])
  }

  // MARK: - L2: a cue wakes a sleeper whatever the count

  /// ⟲ The seam's rule: `newAsk()` wakes a sleeping Corc even when the count has not risen yet; the notification
  /// plays after the settle (review-u1 probe P1).
  func testANewAskWakesASleeperEvenWithACountOfZero() {
    fallAsleep()
    conductor.newAsk()
    XCTAssertEqual(playedNames, ["arm-stretch"])
    XCTAssertEqual(conductor.heldCueCount, 1)
    conductor.send(.animationEnded("arm-stretch"))
    conductor.send(.animationEnded("settle"))
    XCTAssertEqual(playedNames, ["arm-stretch", "settle", "notification"])
  }

  /// ⟲ The same for a held pane.
  func testAPaneHeldWakesASleeperEvenWithACountOfZero() {
    fallAsleep()
    conductor.paneHeld()
    XCTAssertEqual(playedNames, ["arm-stretch"])
    conductor.send(.animationEnded("arm-stretch"))
    conductor.send(.animationEnded("settle"))
    XCTAssertEqual(playedNames, ["arm-stretch", "settle", "surprised"])
  }

  // MARK: - L1: a wake cut by another cue ends the hold

  /// ⟲ review-u1 probe P2: a rotation's hop cuts the wake; a later ask cue plays at once, not up to 20 s later.
  func testAWakeCutByAnotherCueNoLongerHoldsALaterCue() {
    fallAsleep()
    conductor.asksWaiting(1)
    conductor.send(.rotationFinished)
    XCTAssertEqual(playedNames, ["arm-stretch", "tiny-hop"])
    XCTAssertFalse(conductor.isHoldingCues, "the hop cut the wake")
    conductor.send(.animationEnded("tiny-hop"))
    applied = []
    conductor.newAsk()
    XCTAssertEqual(playedNames, ["notification"], "the cue plays at once")
    XCTAssertEqual(conductor.heldCueCount, 0)
  }

  /// A cue held before the cut plays at the next tick.
  func testACueHeldBeforeTheCutPlaysAtTheNextTick() {
    fallAsleep()
    conductor.asksWaiting(1)
    conductor.newAsk()
    XCTAssertEqual(conductor.heldCueCount, 1)
    conductor.send(.rotationFinished)
    now += 1
    conductor.tick()
    XCTAssertEqual(playedNames.last, "notification")
    XCTAssertEqual(conductor.heldCueCount, 0)
  }

  // MARK: - L7: asks that wait when the page becomes ready

  /// ⟲ The page becomes ready with asks already waiting: Corc waves, then plays the new-ask cue once.
  func testAsksWaitingAtReadyGetTheirCueAfterTheWave() {
    conductor.pageReady(asksWaiting: 2)
    XCTAssertEqual(playedNames, ["wave"], "the cue does not cut the wave")
    XCTAssertTrue(conductor.isHoldingCues)
    conductor.send(.animationEnded("wave"))
    XCTAssertEqual(playedNames, ["wave", "notification"])
    XCTAssertEqual(conductor.heldCueCount, 0)
    run(seconds: 1_800)
    XCTAssertFalse(plays("yawn"), "the replayed count keeps him awake")
  }

  /// With nothing waiting the page's ready is the wave alone.
  func testNothingWaitingAtReadyIsTheWaveAlone() {
    conductor.pageReady(asksWaiting: 0)
    conductor.send(.animationEnded("wave"))
    XCTAssertEqual(playedNames, ["wave"])
  }

  /// A click's wake that ends in listening still releases the held cue at the settle's end.
  func testAHeldCuePlaysAtTheSettleEndEvenWhenListeningFollows() {
    fallAsleep()
    conductor.send(.userEngaged)
    conductor.newAsk()
    conductor.send(.animationEnded("arm-stretch"))
    conductor.send(.animationEnded("settle"))
    XCTAssertEqual(playedNames.suffix(2), ["listening", "notification"])
    XCTAssertEqual(conductor.heldCueCount, 0)
  }

  /// A click on Corc while he sleeps wakes him through the conductor, so a cue after it is held too.
  func testAClickThatWakesCorcHoldsALaterCue() {
    fallAsleep()
    conductor.send(.userEngaged)
    XCTAssertEqual(playedNames, ["arm-stretch"])
    conductor.asksWaiting(1)
    conductor.newAsk()
    XCTAssertEqual(conductor.heldCueCount, 1)
  }

  // MARK: - Timer

  func testTheTimerWaitsOneSecondAtMostWhenTheDeadlineIsFar() {
    XCTAssertEqual(conductor.fireDelay(), 1, accuracy: 0.0001, "the next blink is five seconds away")
  }

  func testTheTimerFiresAtACycleEndThatComesBeforeTheNextSecond() {
    conductor.send(.cannotAnswer)
    now += 3.6 - 0.25
    XCTAssertEqual(conductor.fireDelay(), 0.25, accuracy: 0.0001, "confused ends at 3.6 s")
    now += 0.5
    XCTAssertEqual(conductor.fireDelay(), CorcAvatarConductor.minimumDelay, accuracy: 0.0001, "overdue: fire now")
  }

  func testEveryInputAndTickTellsTheTimerToReadItsDelayAgain() {
    let before = changes
    conductor.send(.userEngaged)
    conductor.paneActivity()
    conductor.asksWaiting(1)
    conductor.newAsk()
    conductor.tick()
    XCTAssertEqual(changes - before, 5)
  }
}

private extension CorcAvatarConductor {
  func askAnswered() { send(.askAnswered) }
}
