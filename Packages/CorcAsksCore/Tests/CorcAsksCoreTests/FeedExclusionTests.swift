import AgentSignalsCore
import Foundation
import SessionRotation
import XCTest
@testable import CorcAsksCore
@testable import OrchestrationCore

/// Step 6 A1 #1: status-only banners and messages closed in an earlier run never enter the feed (plan §3.1 "Not in
/// the bubble"). Asks that answer Chase's own click have no field in `AskSources` at all.
final class FeedExclusionTests: XCTestCase {
  /// Every banner that only says where things stand: nothing for Chase to decide.
  private var statusBanners: [(String, PaneAutomationBanner?)] {
    let safePoint = { (wait: RotationWait?, reason: RotationReason, full: Bool, rollback: RotationRollback?) in
      Ask.rotation(
        RotationStatus(phase: .awaitingSafePoint, reason: reason, wait: wait, isContextFull: full, lastRollback: rollback))
    }
    let phases: [RotationPhase] = [.requestingHandoff, .spinningUp, .seeding, .awaitingReady, .paused, .cutover, .retiring]
    let waits: [(String, RotationWait)] = [
      ("rotationOff", .rotationOff), ("notAtPrompt", .notAtPrompt("agent is working")), ("firstTurn", .firstTurn),
      ("sessionEnded", .sessionEnded), ("otherAutomation", .otherAutomation(.rotationInProgress)),
      ("backgroundProcesses", .backgroundProcesses([Ask.npm])),
    ]
    return [
      ("automationOff", Ask.rotation(RotationStatus(phase: .pending, reason: .context, automationOff: "The journal can't be read."))),
      ("automationOffRestart", Ask.rotation(RotationStatus(phase: .nominal, automationOff: "The handoff didn't finish — restart Corc to finish it."))),
      ("safePoint.lockOnly", safePoint(.backgroundProcesses([Ask.lockFile]), .context, false, nil)),
      ("safePoint.npmAndLock", safePoint(.backgroundProcesses([Ask.npm, Ask.lockFile]), .context, false, nil)),
      ("safePoint.firstTurn", safePoint(.firstTurn, .owner, false, nil)),
      ("safePoint.buildingHandoff", safePoint(nil, .contextFull, true, nil)),
      ("safePoint.keptWorking", safePoint(nil, .context, false, .keptWorkingAfterHandoff)),
      ("safePoint.awaitingPause", safePoint(.notAtPrompt("agent is working"), .owner, false, nil)),
      ("rotated", Ask.rotation(RotationStatus(phase: .rotated, reason: .context))),
      ("rotatedWithHandoff", Ask.rotation(RotationStatus(phase: .rotated, reason: .owner), hasHandoff: true)),
      ("movedToAccount", Ask.rotation(RotationStatus(phase: .rotated, reason: .usageLimit), identity: "Now on Codex.")),
      ("lock.rotation", Ask.inputLock),
      ("limit.handingOff", Ask.limit(.keepWorking)),
      ("limit.waitsWithNoChoice", Ask.limit(.waitAndResume, hasTarget: false)),
      ("limit.continued", Ask.limitContinued()),
      ("paused.versionUnknown", Ask.paused(.versionUnknown(.claude), provider: .claude)),
      ("paused.providerWritesOff", Ask.paused(.providerWritesOff(.codex))),
      ("paused.hooksOff", Ask.paused(nil, provider: .claude, hooksOff: "Claude's hooks are off in your settings.")),
      ("paused.relaunch", Ask.paused(nil, needsRelaunch: true)),
    ]
      + phases.map { ("running.\($0.rawValue)", Ask.rotation(RotationStatus(phase: $0, reason: .compaction))) }
      + waits.map { ("wait.\($0.0)", Ask.rotation(Ask.pending(.context, wait: $0.1))) }
  }

  func testStatusOnlyBannersNeverEnterTheFeed() throws {
    for (name, banner) in statusBanners {
      let banner = try XCTUnwrap(banner, "\(name): the fixture must make a banner")
      XCTAssertEqual(CorcAskFeed.asks(from: Ask.showing(banner)), [], name)
    }
  }

  func testAMessageThatClosedInAnEarlierRunNeverEntersTheFeed() {
    var sources = Ask.sources()
    sources.failedMessages = [
      AskFailedMessage(id: Ask.message, recipientName: "api", state: .failed, closedThisRun: false, sendAgain: .offered),
      AskFailedMessage(id: UUID(), recipientName: "web", state: .expired, closedThisRun: false, sendAgain: .offered),
    ]
    XCTAssertEqual(CorcAskFeed.asks(from: sources), [])
  }

  func testEmptySourcesHaveNoAsks() {
    XCTAssertEqual(CorcAskFeed.asks(from: Ask.sources([Ask.pane(), Ask.pane(Ask.web, "web")])), [])
  }
}
