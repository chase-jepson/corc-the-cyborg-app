import CommandOSShell
import Foundation
import SessionAllocation
import XCTest

@testable import CorcAnswerCore

/// Records every cue in order, as strings.
@MainActor
final class RecordingPanel: CorcAnswerCues, CorcKeyFocusing {
  var log: [String] = []
  func userEngaged() { log.append("engaged") }
  func userDisengaged() { log.append("disengaged") }
  func helpSearching(_ isSearching: Bool) { log.append("help:\(isSearching)") }
  func modelWaitStarted() { log.append("wait") }
  func answerAppeared(wordCount: Int) { log.append("answer:\(wordCount)") }
  func cannotAnswer() { log.append("cannot") }
  func takeKeyFocus() { log.append("takeKey") }
  func questionFieldBlurred() { log.append("blur") }
  func resignKeyFocus() { log.append("resignKey") }
}

/// A runner whose answers the test releases by hand, one per question.
@MainActor
final class HeldRunner: CorcQuestionRunning {
  var held: [String: CheckedContinuation<CorcAnswer, Never>] = [:]
  var asked: [String] = []
  var cancelCount = 0
  var gitFolder: String?
  var isLive = true
  var names: [Int: String] = [2: "api"]

  func prepare() async -> CorcAskInputs {
    CorcAskInputs(
      accounts: [],
      counts: CorcCounts(
        panes: [], openAsks: [], usage: [], readiness: ProviderReadiness(accounts: [:]),
        settings: CorcSettingsState(
          rotation: .ask, limitPolicy: .ask, isMessagesOn: true, isWaitingAlertsOn: true, isUsageOn: true)),
      places: CorcPlaces(
        dataFolder: URL(fileURLWithPath: "/private/tmp/x"), homeFolder: URL(fileURLWithPath: "/private/tmp"),
        openProjectFolders: [], defaultClaudeConfigHome: nil, baseEnvironment: [:]),
      paneNames: names)
  }

  func answer(_ question: CorcQuestion, with inputs: CorcAskInputs) async -> CorcAnswer {
    asked.append(question.text)
    return await withCheckedContinuation { held[question.text] = $0 }
  }

  func gitRepositoryFolder(_ inputs: CorcAskInputs) -> String? { gitFolder }
  func cancel() { cancelCount += 1 }

  func release(_ text: String, _ answer: CorcAnswer) {
    held.removeValue(forKey: text)?.resume(returning: answer)
  }
}

@MainActor
final class CorcQuestionFlowTests: XCTestCase {
  private var panel = RecordingPanel()
  private var runner = HeldRunner()
  private var sounds: [String] = []

  private func makeFlow(topics: Set<String> = ["data-locations", "rotation"]) -> CorcQuestionFlow {
    panel = RecordingPanel()
    runner = HeldRunner()
    sounds = []
    let recorder = self
    return CorcQuestionFlow(
      runner: runner, cues: panel, hasTopic: { topics.contains($0) },
      playAnswerReady: { recorder.sounds.append("ready") }, playCallFailed: { recorder.sounds.append("failed") })
  }

  /// Waits (bounded) until `condition` holds.
  private func until(_ what: String, _ condition: () -> Bool) async {
    for _ in 0..<400 {
      if condition() { return }
      try? await Task.sleep(for: .milliseconds(5))
    }
    XCTFail("timed out waiting for \(what)")
  }

  private func reply(_ text: String, topics: [String] = []) -> CorcAnswer {
    .answered(CorcReply(text: text, topicIDs: topics), by: .claude)
  }

  func testAnEmptyFieldSendsNothing() async {
    let flow = makeFlow()
    flow.draft = "   "
    XCTAssertFalse(flow.submit())
    try? await Task.sleep(for: .milliseconds(50))
    XCTAssertEqual(flow.phase, .idle)
    XCTAssertTrue(runner.asked.isEmpty)
    XCTAssertTrue(panel.log.isEmpty)
  }

  func testMarkedOnlyQuestionKeepsCloseStateBusyWithoutSending() async {
    let flow = makeFlow()
    flow.compositionChanged(true)
    XCTAssertEqual(flow.draft, "")
    XCTAssertTrue(flow.hasPendingComposition)
    XCTAssertTrue(flow.isTypingOrWaiting, "both click and deactivation must see marked-only text as busy")
    XCTAssertFalse(flow.submit())
    try? await Task.sleep(for: .milliseconds(20))
    XCTAssertEqual(flow.phase, .idle)
    XCTAssertTrue(runner.asked.isEmpty)
    flow.compositionChanged(false)
    XCTAssertFalse(flow.hasPendingComposition)
    XCTAssertFalse(flow.isTypingOrWaiting)
    flow.draft = "é"
    flow.draftChanged()
    XCTAssertTrue(flow.isTypingOrWaiting)
    XCTAssertTrue(flow.submit())
    XCTAssertFalse(flow.hasPendingComposition)
    await until("committed question") { self.runner.held["é"] != nil }
    XCTAssertEqual(runner.asked, ["é"])
    flow.close()
    runner.release("é", reply("late"))
  }

  func testTheCuesFollowTheFlowInOrder() async {
    let flow = makeFlow()
    flow.draft = "what is rotation"
    XCTAssertTrue(flow.submit())
    await until("the call") { self.runner.held["what is rotation"] != nil }
    XCTAssertEqual(flow.phase, .waiting)
    XCTAssertEqual(panel.log, ["help:true", "help:false", "wait"])
    runner.release("what is rotation", reply("Rotation moves a session.", topics: ["rotation"]))
    await until("the answer") { self.panel.log.count == 4 }
    XCTAssertEqual(panel.log.last, "answer:4")
    XCTAssertEqual(sounds, ["ready"])
    XCTAssertEqual(flow.phase, .shown(CorcShownAnswer(lines: ["Rotation moves a session."], topicIDs: ["rotation"])))
    XCTAssertEqual(flow.draft, "")
  }

  func testALateAnswerToAnOlderQuestionIsDropped() async {
    let flow = makeFlow()
    flow.draft = "first"
    flow.submit()
    await until("first held") { self.runner.held["first"] != nil }
    flow.draft = "second"
    flow.submit()
    await until("second held") { self.runner.held["second"] != nil }
    runner.release("second", reply("Second answer."))
    await until("second shown") { flow.phase != .waiting }
    runner.release("first", reply("First answer, late."))
    try? await Task.sleep(for: .milliseconds(60))
    XCTAssertEqual(flow.phase, .shown(CorcShownAnswer(lines: ["Second answer."], topicIDs: [])))
    XCTAssertEqual(panel.log.filter { $0.hasPrefix("answer:") }.count, 1)
    XCTAssertEqual(sounds, ["ready"])
  }

  func testAnOlderAnswerArrivingFirstNeverShows() async {
    let flow = makeFlow()
    flow.draft = "first"
    flow.submit()
    await until("first held") { self.runner.held["first"] != nil }
    flow.draft = "second"
    flow.submit()
    await until("second held") { self.runner.held["second"] != nil }
    runner.release("first", reply("First answer."))
    try? await Task.sleep(for: .milliseconds(60))
    XCTAssertEqual(flow.phase, .waiting)
    XCTAssertEqual(sounds, [])
  }

  func testClosingDropsTheAnswerAndEndsTheThinking() async {
    let flow = makeFlow()
    flow.draft = "q"
    flow.submit()
    await until("held") { self.runner.held["q"] != nil }
    flow.close()
    XCTAssertEqual(runner.cancelCount, 1)
    XCTAssertEqual(flow.phase, .idle)
    XCTAssertEqual(Array(panel.log.suffix(2)), ["cannot", "resignKey"])
    runner.release("q", reply("Late."))
    try? await Task.sleep(for: .milliseconds(60))
    XCTAssertEqual(flow.phase, .idle)
    XCTAssertEqual(sounds, [])
  }

  func testClosingWithNothingInFlightOnlyOffersTheKeyBack() {
    let flow = makeFlow()
    flow.close()
    XCTAssertEqual(panel.log, ["resignKey"])
  }

  func testEngagedAndDisengagedPairAcrossAQuestionAndAClose() async {
    let flow = makeFlow()
    flow.fieldFocusChanged(true)
    flow.draft = "q"
    flow.submit()
    await until("held") { self.runner.held["q"] != nil }
    runner.release("q", reply("Done."))
    await until("shown") { flow.phase != .waiting }
    flow.close()
    let engaged = panel.log.filter { $0 == "engaged" }.count
    let disengaged = panel.log.filter { $0 == "disengaged" }.count
    XCTAssertEqual(engaged, disengaged)
    XCTAssertEqual(panel.log.last, "resignKey")
    XCTAssertEqual(panel.log.filter { $0 == "resignKey" }.count, 1)
  }

  func testTheLocalPaneNameIsSwappedIntoTheShownAnswerOnly() async {
    let flow = makeFlow()
    flow.draft = "q"
    flow.submit()
    await until("held") { self.runner.held["q"] != nil }
    runner.release("q", reply("Pane 2 is waiting."))
    await until("shown") { flow.phase != .waiting }
    XCTAssertEqual(flow.phase, .shown(CorcShownAnswer(lines: ["Pane \"api\" is waiting."], topicIDs: [])))
  }

  func testAFailedCallShowsTheGeneralWordsAndPlaysTheFailureSound() async {
    let flow = makeFlow()
    flow.draft = "q"
    flow.submit()
    await until("held") { self.runner.held["q"] != nil }
    runner.release("q", .failed(topicIDs: ["rotation"]))
    await until("shown") { flow.phase != .waiting }
    XCTAssertEqual(
      flow.phase, .shown(CorcShownAnswer(lines: ["That did not work. Try again in a moment."], topicIDs: ["rotation"])))
    XCTAssertEqual(panel.log.last, "cannot")
    XCTAssertEqual(sounds, ["failed"])
  }

  func testAGitRepositoryGivesItsOwnWordsAndTheDataFolderPage() async {
    let flow = makeFlow()
    runner.gitFolder = "/private/tmp/repo"
    flow.draft = "q"
    flow.submit()
    await until("held") { self.runner.held["q"] != nil }
    runner.release("q", .failed(topicIDs: ["rotation"]))
    await until("shown") { flow.phase != .waiting }
    XCTAssertEqual(
      flow.phase, .shown(CorcShownAnswer(
        lines: [
          "I can't answer while my data folder is inside a Git repository: /private/tmp/repo.",
          "I answer again once that folder is no longer a Git repository.",
        ], topicIDs: ["data-locations", "rotation"])))
  }

  func testNoModelIsNotAFailureSound() async {
    let flow = makeFlow()
    flow.draft = "q"
    flow.submit()
    await until("held") { self.runner.held["q"] != nil }
    runner.release("q", .helpPages(.noModel, topicIDs: ["rotation"]))
    await until("shown") { flow.phase != .waiting }
    XCTAssertEqual(panel.log.last, "cannot")
    XCTAssertEqual(sounds, [])
  }

  func testOnlyTheFieldEngagesAndOnlyOnce() {
    let flow = makeFlow()
    flow.fieldFocusChanged(true)
    flow.draft = "h"
    flow.draftChanged()
    flow.fieldFocusChanged(false)
    flow.fieldFocusChanged(false)
    XCTAssertEqual(panel.log, ["takeKey", "engaged", "blur", "disengaged", "blur"])
  }

  func testClosingGivesTheKeyBackAndRests() {
    let flow = makeFlow()
    flow.fieldFocusChanged(true)
    flow.close()
    XCTAssertEqual(panel.log, ["takeKey", "engaged", "resignKey", "disengaged"])
    flow.fieldFocusChanged(true)
    XCTAssertEqual(Array(panel.log.suffix(2)), ["takeKey", "engaged"])
  }

  func testAFollowUpQuestionEngagesAgain() async {
    let flow = makeFlow()
    flow.fieldFocusChanged(true)
    flow.draft = "one"
    flow.draftChanged()
    flow.submit()
    await until("held") { self.runner.held["one"] != nil }
    flow.draft = "t"
    flow.draftChanged()
    XCTAssertEqual(panel.log.filter { $0 == "engaged" }.count, 2)
  }

  func testASnapshotRunReadsAndAsksNothing() async {
    let flow = makeFlow()
    runner.isLive = false
    flow.draft = "q"
    XCTAssertFalse(flow.submit())
    try? await Task.sleep(for: .milliseconds(50))
    XCTAssertEqual(flow.phase, .idle)
    XCTAssertTrue(runner.asked.isEmpty)
    XCTAssertTrue(panel.log.isEmpty)
    XCTAssertEqual(flow.draft, "q")
  }

  func testTheHomeFolderShowsAsATilde() {
    XCTAssertEqual(CorcQuestionFlow.shownPath("/private/tmp/h", home: "/private/tmp/h"), "~")
    XCTAssertEqual(CorcQuestionFlow.shownPath("/private/tmp/h/code/app", home: "/private/tmp/h"), "~/code/app")
    XCTAssertEqual(CorcQuestionFlow.shownPath("/private/tmp/hx", home: "/private/tmp/h"), "/private/tmp/hx")
    XCTAssertEqual(CorcQuestionFlow.shownPath("/private/tmp/h", home: "/"), "/private/tmp/h")
  }

  func testTypingEngagesWhenTheFocusChangeCameFirstOrNever() {
    let flow = makeFlow()
    flow.draft = "h"
    flow.draftChanged()
    XCTAssertEqual(panel.log, ["engaged"])
  }
}


final class CorcUsagePercentTests: XCTestCase {
  func testPercentsAreWholeNumbers() {
    XCTAssertEqual(CorcUsagePercent.whole(0.314), 31)
    XCTAssertEqual(CorcUsagePercent.whole(0.315), 32)
    XCTAssertEqual(CorcUsagePercent.whole(1.0), 100)
    XCTAssertNil(CorcUsagePercent.whole(.nan))
    XCTAssertNil(CorcUsagePercent.whole(.infinity))
  }
}
