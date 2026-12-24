import AgentSignalsCore
import Foundation
import SessionMessaging
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// lane-cx3 S3: an owner's Enter whose prompt CommandOS never saw go in (a Codex `/compact`)
/// holds rotations and messages in its own words — never "You have text typed… that isn't sent" or "you
/// are typing". Provisional wording (Chase's call).
final class UnseenEnterWordsTests: XCTestCase {
  private func display(_ status: RotationStatus) -> RotationPaneDisplay {
    RotationBanners.display(status, facts: RotationBannerFacts(percent: nil, mode: .automatic)) { _ in "3:12 PM" }
  }

  /// ⟲ On the rollback and on the hold after it: its words, with Try Again, and no notification.
  func testTheRotationSaysWhatHappened() throws {
    for status in [
      RotationStatus(phase: .rolledBack, lastRollback: .unseenEnter),
      RotationStatus(phase: .pending, reason: .context, wait: .stoppedByYourInput, lastRollback: .unseenEnter),
    ] {
      let banner = try XCTUnwrap(display(status).banner)
      XCTAssertEqual(banner.text, RotationRollback.unseenEnter.description)
      XCTAssertFalse(banner.text.contains("text typed"), banner.text)
      XCTAssertEqual(banner.buttons.map(\.action), [.tryAgain])
    }
    XCTAssertNil(RotationNotices.failed(.unseenEnter, agentName: "codex 1"))
  }

  /// ⟲ A full session, or one at its limit, can't keep working: send the next prompt, then Start Fresh
  /// Session or Try Again.
  func testAFullOrLimitedSessionSaysSendYourNextPrompt() throws {
    for status in [
      RotationStatus(phase: .pending, reason: .contextFull, wait: .stoppedByYourInput, isContextFull: true, lastRollback: .unseenEnter),
      RotationStatus(phase: .rolledBack, isContextFull: true, lastRollback: .unseenEnter),
    ] {
      let banner = try XCTUnwrap(display(status).banner)
      XCTAssertEqual(banner.text, RotationBanners.unseenEnterInFull)
      XCTAssertEqual(banner.buttons.map(\.action), [.startFreshSession])
    }
    for status in [
      RotationStatus(phase: .pending, reason: .usageLimit, wait: .stoppedByYourInput, isLimitBlocked: true, lastRollback: .unseenEnter),
      RotationStatus(phase: .rolledBack, isLimitBlocked: true, lastRollback: .unseenEnter),
    ] {
      let banner = try XCTUnwrap(display(status).banner)
      XCTAssertEqual(banner.text, RotationBanners.unseenEnterAtLimit)
      XCTAssertEqual(banner.buttons.map(\.action), [.tryAgain])
    }
    XCTAssertFalse(RotationBanners.unseenEnterInFull.contains("text typed"))
  }

  /// ⟲ A message waits with its words; Deliver Now warns that a completion's text may go too.
  func testAMessageSaysWhatHappened() {
    XCTAssertEqual(MessageReadiness.hold(for: [.unseenEnter]), .other(MessagingText.unseenEnterHold))
    XCTAssertEqual(
      DeliverNowCheck.of(deliverNowHolds: [], messageHolds: [.unseenEnter]), .confirm([MessagingText.unseenEnterGoesToo]))
  }
}
