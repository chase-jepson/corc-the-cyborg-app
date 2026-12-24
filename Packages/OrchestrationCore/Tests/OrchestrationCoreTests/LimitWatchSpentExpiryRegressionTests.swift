import AgentSignalsCore
import AgentStateCore
import CommandOSShell
import Foundation
import SessionAllocation
import SessionPaneCore
import XCTest
@testable import OrchestrationCore

final class LimitWatchSpentExpiryRegressionTests: XCTestCase {
  func testAnUnlabelledSpentResetEndsAtTheUsualTickAndNeverAddsAHandoff() {
    let reset = LimitWatchHarness.resetAt
    for stored in [false, true] {
      for previous in [UsageLimitWindow.weekly, .unknown] {
        for policy in LimitPolicy.allCases {
          for targetIsEarly in [false, true] {
            let pane = LimitWatchHarness(.codexPersonal)
            pane.codexWritesEnabled = true
            pane.canHandOffAutomatically = true
            if stored {
              let key = UsageWindowKey(subscription: .codexPersonal, window: previous, resetsAt: reset)
              pane.relaunch(carrying: nil, at: LimitWatchHarness.hitAt, spentKeys: [key])
            } else {
              pane.ranOneTurn()
              pane.hitsTheLimit(window: previous, resetsAt: reset)
              pane.advance(by: 1)
              pane.send(.promptSubmitted(promptID: "owner-retry", markers: []))
              pane.advance(by: 1)
            }
            pane.policy = policy
            if targetIsEarly { pane.target = LimitWatchHarness.claudeTarget }
            let window: UsageLimitWindow = previous == .unknown ? .weekly : .unknown
            let hit = UsageLimitHit(subscription: .codexPersonal, window: window, resetsAt: reset, observedAt: pane.now)
            pane.send(.turnFailed(TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(hit))))
            func status() -> String {
              let buttons = pane.banner?.buttons.map(\.title).joined(separator: ",") ?? ""
              return "wait=\(pane.watch.isWaiting),handoffs=\(pane.handOffs.count),buttons=[\(buttons)]"
            }
            let early = status()
            pane.tick(at: reset.addingTimeInterval(60))
            let due = status()
            if !targetIsEarly { pane.target = LimitWatchHarness.claudeTarget }
            pane.tick(at: reset.addingTimeInterval(90))
            print("SIGNED ACTIONS stored=\(stored) previous=\(previous) policy=\(policy) earlyTarget=\(targetIsEarly) | \(early) | \(due) | \(status())")
            XCTAssertEqual(pane.typedContinues, 0)
            XCTAssertEqual(pane.handOffs.count, policy == .keepWorking && targetIsEarly ? 1 : 0)
            if policy != .ask { XCTAssertFalse(pane.watch.isWaiting) }
          }
        }
      }
    }
  }

  func testSpentReceiptCannotStartAHandoffAfterTheContinueWouldHaveEndedItsWait() {
    let reset = LimitWatchHarness.resetAt
    let key = UsageWindowKey(subscription: .codexPersonal, window: .fiveHour, resetsAt: reset)
    for spent in [false, true] {
      for targetIsEarly in [false, true] {
        let pane = LimitWatchHarness(.codexPersonal)
        pane.policy = .keepWorking
        pane.codexWritesEnabled = true
        pane.canHandOffAutomatically = true
        if targetIsEarly { pane.target = LimitWatchHarness.claudeTarget }
        pane.relaunch(carrying: nil, at: LimitWatchHarness.hitAt, spentKeys: spent ? [key] : [])
        pane.failsOnTheLimit(window: .fiveHour, resetsAt: reset)
        if targetIsEarly {
          XCTAssertEqual(pane.handOffs, [LimitWatchHarness.claudeTarget])
          XCTAssertEqual(pane.typedContinues, 0)
          continue
        }
        pane.tick(at: reset.addingTimeInterval(60))
        XCTAssertEqual(pane.typedContinues, spent ? 0 : 1)
        XCTAssertTrue(pane.handOffs.isEmpty)
        pane.target = LimitWatchHarness.claudeTarget
        pane.tick(at: reset.addingTimeInterval(90))
        XCTAssertTrue(pane.handOffs.isEmpty, "a stored receipt must not open a later handoff; spent=\(spent)")
      }
    }
  }

  func testClosingAReceiptOnlyPaneKeepsAnUnrelatedWaitInMemory() throws {
    let now = LimitWatchHarness.hitAt
    let unrelated = LimitWatchConversation(agentID: AgentID(UUID()), conversationID: "unrelated", subscription: .codexPersonal)
    let closing = LimitWatchConversation(agentID: AgentID(UUID()), conversationID: "closing", subscription: .codexPersonal)
    let pane = LimitWatchHarness(.codexPersonal)
    pane.ranOneTurn()
    pane.hitsTheLimit(resetsAt: nil)
    pane.ownerTypes()
    let wait = try XCTUnwrap(pane.watch.carriedWait)
    let saved = LimitWatchSavedWait(conversation: unrelated, wait: wait, savedAt: now)
    let spent = try XCTUnwrap(LimitWatchSpentReset(conversation: closing, key: UsageWindowKey(
      subscription: .codexPersonal, window: .weekly, resetsAt: LimitWatchHarness.weeklyResetAt)))
    let waits = LimitWatchWaits([saved], spentResets: [spent], now: now)
    let after = try XCTUnwrap(waits.closing(closing, live: [], at: saved.expiresAt.addingTimeInterval(1)))
    XCTAssertEqual(after.entries.count, 1, "a receipt-only close must preserve an unrelated in-memory wait")
    XCTAssertEqual(after.entries.first?.wait.ownerInputAt, wait.ownerInputAt)
    XCTAssertTrue(after.spentResets.isEmpty)
  }

  func testReceiptFollowsAnAdoptedWaitAndKeepsItsHandoffManual() throws {
    let reset = LimitWatchHarness.resetAt
    let key = UsageWindowKey(subscription: .codexPersonal, window: .fiveHour, resetsAt: reset)
    let first = LimitWatchHarness(.codexPersonal)
    first.codexWritesEnabled = true
    first.relaunch(carrying: nil, at: LimitWatchHarness.hitAt, spentKeys: [key])
    first.failsOnTheLimit(window: .fiveHour, resetsAt: reset)
    let carried = try XCTUnwrap(first.watch.carriedWait)
    for targetIsReady in [false, true] {
      let pane = LimitWatchHarness(.codexPersonal)
      pane.policy = .keepWorking
      pane.codexWritesEnabled = true
      pane.canHandOffAutomatically = true
      if targetIsReady { pane.target = LimitWatchHarness.claudeTarget }
      pane.relaunch(carrying: carried, at: first.now, spentKeys: [key])
      pane.tick(at: reset.addingTimeInterval(60))
      XCTAssertEqual(pane.typedContinues, 0)
      XCTAssertTrue(pane.handOffs.isEmpty)
      if targetIsReady { XCTAssertTrue(pane.banner?.buttons.contains { $0.action == .handOffNow } == true) }
    }
  }

  func testReceiptOnlyFutureResetIsSpentAcrossAnotherReload() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let project = ProjectContext(name: "sample", url: directory)
    let agent = AgentRef(agentID: AgentID(UUID()), generation: Generation(rawValue: 2)!)
    let record = AgentSessionRecord(id: UUID(), subscription: .codexPersonal, model: "test", project: project,
      conversation: AgentConversation(sessionID: "future-reset", startedAt: LimitWatchHarness.hitAt),
      agent: agent, resumesConversation: true)
    let conversation = try XCTUnwrap(LimitWatchConversation(record))
    let oldReset = LimitWatchHarness.weeklyResetAt
    let nextReset = oldReset.addingTimeInterval(7_200)
    let oldReceipts = Set((0..<300).compactMap { index in
      LimitWatchSpentReset(conversation: conversation, key: UsageWindowKey(subscription: .codexPersonal,
        window: .weekly, resetsAt: oldReset.addingTimeInterval(Double(-index) * 7_200)))
    })
    XCTAssertEqual(oldReceipts.count, 300)
    let store = LimitWatchWaitStore(folder: directory)
    try store.save(LimitWatchWaits(spentResets: oldReceipts, now: LimitWatchHarness.hitAt))
    // The CLI stamped this limit before its reset, but the App receives it after Continue is due.
    // Both reloads move forward in time. Neither has a pending wait when the report arrives.
    let reportedAt = nextReset.addingTimeInterval(-60)
    let hit = UsageLimitHit(subscription: .codexPersonal, window: .weekly, resetsAt: nextReset, observedAt: reportedAt)
    let failure = TurnFailure(error: "usage_limit_exceeded", kind: .usageLimit(hit))
    for (offset, expectedContinues) in [(60.0, 1), (90.0, 0)] {
      let now = nextReset.addingTimeInterval(offset)
      let loaded = store.load(now: now)
      XCTAssertNil(loaded.problem)
      XCTAssertNil(loaded.waits.adoptable(for: record))
      let pane = LimitWatchHarness(.codexPersonal)
      pane.codexWritesEnabled = true
      pane.relaunch(carrying: nil, at: now, spentKeys: loaded.waits.spentKeys(for: record))
      let previous = pane.watch
      pane.send(.turnFailed(failure), at: reportedAt)
      XCTAssertEqual(pane.typedContinues, expectedContinues)
      XCTAssertTrue(pane.handOffs.isEmpty)
      if let next = loaded.waits.noting(pane.watch, after: previous, of: conversation, state: pane.machine.state, at: now) {
        try store.save(next)
      }
      let persisted = store.load(now: now)
      XCTAssertNil(persisted.problem)
      let keys = Set(persisted.waits.spentKeys(for: record))
      XCTAssertEqual(keys.count, 301)
      XCTAssertTrue(keys.isSuperset(of: oldReceipts.map(\.key)))
      XCTAssertTrue(keys.contains(UsageWindowKey(subscription: .codexPersonal, window: .weekly, resetsAt: nextReset)))
    }
  }

  func testManySpentResetsInOneConversationDoNotUnblockAnOldWindow() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let project = ProjectContext(name: "sample", url: directory)
    let agent = AgentRef(agentID: AgentID(UUID()), generation: Generation(rawValue: 2)!)
    let record = AgentSessionRecord(id: UUID(), subscription: .codexPersonal, model: "test", project: project,
      conversation: AgentConversation(sessionID: "many-resets", startedAt: LimitWatchHarness.hitAt),
      agent: agent, resumesConversation: true)
    let conversation = try XCTUnwrap(LimitWatchConversation(record))
    let reset = LimitWatchHarness.weeklyResetAt
    let receipts = Set((0..<300).compactMap { index in
      LimitWatchSpentReset(conversation: conversation, key: UsageWindowKey(subscription: .codexPersonal,
        window: .weekly, resetsAt: reset.addingTimeInterval(Double(-index) * 7_200)))
    })
    XCTAssertEqual(receipts.count, 300)
    let store = LimitWatchWaitStore(folder: directory)
    try store.save(LimitWatchWaits(spentResets: receipts, now: LimitWatchHarness.hitAt))
    let loaded = store.load(now: reset)
    XCTAssertNil(loaded.problem)
    XCTAssertEqual(loaded.waits.spentKeys(for: record).count, 300)
    for (label, due, expected) in [
      ("spent R", reset, 0),
      ("independent R+2h", reset.addingTimeInterval(7_200), 1),
    ] {
      let pane = LimitWatchHarness(.codexPersonal)
      pane.codexWritesEnabled = true
      pane.ranOneTurn()
      pane.relaunch(carrying: loaded.waits.adoptable(for: record), at: LimitWatchHarness.hitAt,
        spentKeys: loaded.waits.spentKeys(for: record))
      pane.advance(by: 60)
      let previous = pane.watch
      pane.failsOnTheLimit(window: .weekly, resetsAt: due)
      let pending = pane.watch
      let beforeTick = loaded.waits.noting(pending, after: previous, of: conversation,
        state: pane.machine.state, at: pane.now) ?? loaded.waits
      pane.tick(at: due.addingTimeInterval(60))
      if expected == 1 {
        XCTAssertNotNil(beforeTick.adoptable(for: record))
        let afterTick = try XCTUnwrap(beforeTick.noting(pane.watch, after: pending, of: conversation,
          state: pane.machine.state, at: pane.now))
        try store.save(afterTick)
        let reloaded = store.load(now: pane.now)
        XCTAssertNil(reloaded.problem)
        XCTAssertNil(reloaded.waits.adoptable(for: record))
        XCTAssertEqual(reloaded.waits.spentKeys(for: record).count, 301)
        XCTAssertTrue(reloaded.waits.spentKeys(for: record).contains(
          UsageWindowKey(subscription: .codexPersonal, window: .weekly, resetsAt: due)))
      }
      pane.tick(at: due.addingTimeInterval(90))
      XCTAssertEqual(pane.typedContinues, expected, label)
      XCTAssertTrue(pane.handOffs.isEmpty, label)
    }
  }

  func testSpentResetSurvivesExpiredSavedWaitSelection() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let project = ProjectContext(name: "sample", url: directory)
    let agent = AgentRef(agentID: AgentID(UUID()), generation: Generation(rawValue: 2)!)
    let record = AgentSessionRecord(id: UUID(), subscription: .codexPersonal, model: "test", project: project,
      conversation: AgentConversation(sessionID: "private-test", startedAt: LimitWatchHarness.hitAt),
      agent: agent, resumesConversation: true)
    let conversation = try XCTUnwrap(LimitWatchConversation(record))
    let reset = LimitWatchHarness.weeklyResetAt
    let original = LimitWatchHarness(.codexPersonal)
    original.codexWritesEnabled = true
    original.ranOneTurn()
    original.hitsTheLimit(window: .weekly, resetsAt: reset)
    original.advance(by: 60)
    original.send(.promptSubmitted(promptID: "retry", markers: []))
    original.failsOnTheLimit(window: .weekly, resetsAt: nil)
    original.ownerTypes()
    let carried = try XCTUnwrap(original.watch.carriedWait)
    XCTAssertEqual(carried.resumed.count, 1)
    XCTAssertNotNil(carried.ownerInputAt)
    let expiry = carried.hit.observedAt.addingTimeInterval(LimitWatchWaits.keptPastReset)
    XCTAssertLessThan(expiry, reset)
    let saved = try XCTUnwrap(LimitWatchWaits(now: original.now).noting(carried, of: conversation,
      state: original.machine.state, at: original.now))
    let store = LimitWatchWaitStore(folder: directory)
    try store.save(saved)
    XCTAssertTrue(String(decoding: try Data(contentsOf: store.fileURL), as: UTF8.self).contains(#""schemaVersion":2"#))
    XCTAssertEqual(saved.spentResets.count, 1)
    for route in ["open", "pruned", "loaded"] {
      for phase in ["before", "at", "after"] {
        let when = expiry.addingTimeInterval(phase == "before" ? -1 : phase == "at" ? 0 : 1)
        let selected: LimitWatchWaits
        switch route {
        case "open": selected = saved
        case "pruned": selected = saved.pruned(now: when) ?? saved
        default:
          let loaded = store.load(now: when)
          XCTAssertNil(loaded.problem)
          selected = loaded.waits
        }
        for next in ["same", "distinct"] {
          let wait = selected.adoptable(for: record)
          let pane = LimitWatchHarness(.codexPersonal)
          pane.codexWritesEnabled = true
          pane.ranOneTurn()
          pane.relaunch(carrying: wait, at: when, spentKeys: selected.spentKeys(for: record))
          let shown = pane.banner != nil
          let adopted = pane.watch.isAdopted
          let heldInput = pane.watch.carriedWait?.ownerInputAt != nil
          let spent = pane.watch.carriedWait?.resumed.count ?? 0
          let retainsWait = route == "open" || phase == "before"
          XCTAssertEqual(adopted, retainsWait)
          XCTAssertEqual(heldInput, retainsWait, "the old owner guard stays only with the unpruned wait")
          let due = reset.addingTimeInterval(next == "same" ? 0 : 7200)
          pane.advance(by: 60)
          pane.failsOnTheLimit(window: .weekly, resetsAt: due)
          let freshShown = pane.banner != nil
          pane.tick(at: due.addingTimeInterval(60))
          pane.tick(at: due.addingTimeInterval(90))
          print("PARITY route=\(route) phase=\(phase) next=\(next) selected=\(wait != nil) adopted=\(adopted) guard=\(heldInput) spent=\(spent) banner=\(shown) freshBanner=\(freshShown) continue=\(pane.typedContinues) handOff=\(pane.handOffs.count)")
          XCTAssertEqual(pane.typedContinues, next == "same" ? 0 : 1, "route=\(route) phase=\(phase) next=\(next)")
          XCTAssertEqual(pane.handOffs.count, 0)
        }
      }
    }
    // The first load prunes the no-reset wait; two orderly saves and reloads must still carry R.
    var roundTrip = store.load(now: expiry)
    XCTAssertNil(roundTrip.problem)
    XCTAssertTrue(roundTrip.waits.isEmpty)
    for _ in 0..<2 {
      try store.save(roundTrip.waits)
      roundTrip = store.load(now: expiry)
      XCTAssertNil(roundTrip.problem)
      XCTAssertEqual(roundTrip.waits.spentKeys(for: record).count, 1)
    }
    let lateHit = UsageLimitHit(subscription: .codexPersonal, window: .weekly,
      resetsAt: reset, observedAt: reset.addingTimeInterval(-60))
    let lateClock = ResumeClock(wall: reset.addingTimeInterval(3_600), awake: 0)
    let typing = ResumeCapabilities(codexWritesEnabled: true, codexLimitContinue: true)
    let unguardedLate = ResumeSchedule()
      .waiting(for: lateHit, capabilities: typing, policy: .waitAndResume, jitterUnit: 0, at: lateClock)
    XCTAssertEqual(unguardedLate.tick(at: lateClock, quota: nil, capabilities: typing).step, .typeContinue)
    let lateSchedule = ResumeSchedule(resumed: roundTrip.waits.spentKeys(for: record))
      .waiting(for: lateHit, capabilities: typing, policy: .waitAndResume, jitterUnit: 0, at: lateClock)
    XCTAssertEqual(lateSchedule.tick(at: lateClock, quota: nil, capabilities: typing).step, .resumed,
      "a report stamped before R can arrive after the wall clock passes R")
    for (label, due, expected) in [("same", reset, 0), ("distinct", reset.addingTimeInterval(7200), 1)] {
      let pane = LimitWatchHarness(.codexPersonal)
      pane.codexWritesEnabled = true
      pane.ranOneTurn()
      pane.relaunch(carrying: roundTrip.waits.adoptable(for: record), at: expiry,
        spentKeys: roundTrip.waits.spentKeys(for: record))
      pane.advance(by: 60)
      pane.failsOnTheLimit(window: .weekly, resetsAt: due)
      pane.tick(at: due.addingTimeInterval(60))
      pane.tick(at: due.addingTimeInterval(90))
      XCTAssertEqual(pane.typedContinues, expected, "second persisted roundtrip: \(label)")
      XCTAssertTrue(pane.handOffs.isEmpty)
    }
    XCTAssertTrue(roundTrip.waits.spentKeys(for: AgentSessionRecord(
      id: UUID(), subscription: .codexWork, model: "test", project: project,
      conversation: record.conversation, agent: agent, resumesConversation: true)).isEmpty)
    XCTAssertTrue(roundTrip.waits.spentKeys(for: AgentSessionRecord(
      id: UUID(), subscription: .codexPersonal, model: "test", project: project,
      conversation: AgentConversation(sessionID: "other", startedAt: LimitWatchHarness.hitAt),
      agent: agent, resumesConversation: true)).isEmpty)
    XCTAssertTrue(roundTrip.waits.spentKeys(for: AgentSessionRecord(
      id: UUID(), subscription: .codexPersonal, model: "test", project: project,
      conversation: record.conversation,
      agent: AgentRef(agentID: AgentID(UUID()), generation: Generation(rawValue: 2)!),
      resumesConversation: true)).isEmpty)
    XCTAssertTrue(roundTrip.waits.spentKeys(for: AgentSessionRecord(
      id: UUID(), subscription: .codexPersonal, model: "test", project: project,
      conversation: record.conversation, agent: agent, resumesConversation: false)).isEmpty,
      "a fresh launch does not inherit a previous conversation's receipt")
    let dropped = try XCTUnwrap(saved.noting(nil, of: conversation, state: .atPrompt(since: original.now), at: original.now))
    XCTAssertTrue(dropped.entries.isEmpty)
    XCTAssertEqual(dropped.spentKeys(for: record).count, 1)
    try store.save(dropped)
    XCTAssertEqual(store.load(now: expiry).waits.spentKeys(for: record).count, 1)
    let many = (0..<40).map { index in
      LimitWatchSavedWait(conversation: LimitWatchConversation(agentID: agent.agentID,
        conversationID: "eviction-\(index)", subscription: .codexPersonal), wait: carried,
        savedAt: original.now)
    }
    let capped = LimitWatchWaits(many, now: original.now)
    XCTAssertEqual(capped.entries.count, 32)
    XCTAssertEqual(capped.spentResets.count, 40, "wait selection must not evict denial proof")
    XCTAssertNil(roundTrip.waits.closing(conversation, live: [record], at: expiry))
    let closed = try XCTUnwrap(roundTrip.waits.closing(conversation, live: [], at: expiry))
    XCTAssertTrue(closed.spentKeys(for: record).isEmpty)
  }
}
