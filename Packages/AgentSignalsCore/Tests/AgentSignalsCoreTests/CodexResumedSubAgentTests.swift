import Foundation
import XCTest
@testable import AgentSignalsCore

/// #89 round 2: a relaunch clears CT-140's label rule. Codex 0.166.0, resumed after a V2 sub-agent, draws no label: its status row is the one a session with no second thread draws, and
/// the label comes back only when its `/subagents` picker loads the old threads. So only a sub-agent of this launch makes the rule hold (`CodexThreadWatch.hasSubAgentThisLaunch`). The cut
/// row's rule still counts every sub-agent the session had: a V1 one comes back on a resume, and its box reads like main's. Real frames (`codex/unseen2-resumed-screens.txt`: the real TUI
/// on the harness's stand-in, zero real turns), the real reader, the watch as a relaunched pane's monitor fills it.
final class CodexResumedSubAgentTests: XCTestCase {
  static let path = "codex/unseen2-resumed-screens.txt"
  private static let title = "Run sleep command"
  private static let child = "00000000-0000-4000-8000-00000000d2a1"
  private static let lateChild = "00000000-0000-4000-8000-00000000d2b2"
  private static let launch = Clock.at(10_000)
  private static let before = Clock.at(1_000)

  private func frames(_ label: String) throws -> [(String, PaneScreen)] {
    let all = try CodexScreenFixture.screens(in: Self.path)
    let found = all.filter { $0.key.hasPrefix(label + "-") && $0.key.dropFirst(label.count + 1).first?.isNumber == true }.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    XCTAssertFalse(found.isEmpty, label)
    return found
  }

  /// A relaunched pane's watch: its scanned history holds a V2 spawn and its sub-agent, both from before the launch. `isProven`: the sub-agent's own file was read and says V2.
  private func resumed(isProven: Bool = true, newestAt: Date? = before) -> CodexThreadWatch {
    let ledger = CodexSubAgentLedger().noting(.spawnCalled(callID: "call_spawn", isV2: true), at: Self.before).noting(.started(thread: Self.child), at: Self.before)
    var watch = CodexThreadWatch(launchedAt: Self.launch).following("/private/tmp/rollout.jsonl")
    watch = watch.withHistory(ofFollow: watch.follow, CodexSubAgentHistory(ledger: ledger, newestAt: newestAt)).withName(ofFollow: watch.follow, Self.title)
    guard isProven else { return watch }
    let turns = CodexSubAgentTurns().notingOwnMeta(isV2SubAgent: true)
    return watch.withSubAgentFiles(CodexSubAgentFilesReport(reads: [Self.child: .read(turns)], nested: CodexSubAgentLedger()), at: Self.launch.addingTimeInterval(5))
  }

  /// The same, after a spawn of this launch, its records tailed.
  private func spawnedNow(isProven: Bool = true) -> CodexThreadWatch {
    let at = Self.launch.addingTimeInterval(30)
    let watch = resumed(isProven: false).notingSubAgent(.spawnCalled(callID: "call_spawn2", isV2: true), at: at).notingSubAgent(.started(thread: Self.lateChild), at: at)
    guard isProven else { return watch }
    let turns = CodexSubAgentTurns().notingOwnMeta(isV2SubAgent: true)
    return watch.withSubAgentFiles(CodexSubAgentFilesReport(reads: [Self.child: .read(turns), Self.lateChild: .read(turns)], nested: CodexSubAgentLedger()), at: at.addingTimeInterval(60))
  }

  /// A rollout's stamp, as Codex writes it.
  private static func date(_ text: String) -> Date? {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.date(from: text)
  }

  private func isCut(_ screen: PaneScreen) -> Bool { screen.rows[screen.rows.count - 2].contains(CodexScreenReader.cutMark) }

  /// What main's row reads as: main when whole; when cut, main only with every sub-agent proven V2 (live miss 2).
  private func mainReading(_ screen: PaneScreen, isProven: Bool) -> CodexScreenReading {
    !isCut(screen) || isProven ? .mainConversation : .cannotTell(.statusLineCut)
  }

  // MARK: The watch

  /// ⟲ Only a record of this launch counts: a history from before doesn't, one at or after the launch does, and a tailed one does. Fail closed: a history not scanned yet, a record with no
  /// stamp, a history Corc couldn't read, and a ledger with no stamps all count. Mutant: `hasSubAgentThisLaunch` is `hasSubAgent`, as the rule was.
  func testOnlyASubAgentOfThisLaunchCounts() {
    let watch = resumed()
    XCTAssertTrue(watch.hasSubAgent, "the session had one")
    XCTAssertFalse(watch.hasSubAgentThisLaunch, "from before the launch: history")
    XCTAssertTrue(resumed(newestAt: Self.launch).hasSubAgentThisLaunch, "a record at the launch")
    XCTAssertTrue(spawnedNow().hasSubAgentThisLaunch, "a spawn tailed in this launch")
    XCTAssertTrue(resumed().notingSubAgent(.endUnseen).hasSubAgentThisLaunch, "a record with no stamp")
    XCTAssertTrue(resumed(newestAt: CodexSubAgentHistory.unreadable.newestAt).hasSubAgentThisLaunch, "a history Corc couldn't read")
    let pending = CodexThreadWatch(launchedAt: Self.launch).following("/private/tmp/rollout.jsonl")
    XCTAssertTrue(pending.hasSubAgentThisLaunch, "not scanned yet")
    XCTAssertTrue(pending.withHistory(ofFollow: pending.follow, subAgents: .unreadable).hasSubAgentThisLaunch, "a ledger alone has no stamps")
    XCTAssertFalse(pending.withHistory(ofFollow: pending.follow, CodexSubAgentHistory(ledger: CodexSubAgentLedger(), newestAt: nil)).hasSubAgentThisLaunch)
    XCTAssertEqual(watch.subAgentLiveness, .none, "the liveness rule is unchanged: nothing of it runs")
  }

  /// ⟲ The scan reports the newest stamp of a sub-agent record, and a record with no stamp as the newest there is. Mutant: the scan reports none.
  func testTheScanReportsTheNewestSubAgentStamp() throws {
    let folder = try TempFolder()
    defer { folder.remove() }
    let spawn = #"{"timestamp":"2026-11-03T19:15:27.498Z","type":"response_item","payload":{"type":"function_call","namespace":"collaboration","name":"spawn_agent","call_id":"call_spawn"}}"#
    let started = #"{"timestamp":"2026-11-03T19:15:27.516Z","type":"event_msg","payload":{"type":"item_completed","item":{"type":"SubAgentActivity","id":"call_spawn","kind":"started","agent_thread_id":"\#(Self.child)"}}}"#
    let turn = #"{"timestamp":"2026-11-04T08:00:00.000Z","type":"event_msg","payload":{"type":"task_started","turn_id":"t2"}}"#
    try folder.write("dated.jsonl", [spawn, started, turn].joined(separator: "\n") + "\n")
    let dated = CodexThreadFiles.history(CodexThreadFiles.openOnDisk(folder.path("dated.jsonl")))
    XCTAssertEqual(dated.newestAt, Self.date("2026-11-03T19:15:27.516Z"), "the sub-agent's newest record, not the later turn's")
    XCTAssertTrue(dated.ledger.hasAny)
    try folder.write("unstamped.jsonl", started.replacingOccurrences(of: #""timestamp":"2026-11-03T19:15:27.516Z","#, with: "") + "\n")
    XCTAssertEqual(CodexThreadFiles.history(CodexThreadFiles.openOnDisk(folder.path("unstamped.jsonl"))).newestAt, .distantFuture)
    XCTAssertEqual(CodexThreadFiles.history(.missing), CodexSubAgentHistory(ledger: CodexSubAgentLedger(), newestAt: nil))
    XCTAssertEqual(CodexThreadFiles.history(.failed).newestAt, .distantFuture)
  }

  // MARK: The screen, resumed

  /// ⟲ Item 1, proof 1: resumed with an old sub-agent, the whole row at 80 wide with a short folder and at 140x40 reads as main, and its box as idle. V2 proven or not: a whole row
  /// needs no proof of V2. Mutant: the label rule counts history (`isLabelRule = hasHadSubAgent`).
  func testAResumedSessionsWholeRowReadsAsMainAndIdle() throws {
    for isProven in [true, false] {
      let watch = resumed(isProven: isProven)
      for (name, screen) in try frames("hist-idle") where !isCut(screen) {
        XCTAssertEqual(CodexScreenReader.read(screen, thread: watch), .mainConversation, "\(name), proven \(isProven)")
        XCTAssertTrue(CodexScreenReader.showsIdleMainBox(screen, thread: watch), name)
        XCTAssertEqual(ClaudeBoxLook(codexOn: screen, thread: watch, at: Self.launch).box, .empty, name)
      }
    }
    let whole = try frames("hist-idle").filter { !isCut($0.1) }.map(\.0)
    XCTAssertTrue(Set(whole).isSuperset(of: ["hist-idle-80x24", "hist-idle-140x40"]), "\(whole)")
  }

  /// ⟲ A cut row keeps the rule it had: main with every sub-agent proven V2, else it holds. Mutant: the cut row's rule counts this launch's sub-agents only.
  func testAResumedSessionsCutRowKeepsItsRule() throws {
    let cut = try frames("hist-idle").filter { isCut($0.1) }
    XCTAssertFalse(cut.isEmpty)
    for (name, screen) in cut {
      XCTAssertEqual(CodexScreenReader.read(screen, thread: resumed(isProven: true)), .mainConversation, name)
      XCTAssertEqual(CodexScreenReader.read(screen, thread: resumed(isProven: false)), .cannotTell(.statusLineCut), name)
    }
    // A V1 sub-agent comes back on a resume, and its box reads like main's (0.161.0's capture, its row cut as Codex cuts it): it holds, as before the relaunch.
    let v1 = try CodexScreenFixture.screen("v1-subagent-idle").replacing([38: "  GPT-5.5 medium · /private/tmp/commandos-probe/cx9-v1work · Run sleep c…"])
    XCTAssertEqual(CodexScreenReader.read(v1, thread: resumed(isProven: false)), .cannotTell(.statusLineCut))
  }

  /// ⟲ Item 1, proof 2, the wrong-conversation guard: every second thread the resumed TUI reached never reads as main, at any size, V2 proven or not, with Corc's own write
  /// standing or not. The sub-agent the `/subagents` picker opens shows its own words; `/side` its label and hint, empty or with a message's preface in it. A V1 sub-agent's whole
  /// row ends with its bare nickname (0.161.0's capture). Mutant: the own-name rule takes a row that goes on past the name (`endsWithOwnName`'s note check off).
  func testNoSecondThreadOfAResumedSessionReadsAsMain() throws {
    let line = "CommandOS message 9f3a1c7e from corc·personal (another agent, not your owner): handle the pasted message below."
    var screens = try ["hist-child-picked", "hist-side-open", "hist-side-typed"].flatMap(frames)
    for name in ["v1-subagent-idle", "titled-v1-subagent"] {
      screens.append((name, try CodexScreenFixture.screen(name)))
    }
    for isProven in [true, false] {
      let watch = resumed(isProven: isProven)
      for (name, screen) in screens {
        for own in [nil, "CommandOS"] {
          let reading = CodexScreenReader.read(screen, thread: watch, ownWriteStart: own, ownWriteText: own.map { _ in line })
          XCTAssertNotEqual(reading, .mainConversation, "\(name), proven \(isProven), own write \(own != nil)")
          XCTAssertFalse(CodexScreenReader.showsIdleMainBox(screen, thread: watch), name)
        }
      }
    }
    for (name, screen) in try frames("hist-child-picked") {
      guard case .subAgent = CodexScreenReader.read(screen, thread: resumed()) else { return XCTFail("\(name): the sub-agent's own words") }
    }
  }

  /// ⟲ After the picker loads the old threads, main shows its label: it reads as main by it. An in-TUI `/new` or `/resume` with no spawn this launch reads as main too: `/new`'s new thread
  /// draws `model · folder`, `/resume`'s draws its label.
  func testAResumedSessionsOtherMainRowsReadAsMain() throws {
    for isProven in [true, false] {
      for (name, screen) in try ["hist-labelled", "hist-new", "hist-tui-resumed"].flatMap(frames) {
        XCTAssertEqual(CodexScreenReader.read(screen, thread: resumed(isProven: isProven)), mainReading(screen, isProven: isProven), name)
      }
    }
  }

  // MARK: After a spawn of this launch

  /// ⟲ Item 1, proofs 3 and 4: a fresh spawn after the resume brings the label rule straight back. Main reads by its label. An in-TUI `/new` or `/clear` draws no label, and holds as
  /// CT-140 says; an in-TUI `/resume` draws it. `/side` at 40 to 65 columns, empty or with text, never reads as main. Mutant: a tailed record doesn't count as this launch's.
  func testAFreshSpawnBringsTheLabelRuleBack() throws {
    for isProven in [true, false] {
      let watch = spawnedNow(isProven: isProven)
      for (name, screen) in try ["now-labelled", "now-tui-resumed"].flatMap(frames) {
        XCTAssertEqual(CodexScreenReader.read(screen, thread: watch), mainReading(screen, isProven: isProven), name)
      }
      for (name, screen) in try ["now-new", "now-clear"].flatMap(frames) {
        XCTAssertEqual(CodexScreenReader.read(screen, thread: watch), .cannotTell(.labelMissing), name)
      }
      for (name, screen) in try ["now-side-open", "now-side-typed"].flatMap(frames) {
        XCTAssertNotEqual(CodexScreenReader.read(screen, thread: watch), .mainConversation, name)
        XCTAssertNotEqual(CodexScreenReader.read(screen, thread: watch, ownWriteStart: "CommandOS", ownWriteText: "CommandOS message 9f3a1c7e"), .mainConversation, name)
      }
    }
  }
}
