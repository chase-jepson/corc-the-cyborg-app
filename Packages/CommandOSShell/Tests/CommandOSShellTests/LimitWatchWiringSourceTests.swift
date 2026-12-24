import CommandOSShell
import Foundation
import XCTest

/// The App has no test target: pins of the limit watch's glue (core-three F4). The watch itself is
/// OrchestrationCore's `LimitWatchPane`, tested there (a fake CLI on a real PTY included); these pin that
/// the App feeds it, carries out only what it answers, and types only through `PaneInjector`. Simulate
/// Usage Limit's pins are `DebugHooksSourceTests`'. Comments are removed before anything is matched, so a
/// comment can neither trip a pin nor satisfy one.
final class LimitWatchWiringSourceTests: XCTestCase {
  private static let app = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CommandOSShellTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CommandOSShell
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root
    .appendingPathComponent("App")

  private static let service = "Sources/Orchestration/LimitWatch/LimitWatchService.swift"
  private static let focus = "Sources/Orchestration/LimitWatch/LimitWatchPaneFocus.swift"
  private static let resume = "Sources/Orchestration/LimitWatch/LimitContinueWrite.swift"

  private static func code(_ path: String) throws -> String {
    ToolbarSourcePin.withoutComments(try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8))
  }

  /// The body of the first `marker` in `code`, from its `{` to the matching `}`.
  private static func body(after marker: String, in code: String) throws -> String {
    let start = try XCTUnwrap(code.range(of: marker), "no \(marker)")
    let open = try XCTUnwrap(code.range(of: "{", range: start.lowerBound..<code.endIndex))
    var depth = 0
    var index = open.lowerBound
    while index < code.endIndex {
      if code[index] == "{" { depth += 1 }
      if code[index] == "}" {
        depth -= 1
        if depth == 0 { return String(code[open.upperBound..<index]) }
      }
      index = code.index(after: index)
    }
    throw XCTSkip("unbalanced braces after \(marker)")
  }

  private static func lines(_ code: String) -> [String] {
    code.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
  }

  // MARK: #2 — Show Pane and Resume only focus

  /// ⟲ Resume is Show Pane; the watch's answer is carried out, and focusing is a window and a first
  /// responder — never a byte to the pane.
  func testResumeAndShowPaneOnlyFocus() throws {
    let service = try Self.code(Self.service)
    XCTAssertEqual(Self.lines(try Self.body(after: "func resume(pane: UUID)", in: service)), ["perform(.showPane, pane: pane)"])
    let perform = try Self.body(after: "func perform(_ action: AutomationBannerAction, pane: UUID)", in: service)
    XCTAssertTrue(perform.contains("carryOut(watch.performing(action), pane: pane, agent: hub.agent(ofPane: pane))"))
    let carryOut = try Self.body(after: "private func carryOut(", in: service)
    XCTAssertTrue(carryOut.contains("if effects.focusPane { LimitWatchPaneFocus.focus(pane) }"))
    let focus = try Self.body(after: "static func focus(_ pane: UUID)", in: Self.code(Self.focus))
    XCTAssertEqual(
      Self.lines(focus),
      [
        "NSApp.activate()",
        "guard let window = TerminalViewStore.shared.window(of: pane), let terminal = TerminalViewStore.shared.terminal(of: pane)",
        "else { return }",
        "window.makeKeyAndOrderFront(nil)",
        "window.makeFirstResponder(terminal)",
      ])
  }

  // MARK: #3 — the one typed "continue"

  /// ⟲ A1, A2, I14: the service types only through `LimitContinueWrite`, only for a Codex pane with
  /// `codexWritesEnabled` on and the policy not Ask me, and only when the watch says so.
  func testQueuedContinueRequiresPermissionAtSchedulingAndDispatch() async throws {
    let root = Self.app.deletingLastPathComponent()
    let template = try String(contentsOf: root.appendingPathComponent("Tests/LimitContinueDispatch/Fixture.swift.in"), encoding: .utf8)
    let service = try Self.code(Self.service)
    let watch = try String(contentsOf: root.appendingPathComponent(
      "Packages/OrchestrationCore/Sources/OrchestrationCore/LimitWatchPane.swift"), encoding: .utf8)
    let dispatch = try Self.body(after: "private func typeContinue(", in: service)
    let refusal = try Self.body(after: "public static func continueSwitchRefusal(", in: watch)
    // Await the scheduled production Task, including its early returns, before inspecting the writer.
    let program = template.replacingOccurrences(of: "__SWITCH_REFUSAL__", with: refusal)
      .replacingOccurrences(of: "__DISPATCH__", with: dispatch.replacingOccurrences(of: "Task {", with: "job = Task {"))
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("queued-continue-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = folder.appendingPathComponent("Fixture.swift")
    let executable = folder.appendingPathComponent("Fixture")
    try program.write(to: source, atomically: true, encoding: .utf8)
    func run(_ path: String, _ arguments: [String], within timeout: TimeInterval) async throws -> String {
      let result = await BoundedProcess().run(BoundedProcessSpec(executableURL: URL(fileURLWithPath: path),
        arguments: arguments, environment: ProcessInfo.processInfo.environment, workingDirectory: folder,
        standardInput: Data(), inputEnd: .afterInput, timeout: timeout, killGrace: 1, stdoutLimit: 16384, stderrLimit: 16384))
      XCTAssertNil(result.stop)
      XCTAssertEqual(result.exitStatus, 0, String(decoding: result.stderr, as: UTF8.self))
      return String(decoding: result.stdout, as: UTF8.self)
    }
    _ = try await run("/usr/bin/swiftc", ["-parse-as-library", source.path, "-o", executable.path], within: 60)
    let results = Set(try await run(executable.path, [], within: 5).components(separatedBy: .newlines))
    let ask = "“When a session hits its limit” is set to Ask me"
    let typingOff = "Type into Codex sessions is off"
    let continueOff = "typing “continue” after a limit is off"
    for (mode, reason) in [("keep-ask", ask), ("ask-keep", ask), ("off", typingOff), ("writes-off", typingOff),
                           ("off-on", typingOff), ("off-ask", typingOff), ("continue-off", continueOff),
                           ("continue-on", continueOff)] {
      XCTAssertTrue(results.contains("DISPATCH mode=\(mode) writerCalls=0 followupUpdates=1 feedback=\(reason)"), mode)
    }
    XCTAssertTrue(results.contains("DISPATCH mode=current writerCalls=1 followupUpdates=1 feedback=recorded"))
    XCTAssertTrue(results.contains("DISPATCH mode=during writerCalls=1 followupUpdates=0 feedback=none"))
    for mode in ["clear", "operation", "monitor", "agent", "closed", "stopped", "epoch"] {
      XCTAssertTrue(results.contains("DISPATCH mode=\(mode) writerCalls=0 followupUpdates=0 feedback=none"), mode)
    }
  }

  func testOnlyACodexPaneWithTheFlagIsTypedInto() throws {
    let service = try Self.code(Self.service)
    let carryOut = try Self.body(after: "private func carryOut(", in: service)
    XCTAssertTrue(carryOut.contains("if effects.typeContinue, let agent, let due = effects.continueDue, let operation = effects.continueOperation {"))
    XCTAssertTrue(
      carryOut.contains("let clearance = LimitContinueClearance(due: due, resume: effects.continueResume, relaunchedLimit: effects.continueRelaunchedLimit)"),
      "#86 I8: the watch's plan, whole: its due time, what the screen asked for, and the limit a relaunched pane's records never show")
    XCTAssertTrue(carryOut.contains("typeContinue(pane: pane, agent: agent, clearance: clearance, operation: operation)"))
    let type = try Self.body(after: "private func typeContinue(pane: UUID, agent: AgentRef, clearance: LimitContinueClearance, operation: UUID)", in: service)
    XCTAssertTrue(type.contains("return LimitWatchPane.continueSwitchRefusal("), "#86 I4: the App's own check is the core's, and a refusal is a note, not a silent return")
    XCTAssertTrue(type.contains("provider: hub.launcher?.subscription(of: pane)?.provider,"))
    XCTAssertTrue(type.contains("codexWritesEnabled: settings.codexWritesEnabled, codexLimitContinue: settings.codexLimitContinue"))
    XCTAssertTrue(type.contains("policy: LimitPolicy(rawValue: settings.limitPolicy.rawValue) ?? LimitDefaults.policy)"))
    XCTAssertTrue(type.contains("if let refusal = scheduledRefusal ?? currentRefusal() {\n        outcome = .notWritten(refusal)\n      } else {"), "a refusal reaches notingContinueOutcome as no write")
    XCTAssertFalse(type.contains("limitPolicy != .ask"), "no silent return after the key was spent")
    XCTAssertTrue(type.contains("await LimitContinueWrite(hub: hub).type(into: pane, agent: agent, clearance: clearance)"), "the planned write's text is the clearance's")
    XCTAssertEqual(service.components(separatedBy: "LimitContinueClearance(").count - 1, 2, "#86 I8: the check's and the write's, each with the watch's relaunched limit")
    XCTAssertTrue(
      type.contains("} else {\n        outcome = await LimitContinueWrite(hub: hub).type("), "the write sits in the else of the refusal check, never after it")
    XCTAssertTrue(type.contains("watch.notingContinueOutcome(outcome, for: operation, at: Date())"), "the actual write result reaches only its own operation")
    XCTAssertTrue(type.contains("watch.continueOperation == operation"), "a later watch does not receive an old result or its follow-up update")
    XCTAssertTrue(type.contains("hub.signals.monitor(of: pane) === monitor"), "a replaced monitor cannot receive the old monitor's result")
    XCTAssertTrue(type.contains("hub.agent(ofPane: pane) == agent"), "the pane still belongs to the dispatched agent")
    XCTAssertTrue(type.contains("observer != nil, recordingEpoch == epoch"), "a callback after stop cannot publish during a new run")
    let task = try Self.body(after: "Task {", in: type)
    let preflight = try XCTUnwrap(task.range(of: "guard currentWatch() != nil else { return }"))
    let writer = try XCTUnwrap(task.range(of: "await LimitContinueWrite(hub: hub).type("))
    let completion = try XCTUnwrap(task.range(of: "guard let watch = currentWatch() else { return }"))
    XCTAssertLessThan(preflight.lowerBound, writer.lowerBound, "an invalidated queued operation must never enter the writer")
    XCTAssertLessThan(writer.lowerBound, completion.lowerBound, "an in-flight result still belongs to its original operation")
    let stop = try Self.body(after: "func stop()", in: service)
    XCTAssertTrue(stop.contains("cancellingContinueOperation()"))
    let left = try Self.body(after: "private func paneLeft(_ pane: UUID)", in: service)
    XCTAssertTrue(left.contains("forget(pane)"))
    let forget = try Self.body(after: "private func forget(_ pane: UUID)", in: service)
    XCTAssertTrue(forget.contains("watches[pane] = nil"), "a closed pane leaves no watch for late completions")
    XCTAssertEqual(service.components(separatedBy: "typeContinue(pane:").count - 1, 2, "one call, one definition")
    XCTAssertEqual(
      service.components(separatedBy: "LimitContinueWrite").count - 1, 1,
      "review-i9b LOW-B, review-i9c: one write site however it is spelled, so no second path types past the refusal check")
    XCTAssertFalse(service.contains("injector"), "the service writes through LimitContinueWrite only")
    let write = try Self.code(Self.resume)
    XCTAssertTrue(write.contains("guard case .granted(let lease) = await arbiter.acquire(.limitResume) else {"))
    XCTAssertTrue(write.contains("await hub.injector.inject(write, into: pane, lease: lease, writeAhead: LimitResumeRecord())"))
    XCTAssertTrue(write.contains("async -> AutomationWriteOutcome"), "Return status is retained through the writer")
    XCTAssertTrue(write.contains("return outcome"), "the injector's result is not flattened to a reason")
    XCTAssertTrue(write.contains("guard let write = AutomationWrite.limitContinue(clearance, nonce: nonce) else {"), "its bytes come from its clearance, so the verdict and the injector can't disagree")
    XCTAssertFalse(write.contains(".continuePrompt"), "A3: rotation's Continue is another write")
  }

  // MARK: CX5: the switch and the recorder

  /// ⟲ D1: the injector passes the write's clearance on, the planner's support carries the switch, and no App code sets the switch: it is read, and only read.
  func testTheSwitchComesFromTheSettingAndIsOnlyRead() throws {
    let injector = try Self.code("Sources/Orchestration/Signals/PaneInjector.swift")
    XCTAssertTrue(injector.contains("limitContinue: write.limitContinue,"))
    let planner = try Self.code("Sources/Orchestration/Automation/AgentAutomationLaunchPlanner.swift")
    XCTAssertTrue(planner.contains("codexLimitContinue: self.codexLimitContinue)"))
    let signals = try Self.code("Sources/Orchestration/Signals/AgentSignalsService.swift")
    XCTAssertTrue(signals.contains("let clearance = signalSupport.isCodexLimitContinueEnabled ? limitContinue : nil"))
    XCTAssertTrue(signals.contains("codexLimitScreen: clearance == nil ? nil : CodexLimitShapes.read(screen(of: pane))"))
    let service = try Self.code(Self.service)
    XCTAssertEqual(service.components(separatedBy: "settings.codexLimitContinue").count - 1, 3, "the verdict's question, the facts, the last check")
    let hold = try Self.body(after: "private func continueCheck(_ pane: UUID, watch: LimitWatchPane)", in: service)
    XCTAssertTrue(hold.contains("let resume = CodexLimitShapes.read(hub.signals.screen(of: pane)).resume ?? .continueLine"), "what the screen shows decides what is typed")
    XCTAssertTrue(hold.contains("let clearance = LimitContinueClearance(due: due, resume: resume, relaunchedLimit: watch.relaunchedLimit)"), "#86 I8: the FOLDED watch's")
    XCTAssertTrue(hold.contains("hub.signals.verdict(pane: pane, kind: .limitContinue, now: max(now, due), limitContinue: clearance)"))
    XCTAssertTrue(hold.contains("guard watch.subscription.provider == .codex, settings.codexWritesEnabled, settings.codexLimitContinue,"), "D7: a Claude pane's screen isn't read for it")
    XCTAssertTrue(hold.contains("let due = watch.schedule.pending?.continueDue, now.addingTimeInterval(Self.tickInterval) >= due"), "asked only once one is due")
    XCTAssertTrue(hold.contains("return (LimitContinueHold(holds: verdict.holds), resume)"), "the verdict's answer goes to the watch: with none, the wait for a pane that can take it is off")
    XCTAssertTrue(hold.contains(#"guard let verdict else { return (.pane(why: "Corc isn't watching this session."), resume) }"#))
    XCTAssertTrue(service.contains("facts: facts(state: snapshot.state, turnSettle: turnSettle, record: record, continueCheck: (nil, .continueLine)),"))
    XCTAssertTrue(service.contains("askingContinue: { [self] folded in continueCheck(pane, watch: folded) })"), "#86 I9: the check reads the watch with this drain's events folded in")
    XCTAssertTrue(service.contains("continueResume: continueCheck.resume, lastOwnerInputAt:"), "the watch plans what the screen asked for")
    let sources = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("App/Sources")
    let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
    var scanned = 0
    for case let file as URL in files where file.pathExtension == "swift" {
      scanned += 1
      let text = try String(contentsOf: file, encoding: .utf8)
      XCTAssertNil(text.range(of: #"codexLimitContinue\s*=[^=]"#, options: .regularExpression), file.lastPathComponent)
      XCTAssertFalse(text.contains("automationCodexLimitContinue"), "\(file.lastPathComponent) names the switch's key")
    }
    XCTAssertGreaterThan(scanned, 50, "the App sources were not found")
  }

  /// ⟲ D5: a limit's screen goes to the recorder: on the carried-out effect, whatever the switches say, for a Codex pane; the rows now and a moment on; the recorder saves them off
  /// this actor, nothing awaited on the banner's path; and the start sweeps. It holds no reference to the injector.
  func testTheLimitScreenGoesToTheRecorder() throws {
    let service = try Self.code(Self.service)
    let carryOut = try Self.body(after: "private func carryOut(", in: service)
    XCTAssertTrue(carryOut.contains("if let request = effects.recordLimitScreen { recordLimitScreen(pane: pane, request: request, events: events) }"))
    let update = try Self.body(after: "private func update(_ pane: UUID, agent: AgentRef?, events: [PaneSignalEvent]", in: service)
    XCTAssertTrue(update.contains("carryOut(effects, pane: pane, agent: agent ?? snapshot.agent, events: events)"), "the capture gate needs the actual ordered drain")
    XCTAssertTrue(update.contains("recordingFromCurrentMonitor: producingMonitor.map { $0 === hub.signals.monitor(of: pane) } ?? true,"),
      "only the recorder excludes a poll made by a replaced monitor")
    XCTAssertTrue(service.contains("previous !== monitor"))
    XCTAssertTrue(service.contains("watch = watch.resettingRecordingForNewMonitor()"))
    let start = try Self.body(after: "func start()", in: service)
    XCTAssertTrue(start.contains("let codexHomes = AgentToolchainConfiguration.current.codexHomeByWorkspace.values"), "the Codex-folder refusal gets the real homes")
    XCTAssertTrue(start.contains("recorder = CodexLimitRecorder(dataFolder: layout.dataFolder, codexHomes: codexHomes.map { URL(fileURLWithPath: $0) })"))
    XCTAssertTrue(start.contains("recorder?.sweepDaily()"), "at the start, and once a day after")
    let record = try Self.body(after: "private func recordLimitScreen(pane: UUID, request: LimitScreenRecordingRequest, events: [PaneSignalEvent])", in: service)
    XCTAssertTrue(record.contains("guard let recorder, let account = hub.launcher?.subscription(of: pane), account.provider == .codex,"))
    XCTAssertTrue(record.contains("let monitor = signals.monitor(of: pane)"))
    XCTAssertTrue(record.contains("monitor.configuration.subscription == account"), "a disconnected or mismatched monitor cannot supply rows")
    XCTAssertTrue(record.contains("return signal.rolloutSource"), "capture metadata comes from the report that raised this limit")
    XCTAssertTrue(record.contains("let (rollout, version) = (source?.path, monitor.current.signals.reportedVersion)"))
    XCTAssertTrue(record.contains("let rolloutByteLimit = source?.endOffset ?? 0"), "a missing origin grants no rollout bytes")
    XCTAssertTrue(record.contains("LimitScreenCaptureGate.allowsImmediateRows("), "the first look checks later signals in this drain")
    XCTAssertTrue(record.contains("for: request, events: events, machine: monitor.current.signals.machine)"))
    XCTAssertTrue(record.contains("&& !monitor.hasConfirmedExit && snapshot.state != .exited"),
      "a reaped child has no immediate screen")
    XCTAssertTrue(record.contains("screenIsCurrent: immediateRowsAreCurrent) { signals.screen(of: pane) }"))
    XCTAssertTrue(record.contains("try? await Task.sleep(for: Self.limitScreenSecondLook)"), "the second look, a moment on")
    XCTAssertTrue(record.contains("self.recordingMonitors[pane] === current"), "a replaced session cannot supply the second look or complete the old watch")
    XCTAssertTrue(record.contains("rolloutPath: current.cliFilePath, threadFollow: current.current.signals.codexThread.follow"),
      "a thread switch without a state change must not supply rows")
    XCTAssertTrue(service.contains("static let limitScreenSecondLook: Duration = .seconds(2)"))
    XCTAssertTrue(record.contains("plan.captureLater(at: Date(), recorderIsCurrent: isSameRecorder()"))
    XCTAssertTrue(record.contains("screenIsCurrent: immediateRowsAreCurrent && isCurrent()"), "a later read requires both the original drain and current pane context")
    XCTAssertTrue(record.contains("screenIsCurrent: immediateRowsAreCurrent && isCurrent() && !monitor.hasConfirmedExit"),
      "a child reaped between looks cannot supply stale rows")
    XCTAssertTrue(record.contains("screen: { signals.screen(of: pane) }"), "a new look reads the pane again")
    XCTAssertTrue(record.contains("context.sameRecorder(as: $0)"), "a later turn does not discard an already captured file")
    let save = try Self.body(after: "private func saveRecording(", in: service)
    XCTAssertTrue(save.contains("if selection.waitsForVisibleSave {"), "a later eligible screen waits for the older disk outcome")
    XCTAssertTrue(save.contains("deferredRecordings.append(DeferredRecording(capture: capture, recorder: recorder,"))
    XCTAssertTrue(save.contains("let chosen = selection.maySaveRows ? capture : capture.withoutRows()"))
    XCTAssertTrue(save.contains("recorder.record(chosen)"), "only the selected immutable capture reaches disk")
    XCTAssertTrue(save.contains("guard isSameRecorder() else"), "a stopped or replaced recorder cannot spend a new request")
    XCTAssertTrue(save.contains("self.finishRecording(pane: pane, request: request, savedName: name, hasRows: hasRows)"))
    let finish = try Self.body(after: "private func finishRecording(", in: service)
    XCTAssertTrue(finish.contains("watches[pane] = watch.notingRecordingOutcome(request, savedName: savedName, hasRows: hasRows)"))
    XCTAssertTrue(finish.contains("saveRecording(candidate.capture, recorder: candidate.recorder, pane: pane,"),
      "the older outcome retries the later candidate through the same selection gate")
    XCTAssertFalse(record.contains("codexWritesEnabled"), "it runs with Codex typing off")
    XCTAssertFalse(record.contains("codexLimitContinue"), "it runs with the switch off")
    XCTAssertFalse(record.contains("inject"), "it never types")
  }

  /// N3: the actual process exit has its own recorder path. It binds the monitor and account
  /// again at dispatch and passes only the frozen typed lines, with no pane or rollout read.
  func testAnUnresolvedExitUsesOnlyItsFrozenLines() throws {
    let service = try Self.code(Self.service)
    let carryOut = try Self.body(after: "private func carryOut(", in: service)
    XCTAssertTrue(carryOut.contains("if let exit = effects.recordLimitExit { recordLimitExit(exit) }"))
    let record = try Self.body(after: "private func recordLimitExit(_ exit: CodexProcessExit)", in: service)
    XCTAssertTrue(record.contains("hub.launcher?.subscription(of: exit.pane) == exit.subscription"))
    XCTAssertTrue(record.contains("monitor.identity == exit.monitorID"), "an old monitor's in-flight exit is not current evidence")
    XCTAssertTrue(record.contains("monitor.configuration.generation == exit.generation"))
    XCTAssertTrue(record.contains("monitor.configuration.subscription == exit.subscription"))
    XCTAssertTrue(record.contains("kind: .unresolvedExit"))
    XCTAssertTrue(record.contains("looks: [], rolloutPath: nil"))
    XCTAssertTrue(record.contains("frozenLimitLines: exit.limitLines"))
    XCTAssertFalse(record.contains("screen(of:"))
    XCTAssertFalse(record.contains("cliFilePath"))
    XCTAssertFalse(record.contains("Task.sleep"))
    XCTAssertFalse(record.contains("typeContinue"))
  }

  /// N3 receives only a reaped code or signal from the real pane output; an unknown exit has no
  /// diagnostic authority. The monitor stamps the event with its own identity before publication.
  func testConfirmedExitAndMonitorIdentityReachTheRecorder() throws {
    let output = try Self.code("Sources/Orchestration/Signals/SessionPaneOutput.swift")
    let confirmed = try Self.body(after: "var confirmedExitAt: Date?", in: output)
    XCTAssertTrue(confirmed.contains("case .code?, .signal?: return WallClock().date(ofNanos: stamp)"))
    XCTAssertTrue(confirmed.contains("case .unknown?, nil: return nil"))
    let signals = try Self.code("Sources/Orchestration/Signals/AgentSignalsService.swift")
    let finish = try Self.body(after: "private func finishPoll(", in: signals)
    XCTAssertTrue(finish.contains("deliver(step.events, pane: pane, producedBy: monitor)"))
    let deliver = try Self.body(after: "private func deliver(", in: signals)
    XCTAssertTrue(deliver.contains("observer(pane, agent, events, monitor)"))
    let service = try Self.code(Self.service)
    let update = try Self.body(after: "private func update(_ pane: UUID, agent: AgentRef?, events: [PaneSignalEvent]", in: service)
    XCTAssertTrue(update.contains("recordsExitEvidence: producingMonitor.map { $0 === monitor } ?? true"))
  }

  /// ⟲ The watch's facts come from Settings ▸ Automation: the Codex flag and the limit policy, never a
  /// fixed value; usage only from the app's usage store.
  func testTheFactsComeFromTheSettings() throws {
    let facts = try Self.body(
      after: "private func facts(", in: Self.code(Self.service))
    XCTAssertTrue(facts.contains("capabilities: ResumeCapabilities(codexWritesEnabled: settings.codexWritesEnabled, codexLimitContinue: settings.codexLimitContinue)"))
    XCTAssertTrue(facts.contains("timeText: timeText, turnSettle: turnSettle, continueHold: continueCheck.hold,"), "review-cx6: the pane's own turn; CX5: the verdict's hold")
    XCTAssertTrue(facts.contains("policy: LimitPolicy(rawValue: settings.limitPolicy.rawValue) ?? LimitDefaults.policy"))
    XCTAssertTrue(facts.contains("let isUsageOn = hub.usage?.isEnabled ?? false"))
    XCTAssertTrue(facts.contains("state: state, paneName: record.name"))
  }

  // MARK: #1, #2 — fed by the signals, answered on the board

  /// ⟲ Every drain of a pane's signals feeds its watch, a timer moves the ones at a limit — only while
  /// one is, with a tolerance (review-f4 B9) — and a hidden successor gets nothing (I22).
  func testTheWatchIsFedEveryDrainAndSkipsAHiddenSuccessor() throws {
    let service = try Self.code(Self.service)
    let start = try Self.body(after: "func start()", in: service)
    XCTAssertTrue(start.contains("observer = hub.signals.addObserverWithMonitor { [weak self] pane, agent, events, producingMonitor in"))
    XCTAssertTrue(start.contains("self?.update(pane, agent: agent, events: events, producingMonitor: producingMonitor)"))
    XCTAssertFalse(start.contains("Timer"), "the timer runs only while a pane is at its limit")
    let keep = try Self.body(after: "private func keepTimer()", in: service)
    XCTAssertTrue(keep.contains("let isNeeded = observer != nil && watches.values.contains { $0.hit != nil }"))
    XCTAssertFalse(keep.contains("waits"), "#86 I8 (review LOW-6): no tick for a saved wait; a relaunched pane is looked at when it starts")
    XCTAssertTrue(keep.contains("Timer.scheduledTimer(withTimeInterval: Self.tickInterval, repeats: true)"))
    XCTAssertTrue(keep.contains("timer.tolerance = Self.tickTolerance"))
    XCTAssertTrue(keep.contains("} else if !isNeeded, let timer {\n      timer.invalidate()"))
    XCTAssertEqual(service.components(separatedBy: "Timer.scheduledTimer(").count - 1, 1)
    let update = try Self.body(after: "private func update(_ pane: UUID, agent: AgentRef?, events: [PaneSignalEvent]", in: service)
    XCTAssertTrue(update.contains("guard let launcher = hub.launcher, launcher.pane(pane) != nil"))
    XCTAssertTrue(update.contains("let turnSettle = monitor?.current.signals.machine.turnSettle(now: Date())"))
    XCTAssertTrue(update.contains("watch = watch.rebindingExit(to: monitor?.identity, generation: monitor?.configuration.generation)"))
    XCTAssertTrue(update.contains("recordsExitEvidence: producingMonitor.map { $0 === monitor } ?? true"),
                  "old poll data still reaches the ordinary watch but cannot authorize a new monitor's exit record")
    XCTAssertTrue(
      update.contains("with: events, facts: facts(state: snapshot.state, turnSettle: turnSettle, record: record, continueCheck: (nil, .continueLine)),"))
    XCTAssertTrue(update.contains("askingContinue: { [self] folded in continueCheck(pane, watch: folded) })"))
    XCTAssertFalse(update.contains("continueCheck(pane, watch: watch)"), "#86 I9: never the watch from before the drain")
    XCTAssertTrue(update.contains("keepTimer()"))
    let controller = try Self.code("Sources/Orchestration/Automation/AgentAutomationController.swift")
    XCTAssertTrue(controller.contains("limits.start()"))
    XCTAssertTrue(controller.contains("limits.stop()"))
  }

  /// ⟲ #86 I8: a wait is saved and taken back only through OrchestrationCore's rules (`LimitWatchWaits`, `LimitWatchPane.adopting`):
  /// a pane's FIRST watch is the only one that can take a wait back, and never an exited pane's; every update saves through `noting`,
  /// which keeps the saved wait at an exit, before anything is carried out; a typed resume waits for its drop to be saved, after every save
  /// queued before it, and a failed save holds it (review LOW-4); the file is the store's (0600, whole), written off the main actor otherwise,
  /// never over a newer Corc's; an owner's close drops the wait unless a Relaunch's new pane runs the conversation (LOW-2); the launcher
  /// tells the watch when a resumed pane starts, and the watch looks for a bounded while (LOW-6).
  func testAWaitIsSavedAndTakenBackOnlyThroughTheCore() throws {
    let service = try Self.code(Self.service)
    let update = try Self.body(after: "private func update(_ pane: UUID, agent: AgentRef?, events: [PaneSignalEvent]", in: service)
    XCTAssertTrue(update.contains("var watch = watches[pane] ?? newWatch(pane, record: record, state: snapshot.state)"))
    XCTAssertTrue(update.contains("let unsaved = noteWait(of: step.watch, after: watch, record: record, state: snapshot.state, isTypingPlanned: effects.typeContinue)"))
    XCTAssertTrue(update.contains("if unsaved != nil { effects.typeContinue = false }"))
    XCTAssertTrue(update.contains("if let unsaved { heldContinue(pane: pane, agent: agent ?? snapshot.agent, why: unsaved) }"))
    let saves = try XCTUnwrap(update.range(of: "noteWait(of:"))
    let holds = try XCTUnwrap(update.range(of: "effects.typeContinue = false"))
    let carries = try XCTUnwrap(update.range(of: "carryOut(effects"))
    XCTAssertTrue(saves.lowerBound < holds.lowerBound && holds.lowerBound < carries.lowerBound, "saved, then held, before anything is carried out")
    let newWatch = try Self.body(after: "private func newWatch(", in: service)
    XCTAssertTrue(newWatch.contains("guard state != .exited else { return watch }"))
    XCTAssertTrue(newWatch.contains("return watch.adopting(carried, at: Self.clock()).retainingSpentResets(waits.spentKeys(for: record))"))
    XCTAssertTrue(newWatch.contains("return watch.retainingSpentResets(waits.spentKeys(for: record))"))
    XCTAssertTrue(newWatch.contains("return watch.adopting(carried, at: Self.clock())"))
    XCTAssertEqual(service.components(separatedBy: ".adopting(").count - 1, 1, "only a new watch takes a wait back")
    XCTAssertFalse(service.contains("LimitWatchCarriedWait("), "the App never builds a wait")
    let note = try Self.body(after: "private func noteWait(", in: service)
    XCTAssertTrue(note.contains("guard let next = waits.noting(watch, after: previous, of: conversation, state: state, at: Date()) else { return nil }"))
    XCTAssertTrue(note.contains("guard isTypingPlanned else {\n      saveWaits()\n      return nil\n    }\n    return saveWaitsNow()"))
    let now = try Self.body(after: "private func saveWaitsNow()", in: service)
    XCTAssertTrue(now.contains("return waitWrites.sync {"), "on the save queue, after every save before it, and waited for")
    XCTAssertTrue(now.contains("try waitStore.save(waits)"))
    let held = try Self.body(after: "private func heldContinue(", in: service)
    XCTAssertTrue(held.contains("let operation = watch.continueOperation"))
    XCTAssertTrue(held.contains(".notWritten(LimitWatchPane.waitNotSavedReason), for: operation, at: Date())"))
    let start = try Self.body(after: "func start()", in: service)
    XCTAssertTrue(start.contains("loadWaits(LimitWatchWaitStore(folder: layout.dataFolder))"))
    XCTAssertTrue(start.contains("hub.planner.installResumeWatch { [weak self] pane in Task { @MainActor in self?.relaunchStarted(pane) } }"))
    XCTAssertTrue(start.contains("adoptRelaunchedPanes()"), "the panes already running, once")
    let save = try Self.body(after: "private func saveWaits()", in: service)
    XCTAssertTrue(save.contains("guard let waitStore, mayWriteWaits else { return }"))
    XCTAssertTrue(save.contains("waitWrites.async {"))
    XCTAssertTrue(save.contains("try waitStore.save(waits)"))
    let load = try Self.body(after: "private func loadWaits(", in: service)
    XCTAssertTrue(load.contains("mayWriteWaits = loaded.mayOverwrite"))
    let adopt = try Self.body(after: "private func adoptRelaunchedPanes()", in: service)
    XCTAssertTrue(adopt.contains("if waits.adoptable(for: item.record) != nil {"))
    XCTAssertTrue(adopt.contains("conversations[item.id] = LimitWatchConversation(item.record)"),
      "a receipt-only pane is tracked for owner close without a new update")
    let tick = try Self.body(after: "private func tick()", in: service)
    XCTAssertFalse(tick.contains("adoptRelaunchedPanes()"), "LOW-6: no tick looks for relaunches")
    let looks = try Self.body(after: "private func relaunchStarted(_ pane: UUID)", in: service)
    XCTAssertTrue(looks.contains("for _ in 0..<Self.relaunchLooks {"), "bounded")
    XCTAssertTrue(looks.contains("guard let self, self.observer != nil, self.watches[pane] == nil, self.hub.launcher?.pane(pane) != nil else { return }"))
    let receiptOnly = try Self.body(after: "guard !waits.isEmpty else", in: looks)
    XCTAssertTrue(receiptOnly.contains("!waits.spentKeys(for: record).isEmpty"))
    XCTAssertTrue(receiptOnly.contains("conversations[pane] = LimitWatchConversation(record)"))
    XCTAssertFalse(receiptOnly.contains("update("))
    XCTAssertTrue(receiptOnly.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("return"))
    XCTAssertTrue(looks.contains("self.update(pane, agent: self.hub.agent(ofPane: pane), events: [])"))
    XCTAssertTrue(service.contains("static let relaunchLooks = 30"))
    let closed = try Self.body(after: "private func forgetWaitIfClosed(_ pane: UUID)", in: service)
    XCTAssertTrue(closed.contains("let next = waits.closing(conversation, live: hub.launcher?.sessions().map(\\.record) ?? [], at: Date())"))
    let clock = try Self.body(after: "private static func clock()", in: service)
    XCTAssertTrue(
      clock.contains("ResumeClock(wall: Date(), awake: BoundedProcess.awakeUptime(), lastWake: BoundedProcess.lastWake())"),
      "a taken-back wait reads the same clocks as the facts, the Mac's last wake included")
    let facts = try Self.body(after: "private func facts(", in: service)
    XCTAssertTrue(facts.contains("let machine = hub.signals.monitor(of: record.id)?.current.signals.machine"))
    XCTAssertTrue(facts.contains("lastOwnerInputAt: machine?.lastUserInputAt, hasUnsentDraft: machine?.hasUnsentDraft ?? false)"), "review HIGH-1")
    // The launcher tells the watch when a resumed pane starts, through the planner (as the rotation's rollback is installed).
    let launcher = try Self.code("Sources/Orchestration/AgentLauncher.swift")
    let resume = try Self.body(after: "private func resume(", in: launcher)
    XCTAssertTrue(resume.contains("automation?.resumedPaneStarted(outcome.id)\n    return outcome"))
    let planner = try Self.code("Sources/Orchestration/Automation/AgentAutomationLaunchPlanner.swift")
    let started = try Self.body(after: "func resumedPaneStarted(_ pane: UUID)", in: planner)
    XCTAssertEqual(Self.lines(started), ["let watch = lock.withLock { resumeWatch }", "watch?(pane)"])
  }

  /// ⟲ review-f4 N2: a pane gone for good — the board's departure, which the signals service's `leave`
  /// starts (`AgentPaneSlotsSourceTests` pins that) — takes its watch and its slot at once, not at a tick
  /// that runs only while some pane is at its limit. `stop` lets go of the board.
  func testAPaneGoneForGoodLeavesNoWatchOrSlot() throws {
    let service = try Self.code(Self.service)
    let start = try Self.body(after: "func start()", in: service)
    XCTAssertTrue(start.contains("departureObserver = hub.board.addDepartureObserver { [weak self] pane in self?.paneLeft(pane) }"))
    let left = try Self.body(after: "private func paneLeft(_ pane: UUID)", in: service)
    XCTAssertEqual(Self.lines(left), ["forgetWaitIfClosed(pane)", "forget(pane)", "keepTimer()"], "#86 I8 LOW-2: an owner's close drops its saved wait")
    let stop = try Self.body(after: "func stop()", in: service)
    XCTAssertTrue(stop.contains("if let departureObserver { hub.board.removeDepartureObserver(departureObserver) }"))
    let forget = try Self.body(after: "private func forget(_ pane: UUID)", in: service)
    XCTAssertTrue(forget.contains("watches[pane] = nil"))
    XCTAssertTrue(forget.contains("var slot = slots.removeValue(forKey: pane) ?? LimitBannerSlot()"))
  }

  /// ⟲ The service publishes only on its own `.limit` slot through `LimitBannerSlot` (tested in
  /// OrchestrationCore): before each update it looks whether the board still holds its banner — Do
  /// Nothing clears the slot, F5's offer shares it — and then the watch stays quiet and the slot is never
  /// cleared from under its new owner. A new limit tells the agent's arbiter (A16, I20); F5 pins that Keep
  /// working's handoff waits for it (review-f4 B3).
  func testTheBoardAndTheArbiterGetTheWatchsAnswers() throws {
    let service = try Self.code(Self.service)
    let show = try Self.body(after: "private func show(_ change: LimitWatchEffects.BannerChange, pane: UUID)", in: service)
    XCTAssertTrue(show.contains("switch slot.applying(change) {"))
    XCTAssertTrue(show.contains("case .publish(let banner): hub.board.publish(banner, pane: pane)"))
    XCTAssertTrue(show.contains("case .clear: hub.board.clear(.limit, pane: pane)"))
    XCTAssertEqual(service.components(separatedBy: "hub.board.clear(").count - 1, 2, "only show and forget clear")
    let forget = try Self.body(after: "private func forget(_ pane: UUID)", in: service)
    XCTAssertTrue(forget.contains("_ = slot.noteBoard(hub.board.state, pane: pane, at: Date())"))
    XCTAssertTrue(forget.contains("if slot.applying(.clear) == .clear { hub.board.clear(.limit, pane: pane) }"))
    let update = try Self.body(after: "private func update(_ pane: UUID, agent: AgentRef?, events: [PaneSignalEvent]", in: service)
    XCTAssertTrue(update.contains("if slot.noteBoard(hub.board.state, pane: pane, at: Date()) { watch = watch.notingDismissed() }"))
    let noteBoard = try XCTUnwrap(update.range(of: "slot.noteBoard("))
    let updating = try XCTUnwrap(update.range(of: "watch.updating("))
    XCTAssertTrue(noteBoard.lowerBound < updating.lowerBound, "the dismissal is noted before the update answers")
    let carryOut = try Self.body(after: "private func carryOut(", in: service)
    XCTAssertTrue(carryOut.contains("show(effects.banner, pane: pane)"))
    // step 6 U2: owned by the `.limit` slot as this update left it, read after `show`.
    XCTAssertTrue(carryOut.contains("let banner = hub.board.banners(for: pane).first { $0.source == .limit }"))
    XCTAssertTrue(
      carryOut.contains(
        "id: notice.id, title: notice.title, body: notice.body, about: .limit(notice.kind, pane: pane, banner: banner))"))
    let shows = try XCTUnwrap(carryOut.range(of: "show(effects.banner, pane: pane)"))
    let posts = try XCTUnwrap(carryOut.range(of: "AgentNotice.post("))
    XCTAssertTrue(shows.lowerBound < posts.lowerBound, "the banner is on the board before its notice names it")
    XCTAssertTrue(carryOut.contains("if effects.newLimitHit != nil, let agent, let registry = hub.registry {"))
    XCTAssertTrue(carryOut.contains("handOffOrder.limitHit(pane) { await registry.arbiter(for: agent.agentID).limitHit() }"))
  }

  /// ⟲ review-f4 B2: after a wake the service asks for the account's next reading through the poll
  /// schedule (within its backoff), never "Refresh now" (every account and a sign-in check).
  func testAWakeAsksForAReadingWithinTheBackoff() throws {
    let service = try Self.code(Self.service)
    XCTAssertFalse(service.contains(".refresh("), "Refresh now skips the backoff")
    XCTAssertTrue(
      service.contains(
        "if effects.refreshUsage, let subscription = watches[pane]?.subscription { hub.usage?.requestReading(for: subscription) }"))
    let store = try Self.body(after: "func requestReading(for subscription: Subscription)", in: Self.code("Sources/Usage/UsageStore.swift"))
    XCTAssertEqual(Self.lines(store), ["monitor.requestReading(subscription)"])
  }

  /// ⟲ P3-Q5: usage is turned on only by the owner's Turn On Usage click — nowhere else in the service.
  func testUsageIsTurnedOnOnlyByTheOwnersClick() throws {
    let service = try Self.code(Self.service)
    XCTAssertEqual(service.components(separatedBy: "setEnabled(").count - 1, 1)
    XCTAssertTrue(service.contains("if effects.turnOnUsage { hub.usage?.setEnabled(true) }"))
  }

  /// The usage store reaches the services through the hub, wired once by `AppModel`.
  func testAppModelHandsTheHubTheUsageStore() throws {
    XCTAssertTrue(try Self.code("Sources/AppModel.swift").contains("automationHub?.usage = usage"))
    XCTAssertTrue(try Self.code("Sources/Orchestration/Automation/AgentAutomationHub.swift").contains("weak var usage: UsageStore?"))
  }

  /// ⟲ review-cx LOW-b: the watch's clock carries the Mac's last wake (`kern.waketime`), so a limit read
  /// at a wake but written before the sleep re-checks first; awake time stays the monotonic clock.
  func testTheWatchsClockCarriesTheMacsLastWake() throws {
    let facts = try Self.body(after: "private func facts(", in: Self.code(Self.service))
    XCTAssertTrue(
      facts.contains("clock: ResumeClock(wall: Date(), awake: BoundedProcess.awakeUptime(), lastWake: BoundedProcess.lastWake()),"))
  }
}
