import XCTest

@testable import CorcAvatarHost

final class CorcCuePolicyTests: XCTestCase {
  private func make() -> (CorcCuePolicy, FakeCorcSoundPlayer) {
    let player = FakeCorcSoundPlayer()
    return (CorcCuePolicy(player: player), player)
  }

  func testNothingPlaysWhileSoundsAreOff() {
    let (policy, player) = make()
    policy.newAsksAppeared(count: 3, isEnabled: false)
    policy.answerReady(isEnabled: false)
    policy.callFailed(isEnabled: false)
    XCTAssertEqual(player.cues, [])
  }

  func testNoNewAsksMeansNoCue() {
    let (policy, player) = make()
    policy.newAsksAppeared(count: 0, isEnabled: true)
    XCTAssertEqual(player.cues, [])
  }

  func testThreeNewAsksInOneCallPlayExactlyOneChirp() {
    let (policy, player) = make()
    policy.newAsksAppeared(count: 3, isEnabled: true)
    XCTAssertEqual(player.cues, [.newAsk])
  }

  func testTwoCallsWithOneNewAskEachPlayTwoChirps() {
    let (policy, player) = make()
    policy.newAsksAppeared(count: 1, isEnabled: true)
    policy.newAsksAppeared(count: 1, isEnabled: true)
    XCTAssertEqual(player.cues, [.newAsk, .newAsk])
  }

  func testOneCuePerAnswerReadyAndPerFailedEvent() {
    let (policy, player) = make()
    policy.answerReady(isEnabled: true)
    policy.answerReady(isEnabled: true)
    policy.callFailed(isEnabled: true)
    XCTAssertEqual(player.cues, [.answerReady, .answerReady, .failed])
  }

  func testEachCueNamesItsOwnFile() {
    XCTAssertEqual(Set(CorcSoundCue.allCases.map(\.fileName)).count, 3)
  }
}
