import XCTest

/// Step 6 U3: the pins of the typed-questions files (`App/Sources/Corc/Answers/`). U3 edits THIS file and no other
/// pin file. Source text only: the App has no test target. The behavior lives in packages: the flow (the
/// newest-question rule, the cues, the words) and the pane order in CorcAnswerCoreTests, the banner predicates in
/// OrchestrationCoreTests. These pins hold the App glue that calls them.
final class CorcAnswersStubPinTests: XCTestCase {
  private static let folder = "App/Sources/Corc/Answers"
  private static let service = "\(folder)/CorcAnswersService.swift"
  private static let flow = "Packages/CorcAnswerCore/Sources/CorcAnswerCore/Flow/CorcQuestionFlow.swift"
  private static let inputs = "\(folder)/CorcAnswerInputs.swift"
  private static let runner = "\(folder)/CorcLiveQuestionRunner.swift"
  private static let view = "\(folder)/CorcQuestionView.swift"
  private static let mappings = "\(folder)/CorcCountMappings.swift"

  private func answersFiles() throws -> [String] {
    try CorcPin.swiftFiles(under: Self.folder)
  }

  private func count(_ needle: String, in text: String) -> Int {
    text.components(separatedBy: needle).count - 1
  }

  func testTheAnswersFilesExist() {
    for path in [Self.service, Self.flow, Self.inputs, Self.runner, Self.view, Self.mappings] {
      CorcPin.assertFileExists(path)
    }
  }

  /// ⟲ U3 filled the stub: no file of the folder keeps the marker.
  func testNoAnswersFileKeepsTheStubMarker() throws {
    for path in try answersFiles() {
      XCTAssertFalse(try CorcPin.text(path).contains(CorcPin.marker), "\(path) still holds the I0 stub marker")
    }
  }

  func testTheAnswersServiceConformsToItsSeam() throws {
    try CorcPin.assertConforms(Self.service, to: "CorcQuestionAnswering")
  }

  /// ⟲ Typed answers never import the seam's SPI: the App uses CorcAnswerCore's API only. Only the live runner
  /// names `CorcAnswerService`, the one door to a model call.
  func testOnlyTheRunnerNamesTheAnswerService() throws {
    for path in try CorcPin.swiftFiles(under: "App/Sources") where path != Self.runner {
      XCTAssertFalse(try CorcPin.code(path).contains("CorcAnswerService"), "\(path) names CorcAnswerService")
    }
  }

  /// ⟲ A result is shown only for the NEWEST question: a number is taken at submit, bumped by the close, and
  /// checked after the state is read and again after the call. A late answer to an older question is dropped.
  func testOnlyTheNewestQuestionShows() throws {
    let flow = try CorcPin.code(Self.flow)
    XCTAssertEqual(count("newest += 1", in: flow), 2, "submit and close each take a new number")
    XCTAssertEqual(count("guard number == newest else { return }", in: flow), 2, "checked after prepare and after the call")
    let call = try XCTUnwrap(flow.range(of: "let answer = await runner.answer(question, with: inputs)"))
    let check = try XCTUnwrap(flow.range(of: "guard number == newest else { return }", range: call.upperBound..<flow.endIndex))
    let show = try XCTUnwrap(flow.range(of: "show(answer, inputs: inputs)"))
    XCTAssertTrue(call.upperBound < check.lowerBound && check.upperBound < show.lowerBound, "the check sits between the call and the show")
  }

  /// ⟲ The bubble's close and the app's quit both end the call; quit waits for the CLI to be gone.
  func testCloseAndQuitEndTheCall() throws {
    let service = try CorcPin.code(Self.service)
    XCTAssertTrue(service.contains("func cancel() {\n    flow.close()\n  }"))
    XCTAssertTrue(service.contains("flow.close()\n    await runner.cancelAndWait()"))
    let runner = try CorcPin.code(Self.runner)
    XCTAssertTrue(runner.contains("await service?.cancelAndWait()"))
    XCTAssertTrue(runner.contains("service?.cancel()"))
  }

  /// ⟲ `userEngaged` is sent for the question field only (U1 sends it for a click on Corc), once per focus.
  func testOnlyTheFieldSendsUserEngaged() throws {
    for path in try answersFiles() {
      XCTAssertFalse(try CorcPin.code(path).contains("userEngaged"), "\(path) sends userEngaged")
    }
    let flow = try CorcPin.code(Self.flow)
    XCTAssertEqual(count("cues.userEngaged()", in: flow), 1)
    XCTAssertTrue(flow.contains("guard !isEngaged else { return }\n    isEngaged = true\n    cues.userEngaged()"))
  }

  /// ⟲ Each step of the flow sends its cue: Help search around the state read, the model wait, the answer or the
  /// cannot-answer.
  func testEveryStepSendsItsCue() throws {
    let flow = try CorcPin.code(Self.flow)
    for call in [
      "cues.helpSearching(true)", "cues.helpSearching(false)", "cues.modelWaitStarted()",
      "cues.answerAppeared(wordCount: shown.wordCount)", "cues.cannotAnswer()", "cues.takeKeyFocus()",
      "cues.resignKeyFocus()", "cues.userDisengaged()",
    ] {
      XCTAssertTrue(flow.contains(call), "missing \(call)")
    }
    XCTAssertTrue(flow.contains("case .answered:\n      cues.answerAppeared"))
    XCTAssertTrue(flow.contains("case .failed:\n      cues.cannotAnswer()\n      playCallFailed()"))
  }

  /// ⟲ The counts hold no text: a pane's label is read in ONE place (the name map for the shown answer), never
  /// in the counts. The swap runs on the shown answer only.
  func testNoNameReachesTheCounts() throws {
    let inputs = try CorcPin.code(Self.inputs)
    XCTAssertEqual(count("metadata.label", in: inputs), 1)
    let map = try XCTUnwrap(inputs.range(of: "func paneNames("))
    let label = try XCTUnwrap(inputs.range(of: "metadata.label"))
    XCTAssertTrue(map.lowerBound < label.lowerBound, "the only label read sits in paneNames")
    let flow = try CorcPin.code(Self.flow)
    XCTAssertTrue(flow.contains("CorcPaneNames.swapped(reply.text, names: inputs.paneNames)"))
    for forbidden in ["\\.name", ".path", "emailAddress", "branch"] {
      XCTAssertFalse(inputs.contains(forbidden), "CorcAnswerInputs reads \(forbidden)")
    }
  }

  /// ⟲ A Git repository above the data folder has its own words (naming the folder) and the data-folder Help
  /// page; the folder comes from K1's own walk, and the App keeps no copy of the walk.
  func testAGitRepositoryHasItsOwnWords() throws {
    let flow = try CorcPin.code(Self.flow)
    XCTAssertTrue(flow.contains("\"I can't answer while my data folder is inside a Git repository: \\(shownPath(folder, home: home)).\""))
    XCTAssertTrue(flow.contains("\"I answer again once that folder is no longer a Git repository.\""))
    XCTAssertTrue(flow.contains("guard let folder = runner.gitRepositoryFolder(inputs) else {"))
    let runner = try CorcPin.code(Self.runner)
    XCTAssertTrue(runner.contains("CorcWorkFolder.gitRepositoryFolder(dataFolder: inputs.places.dataFolder)"))
    XCTAssertFalse(runner.contains(".git\""), "the App keeps no copy of K1's walk")
    XCTAssertFalse(runner.contains("attributesOfItem"))
  }

  /// ⟲ The banner predicates are OrchestrationCore's public ones; the App keeps none of its own.
  func testPaneFlagsUseThePackagePredicates() throws {
    let inputs = try CorcPin.code(Self.inputs)
    XCTAssertTrue(inputs.contains("isAtLimit: kinds.contains(where: \\.isAtUsageLimit)"))
    XCTAssertTrue(inputs.contains("isNearFull: kinds.contains(where: \\.isContextNearFull)"))
    let mappings = try CorcPin.code(Self.mappings)
    XCTAssertFalse(mappings.contains("isAtLimit"))
    XCTAssertFalse(mappings.contains("isNearFull"))
  }

  /// ⟲ "pane N" is Corc's own order (projects in order, launch order inside), the same list for the counts and the
  /// name map; never the registry's dictionary order.
  func testPanesAreNumberedInCorcOrder() throws {
    let inputs = try CorcPin.code(Self.inputs)
    XCTAssertTrue(inputs.contains("CorcPaneOrder.ordered(all: all.map(\\.id), groups: groups)"))
    XCTAssertTrue(inputs.contains("launcher.panes(projectID: $0.id)"))
    XCTAssertEqual(count("allPanes", in: inputs), 1, "allPanes is read only inside numberedPanes")
    XCTAssertTrue(inputs.contains("let panes = numberedPanes()"))
  }

  /// ⟲ The close gives the key back and rests; a view that leaves sends a focus change; the field is in use only
  /// while it has focus AND the panel is key.
  func testTheFieldGivesTheKeyBack() throws {
    let flow = try CorcPin.code(Self.flow)
    let close = try XCTUnwrap(flow.range(of: "public func close()"))
    let body = String(flow[close.upperBound...].prefix(700))
    XCTAssertTrue(body.contains("cues.resignKeyFocus()"))
    XCTAssertTrue(body.contains("    disengage()"))
    let view = try CorcPin.code(Self.view)
    XCTAssertTrue(view.contains("onFocus: { isFieldFocused = $0; flow.fieldFocusChanged($0) }"))
    XCTAssertTrue(view.contains(".onDisappear { flow.fieldFocusChanged(false) }"))
  }

  /// ⟲ Each Help button says what it does to VoiceOver; the runner can cancel a call that K1 has not registered yet.
  func testHelpButtonsAreLabelledAndTheRunnerCancelsEarlyCalls() throws {
    let view = try CorcPin.code(Self.view)
    XCTAssertTrue(view.contains(".accessibilityLabel(Text(verbatim: \"Open Help: \\(name)\"))"))
    let runner = try CorcPin.code(Self.runner)
    XCTAssertTrue(runner.contains("answerTask?.cancel()"))
    XCTAssertTrue(runner.contains("onCancel: { task.cancel() }"))
  }

  /// ⟲ A snapshot run makes no call and starts no folder.
  func testASnapshotRunMakesNoCall() throws {
    let runner = try CorcPin.code(Self.runner)
    XCTAssertTrue(runner.contains("guard dependencies.isLive else { return .cancelled }"))
    XCTAssertTrue(runner.contains("var isLive: Bool { dependencies.isLive }"))
    let flow = try CorcPin.code(Self.flow)
    XCTAssertTrue(flow.contains("guard runner.isLive, let question = CorcQuestion(draft) else { return false }"))
  }

  /// ⟲ The answer is plain text, never Markdown or a link; the only buttons are Help topics.
  func testTheAnswerIsPlainTextWithHelpButtonsOnly() throws {
    let view = try CorcPin.code(Self.view)
    let answer = try CorcPin.code("\(Self.folder)/CorcSelectableAnswer.swift")
    XCTAssertTrue(view.contains("CorcSelectableAnswer(lines: shown.lines,"))
    XCTAssertTrue(answer.contains("text.isRichText = false"))
    XCTAssertTrue(answer.contains("text.string = line"))
    for forbidden in ["AttributedString", "LocalizedStringKey", "Markdown", "Link(", "openURL"] {
      XCTAssertFalse((view + answer).contains(forbidden), "the answer uses \(forbidden)")
    }
    XCTAssertEqual(count("Button(", in: view), 1)
    XCTAssertTrue(view.contains("Button(name) { openHelp(id) }"))
  }

  /// ⟲ (lane-raise K2) A Help topic button is drawn by SwiftUI in the bubble host (`CorcLinkButtonStyle`), never
  /// SwiftUI's AppKit `.link` button, whose press raised the docked workspace window.
  func testHelpButtonsAreHostDrawnLinks() throws {
    let view = try CorcPin.code(Self.view)
    let button = try XCTUnwrap(view.range(of: "Button(name) { openHelp(id) }"))
    XCTAssertTrue(view[button.upperBound...].drop(while: { $0.isWhitespace }).hasPrefix(".buttonStyle(CorcLinkButtonStyle())"))
    XCTAssertTrue(view.contains(".corcFocusedLinkKeys(activate: { openHelp(id) }, escape: escape)"),
                  "a keyboard-focused Help link handles activation and Escape in the production view")
    XCTAssertFalse(view.contains(".buttonStyle(.link)"), "a SwiftUI AppKit link button")
  }

  /// The app embeds the native input whose real AppKit traits, role and editing behavior are covered by
  /// CorcQuestionInputTests. Keep the thin SwiftUI wiring pinned here because the App has no test target.
  func testTheQuestionViewUsesTheNativeInput() throws {
    let view = try CorcPin.code(Self.view)
    XCTAssertTrue(view.contains("CorcNativeQuestionInput("))
    XCTAssertTrue(view.contains("let field = CorcQuestionInput(frame: .zero)"))
    XCTAssertTrue(view.contains("field.synchronize(draft: draft)"))
    XCTAssertTrue(view.contains("field.onSubmit = { text in"))
    XCTAssertTrue(view.contains("return onSubmit()"))
    XCTAssertTrue(view.contains("field.onEscape = onEscape"))
  }

  /// The native control supplies the prompt and VoiceOver label; this view keeps that control ahead of the answer.
  func testTheNativeQuestionFieldPrecedesTheAnswer() throws {
    let view = try CorcPin.code(Self.view)
    XCTAssertTrue(view.contains("static let fieldPrompt = CorcQuestionInput.prompt"))
    let field = try XCTUnwrap(view.range(of: "CorcNativeQuestionInput("))
    let answer = try XCTUnwrap(view.range(of: "\n      answer\n", range: field.upperBound..<view.endIndex))
    XCTAssertLessThan(field.lowerBound, answer.lowerBound)
  }

  /// ⟲ The folder starts no process of its own: the model call is K1's alone.
  func testTheFolderSpawnsNothing() throws {
    for path in try answersFiles() {
      let code = try CorcPin.code(path)
      for forbidden in ["Process(", "posix_spawn", "BoundedProcess", "NSTask", "/usr/bin/env"] {
        XCTAssertFalse(code.contains(forbidden), "\(path) uses \(forbidden)")
      }
    }
  }

  /// ⟲ Codex stays off for Corc: the folder never touches the gate or the Codex seam (`isCodexAllowed`).
  func testTheFolderDoesNotTouchTheCodexGate() throws {
    for path in try answersFiles() {
      let code = try CorcPin.code(path)
      for forbidden in ["isCodexAllowed", "CorcCodexFence", "AuditGatePass", "PlaybookTunables"] {
        XCTAssertFalse(code.contains(forbidden), "\(path) uses \(forbidden)")
      }
    }
  }

  /// ⟲ The counts-only summary is built here from the field map: an ask kind is mapped case for case.
  func testEveryAskKindIsCounted() throws {
    let mappings = try CorcPin.code(Self.mappings)
    let start = try XCTUnwrap(mappings.range(of: "static func counted("))
    let end = try XCTUnwrap(mappings.range(of: "\n  }\n", range: start.upperBound..<mappings.endIndex))
    let mapping = String(mappings[start.lowerBound..<end.lowerBound])
    for kind in [
      "limit", "contextFull", "rotation", "changedContract", "messages", "waiting", "playbooks", "fileConflict",
      "notificationsOff",
    ] {
      XCTAssertTrue(mapping.contains("case .\(kind): .\(kind)\n"), "ask kind \(kind) is not mapped to itself")
    }
  }
}
