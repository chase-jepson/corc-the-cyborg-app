import Foundation
import XCTest

/// The App has no test target: pins of how the grid shows an agent's automation (core-three F1, A18a).
/// The layouts are tested in SessionPaneCore, the words in AgentSignalsCore, the banner priority in
/// OrchestrationCore; these pin that the App uses exactly those. Comments are removed before anything is
/// matched.
final class AgentPaneSlotsSourceTests: XCTestCase {
  private static let app = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CommandOSShellTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CommandOSShell
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root
    .appendingPathComponent("App/Sources")

  private static func code(_ path: String) throws -> String {
    ToolbarSourcePin.withoutComments(try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8))
  }

  /// The body of the first `marker` in `code`, from its `{` to the matching `}`.
  private static func body(after marker: String, in code: String) throws -> String {
    let start = try XCTUnwrap(code.range(of: marker), "no \(marker)")
    let open = try XCTUnwrap(code.range(of: "{", range: start.upperBound..<code.endIndex))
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

  private static let presenter = "Orchestration/Context/PaneAutomationPresenter.swift"
  private static let reader = "Orchestration/Context/AgentCellReader.swift"
  private static let gridFiles = [
    "Sessions/SessionGridView.swift", "Sessions/SessionCellView.swift", "Sessions/SessionGridModel.swift",
    "Sessions/SessionsLane.swift", reader,
  ]

  /// Show Details opens History; keep the board's failed-rotation words visible there, including when
  /// lineage is still loading or cannot be read.
  func testHistoryShowsTheFailedRotationReasonBeforeLoadingLineage() throws {
    let controller = try Self.code("Orchestration/Automation/AgentAutomationController.swift")
    XCTAssertTrue(controller.contains("RotationHistoryNotice.failure(in: hub.board.banners(for: pane))"))
    let sheet = try Self.code("Orchestration/Rotation/RotationSheets.swift")
    let history = try Self.body(after: "struct RotationHistorySheet: View", in: sheet)
    XCTAssertTrue(history.contains("failureNotice = automation.rotationHistoryNotice(pane: sheet.pane)"))
    XCTAssertTrue(history.contains("sheet.failureNotice ?? failureNotice"))
    XCTAssertTrue(history.contains("RotationSheetNote(notice)"))
    let notice = try XCTUnwrap(history.range(of: "RotationSheetNote(notice)"))
    let loading = try XCTUnwrap(history.range(of: "switch load"))
    XCTAssertLessThan(notice.lowerBound, loading.lowerBound)
    let follow = try Self.code("Orchestration/Rotation/PaneAutomationSheet+Follow.swift")
    XCTAssertTrue(follow.contains("failureNotice: failureNotice"))
    let bubble = try Self.code("Corc/Bubble/CorcAskDispatcher.swift")
    let opening = try Self.body(after: "private func openSheet(_ kind: PaneAutomationSheetKind", in: bubble)
    let capture = try XCTUnwrap(opening.range(of: "let notice = dependencies.automation.flatMap"))
    let delay = try XCTUnwrap(opening.range(of: "whenProjectShows(project"))
    XCTAssertLessThan(capture.lowerBound, delay.lowerBound, "capture before bubble presentation can wait for the grid")
    XCTAssertTrue(opening.contains("failureNotice: notice"))
  }

  /// ⟲ (F1 #3) ONE banner per cell, by the board's one priority rule: each agent cell's reader passes it the
  /// board's `primary(for:at:)` and nothing else, and the cell takes a single banner.
  func testACellShowsOnlyTheBoardsPrimaryBanner() throws {
    let presenter = try Self.code(Self.presenter)
    XCTAssertTrue(
      presenter.contains(
        "func banner(_ pane: SessionPane, now: Date) -> PaneAutomationBanner? {\n"
          + "    if let fake { return fake.sample(label: pane.metadata.label)?.banner }\n"
          + "    return automation?.hub.board.primary(for: pane.id, at: now)\n  }"))
    let reader = try Self.code(Self.reader)
    XCTAssertTrue(reader.contains("let banner = presenter.banner(pane, now: now)\n"))
    XCTAssertTrue(reader.contains("banner: banner,\n      bannerContent: banner.map { presenter.content($0, pane: pane.id) },"))
    XCTAssertTrue(reader.contains("let banner: PaneAutomationBanner?\n"))
    XCTAssertTrue(reader.contains("let bannerContent: SessionCellBannerContent?\n"))
    let cell = try Self.code("Sessions/SessionCellView.swift")
    XCTAssertTrue(cell.contains("let automation: AgentCellAutomation\n"))
    // review-f1 M1: the cell is the tested stack, which top-aligns, clips after its frame, and goes compact.
    XCTAssertTrue(
      cell.contains(
        "SessionCellStack(\n      banner: automation.bannerContent, minimumHeight: Self.minimumHeight,\n"
          + "      terminalKeepHeight: Self.terminalKeepHeight,"))
    XCTAssertFalse(cell.contains(".clipShape("), "the cell clips again outside the stack")
    for file in Self.gridFiles + [Self.presenter] {
      let source = try Self.code(file)
      XCTAssertFalse(source.contains("banners(for:"), "\(file) reads every banner")
      XCTAssertFalse(source.contains("[PaneAutomationBanner]"), "\(file) holds a list of banners")
    }
  }

  /// ⟲ (F1 #4, A18a) The grid reaches the services only through `AgentAutomationControlling`, and a menu
  /// click asks the seam again before it acts: an item that went off meanwhile does nothing.
  func testTheGridReachesTheServicesOnlyThroughTheSeam() throws {
    let presenter = try Self.code(Self.presenter)
    XCTAssertTrue(
      presenter.contains(
        "guard let automation, automation.availability(Self.action(for: command), pane: pane).isAvailable else { return nil }"))
    XCTAssertTrue(presenter.contains("automation.rotateNow(pane: pane)"))
    // The opt-out sets the value the menu showed it would turn to (review-f1 B12), never a flip of now.
    XCTAssertTrue(presenter.contains("automation.setRotationOptOut(optOut, pane: pane)"))
    XCTAssertFalse(presenter.contains("!automation.isRotationOptedOut"))
    XCTAssertTrue(
      try Self.code("Sessions/SessionGridView.swift").contains(
        "onRotationOptOut: { optOut in presenter?.setRotationOptOut(optOut, pane: pane.id) },"))
    XCTAssertTrue(presenter.contains("automation?.perform(action, pane: pane)"))
    for file in Self.gridFiles + [Self.presenter] {
      let source = try Self.code(file)
      for service in [".rotation.", ".messaging.", ".limits.", ".failover.", ".injector"] {
        XCTAssertFalse(source.contains(service), "\(file) reaches a service past the seam: \(service)")
      }
    }
  }

  /// ⟲ (F4) A banner button whose seam action can't run now shows off with the seam's reason: Hand Off,
  /// Rotate Now, Start Fresh Session (Rotate Now's seam, review-anyver delta LOW-D4: off on a paused pane, as its click
  /// is), Show Pane and Show Handoff ask the seam.
  func testABannerButtonTheSeamCannotRunIsOff() throws {
    let presenter = try Self.code(Self.presenter)
    for pair in [
      "case .rotateNow, .startFreshSession: .rotateNow", "case .handOffNow: .handOffNow",
      "case .showPane: .resume", "case .showHandoff: .showHandoff",
    ] {
      XCTAssertTrue(presenter.contains(pair), pair)
    }
    XCTAssertTrue(
      presenter.contains("SessionCellBannerButton(button.title, unavailableReason: offReason(of: button.action, pane: pane))"))
    XCTAssertTrue(
      try String(
        contentsOf: Self.app.deletingLastPathComponent().deletingLastPathComponent()
          .appendingPathComponent("Packages/SessionPaneCore/Sources/SessionPaneCore/UI/SessionCellBanner.swift"),
        encoding: .utf8
      ).contains(".disabled(button.unavailableReason != nil)\n      .help(button.unavailableReason ?? button.title)"))
  }

  /// ⟲ (F1 #1–#2) The header chip and the Agents list's Context column say the same words: both make
  /// them with `ContextMeterText` from the signals service's snapshot reading. The snapshot run's fake
  /// stays a snapshot run's.
  func testTheHeaderAndTheAgentsListShowTheSameMeterWords() throws {
    XCTAssertTrue(
      try Self.code("Orchestration/Context/FakePaneAutomation.swift").contains(
        "guard SnapshotMode.isActive, AppDefaults.store.string(forKey: defaultsKey) == \"sample\" else { return nil }"))
    XCTAssertTrue(
      try Self.code(Self.presenter).contains(
        "let context = hub.signals.snapshots[pane].map { snapshot in\n      Self.chip(ContextMeterText(reading: snapshot.reading, now: now))"))
    XCTAssertTrue(
      try Self.code("Orchestration/AgentSessionsView.swift").contains(
        "app.automation?.hub.signals.snapshots[item.id].map { ContextMeterText(reading: $0.reading, now: now) }"))
  }

  /// ⟲ (I1c) The signals service also watches hidden staged successors (`automationPanes`): a cell and the
  /// Agents list read a snapshot only by the id of a pane they show, never by walking every snapshot, so
  /// no meter or banner shows for a pane that is not in the grid. ↻ N follows the grid's visible panes.
  func testOnlyAShownPaneGetsAMeter() throws {
    let readers = Self.gridFiles + [
      Self.presenter, "Orchestration/AgentSessionsView.swift", "Orchestration/Context/AgentTakeoverCounts.swift",
    ]
    // Every read of the snapshots is a subscript by one pane's id: no `.keys`, `.values`, `for … in`, map
    // or filter over them, however it is spelled (review-f1 delta p1).
    let walk = try NSRegularExpression(pattern: #"signals\.snapshots(?!\s*\[)"#)
    for file in readers {
      let source = try Self.code(file)
      let match = walk.firstMatch(in: source, range: NSRange(source.startIndex..., in: source))
      XCTAssertNil(match, "\(file) reads the snapshots other than by one shown pane's id")
      for list in ["automationPanes", "allPanes"] {
        XCTAssertFalse(source.contains(list), "\(file) walks the watched panes: \(list)")
      }
    }
    XCTAssertTrue(
      try Self.code("Sessions/SessionGridView.swift").contains(
        "await takeovers.follow(panes: { grid.visiblePanes.map(\\.id) }, automation: automation)"))
  }

  /// ⟲ (review-f1 B1) The snapshot fake stays a snapshot run's: the presenter's default is
  /// `FakePaneAutomation.snapshot` (nil on every normal launch), and no App file but the fake's own makes
  /// one — a fake built anywhere else would show fixed meters and banners in Chase's grid.
  func testOnlyASnapshotRunMakesTheFake() throws {
    XCTAssertTrue(
      try Self.code(Self.presenter).contains("var fake: FakePaneAutomation? = FakePaneAutomation.snapshot\n"))
    let files = try XCTUnwrap(FileManager.default.enumerator(at: Self.app, includingPropertiesForKeys: nil))
      .compactMap { $0 as? URL }
      .filter { $0.pathExtension == "swift" && $0.lastPathComponent != "FakePaneAutomation.swift" }
    XCTAssertGreaterThan(files.count, 50, "the scan found almost no files")
    for file in files {
      let source = ToolbarSourcePin.withoutComments(try String(contentsOf: file, encoding: .utf8))
      XCTAssertFalse(source.contains("FakePaneAutomation("), "\(file.lastPathComponent) makes a fake")
    }
  }

  /// ⟲ The snapshot fake's pending rotation is the live rule's banner (`RotationBanners`), so its words and
  /// buttons follow the rotation rulings (Q119's "don't carry over" line); it types no rotation banner itself.
  func testTheFakesPendingRotationIsTheLiveBanner() throws {
    let fake = try Self.code("Orchestration/Context/FakePaneAutomation.swift")
    XCTAssertTrue(
      fake.contains(
        "RotationBanners.display(\n      RotationStatus(phase: .pending, reason: .context, wait: .notice(until: notBefore)),"))
    XCTAssertTrue(fake.contains("banner: pendingRotation(percent: 72, notBefore: now.addingTimeInterval(120))),"))
    XCTAssertFalse(fake.contains("source: .rotation"), "a rotation banner typed by hand")
  }

  /// ⟲ (review-f1 B8) Each agent cell reads only its own pane: the grid's body reads no snapshot and no
  /// board entry — every cell's `AgentCellReader` reads its own in its own body — and the pane menu's items
  /// are read only when the menu opens. The snapshots and the board are observed by pane (tested in
  /// SessionPaneCore and OrchestrationCore), so one pane's change runs only that cell's reader.
  func testEachCellReadsOnlyItsOwnPane() throws {
    let grid = try Self.code("Sessions/SessionGridView.swift")
    XCTAssertTrue(
      grid.contains("AgentCellReader(pane: pane, presenter: presenter, takeovers: takeovers, now: grid.now) { automation in"))
    XCTAssertTrue(grid.contains("menuEntries: { presenter?.menuEntries(pane) ?? [] },"))
    for read in ["presenter.marks(", "presenter.banner(", "presenter.content(", "presenter?.banner(", "presenter?.marks(",
      ".board.", "signals.snapshots", "takeovers.count("]
    {
      XCTAssertFalse(grid.contains(read), "the grid reads a pane's automation itself: \(read)")
    }
    XCTAssertTrue(try Self.code(Self.reader).contains("var body: some View {\n    content(automation)\n  }"))
    let cell = try Self.code("Sessions/SessionCellView.swift")
    XCTAssertTrue(cell.contains("let menuEntries: () -> [PaneMenuEntry]\n"))
    XCTAssertEqual(cell.components(separatedBy: "PaneMenuContent(entries: menuEntries,").count - 1, 2)
    XCTAssertFalse(cell.contains("menuEntries()"), "the cell reads the menu's items as it draws")
    let signals = try Self.code("Orchestration/Signals/AgentSignalsService.swift")
    XCTAssertTrue(signals.contains("let snapshots = KeyedObservable<UUID, AgentPaneSnapshot>()\n"))
    XCTAssertTrue(
      try Self.code("Orchestration/Automation/AgentAutomationHub.swift").contains("let board = PaneAutomationBoard()\n"))
    // The App's `AutomationBoard/` holds only `AutomationTurnOrigins` (review-hyg8): no App file declares a
    // board of its own again, observed as a whole.
    XCTAssertTrue(try Self.code("Orchestration/AutomationBoard/AutomationTurnOrigins.swift").contains("final class AutomationTurnOrigins {"))
    let sources = try XCTUnwrap(FileManager.default.enumerator(at: Self.app, includingPropertiesForKeys: nil))
      .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
    XCTAssertGreaterThan(sources.count, 50, "the App's sources were not found")
    for file in sources {
      let code = ToolbarSourcePin.withoutComments(try String(contentsOf: file, encoding: .utf8))
      XCTAssertFalse(code.contains("class PaneAutomationBoard"), "\(file.lastPathComponent): the App has its own board again")
    }
  }

  /// ⟲ (review-hyg8) The pane menu never opens empty: whether a cell has one is decided in ONE place,
  /// `hasPaneMenu`, as the cell draws, and the items read when it opens never decide it again. An agent
  /// gone in the second since the cell drew gets every item off, with the seam's reason.
  func testThePaneMenuIsDecidedInOnePlace() throws {
    let presenter = try Self.code(Self.presenter)
    let has = try Self.body(after: "func hasPaneMenu(_ pane: SessionPane) -> Bool", in: presenter)
    XCTAssertTrue(has.contains("if let fake { return fake.sample(label: pane.metadata.label) != nil }"))
    XCTAssertTrue(has.contains("return automation?.hub.agent(ofPane: pane.id) != nil"))
    let entries = try Self.body(after: "func menuEntries(_ pane: SessionPane) -> [PaneMenuEntry]", in: presenter)
    for decides in ["agent(ofPane:", "sample("] {
      XCTAssertFalse(entries.contains(decides), "the items decide again whether there is a menu: \(decides)")
    }
    XCTAssertTrue(entries.contains("return PaneMenuCommand.allCases.map { command in"))
    let controller = try Self.code("Orchestration/Automation/AgentAutomationController.swift")
    let availability = try Self.body(
      after: "func availability(_ action: AgentAutomationAction, pane: UUID) -> AutomationAvailability", in: controller)
    XCTAssertTrue(
      availability.hasPrefix(
        "\n    guard let agent = hub.agent(ofPane: pane) else { return .unavailable(\"This pane runs no agent Corc launched.\") }"),
      "an item for a pane with no agent is off and says why")
  }

  /// ⟲ (review-f1 B3) A pane gone for good — closed, discarded, replaced, or a predecessor the launcher has
  /// ended — loses every banner and badge any service left on it, after its input lock. A retiring one
  /// keeps the lock's banner until then: leaving the list alone takes none (`PaneDepartures`, tested in
  /// AgentSignalsCore; the lock's own pin is SuccessorWiringSourceTests').
  func testAPaneGoneForGoodLosesItsBannersAndBadges() throws {
    let signals = try Self.code("Orchestration/Signals/AgentSignalsService.swift")
    XCTAssertTrue(signals.contains("    for id in step.gone { leave(id) }\n"))
    XCTAssertTrue(
      signals.contains(
        "private func leave(_ id: UUID) {\n    relaunchOffers[id] = nil\n    setInputLock(false, pane: id)\n    setPlanModeWait(false, pane: id)\n    hub.board.clearAll(pane: id)\n  }"))
    let start = try XCTUnwrap(signals.range(of: "private func stopWatching(_ id: UUID) {"))
    let end = try XCTUnwrap(signals.range(of: "\n  }\n", range: start.upperBound..<signals.endIndex))
    XCTAssertFalse(
      signals[start.upperBound..<end.lowerBound].contains("clearAll("),
      "a pane that left the list loses its lock's banner while it retires")
  }

  /// ⟲ (review-f1 B7) The snapshot fake's Codex sample reads before its self-check saw a turn end, so a snapshot shows
  /// its `~` and its "Estimate" hover.
  func testTheFakesCodexSampleIsAnEstimate() throws {
    let fake = try Self.code("Orchestration/Context/FakePaneAutomation.swift")
    let codex = try XCTUnwrap(fake.range(of: "\"codex·personal·sol\": Sample("))
    let reading = try XCTUnwrap(fake.range(of: "takeovers:", range: codex.upperBound..<fake.endIndex))
    XCTAssertTrue(
      fake[codex.upperBound..<reading.lowerBound].contains("caveats: [.signalsUnconfirmed(waitingFor: nil)]"))
  }

  /// ⟲ lane-anyver: the snapshot fake's paused Claude pane is the live banner of a change its self-check found
  /// (`PausedVersionBanner`, `WritePause.contractChanged`), with no button — no Claude version is ever paused by its
  /// number, so there is nothing to allow.
  func testTheFakesPausedClaudeSampleIsAChangedContract() throws {
    let fake = try Self.code("Orchestration/Context/FakePaneAutomation.swift")
    XCTAssertTrue(fake.contains("private static let contractChanged = PausedVersionBanner.banner("))
    XCTAssertTrue(fake.contains(".contractChanged(.claude, version: \"2.1.311\""))
    XCTAssertTrue(fake.contains("        banner: contractChanged),"))
    XCTAssertFalse(fake.contains("Allow on This Version"), "a Claude version offered to allow")
    XCTAssertFalse(fake.contains("updated to"), "a Claude update typed as a pause")
  }

  /// ⟲ (review-f1 B14) The Agents list's ↻ N follows the counts on their own timeline while its tab shows,
  /// as the grid's does — not only when the list is read again.
  func testTheAgentsListFollowsTheTakeoverCounts() throws {
    let list = try Self.code("Orchestration/AgentSessionsView.swift")
    XCTAssertTrue(
      list.contains(
        ".task(id: isShown) { [launcher, takeovers, automation = app.automation] in\n      guard isShown else { return }\n"
          + "      await takeovers.follow(panes: { launcher.sessions().map(\\.id) }, automation: automation)\n    }"))
  }

  /// ⟲ A banner writes a percent as the meter chip does, with no space: "Context 72% — …", never
  /// "Context 72 %" (corc4, F1). Every string in the automation's App sources and Settings, in
  /// OrchestrationCore (F3's rotation banners live there) and in AgentSignalsCore's meter words is
  /// scanned (review-hyg8, review-f6 B2), so the banners F2–F5 publish keep it too (Help's topics have the
  /// same rule: HelpContentTests). Each literal is read whole (`SwiftStringLiterals`, review-f1 B11):
  /// nested interpolations and literals split with `+` are caught, a `%` modulo is not.
  func testBannersWritePercentsWithoutASpace() throws {
    let packages = Self.app.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Packages")
    let roots: [(folder: URL, leastFiles: Int)] = [
      (Self.app.appendingPathComponent("Orchestration"), 10),
      (Self.app.appendingPathComponent("Settings"), 3),
      (packages.appendingPathComponent("OrchestrationCore/Sources"), 10),
      (packages.appendingPathComponent("AgentSignalsCore/Sources/AgentSignalsCore/Display"), 1),
    ]
    var percents: [String: Int] = [:]
    for (root, leastFiles) in roots {
      let files = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        .compactMap { $0 as? URL }
        .filter { $0.pathExtension == "swift" }
      XCTAssertGreaterThanOrEqual(files.count, leastFiles, "the scan found almost no files in \(root.path)")
      for file in files {
        let source = try String(contentsOf: file, encoding: .utf8)
        percents[root.lastPathComponent, default: 0] += SwiftStringLiterals.texts(in: source).filter { $0.contains("%") }.count
        XCTAssertEqual(
          PercentSpacing.spacedPercents(in: source), [], "\(file.lastPathComponent) writes a space before % in a string")
      }
    }
    // "Orchestration" is not listed: its only `%` literals were NSLog's `%@` formats, gone with #89's Logger move; the spacing check above still scans it.
    for (folder, what) in [
      ("Settings", "the Automation tab"), ("Sources", "the rotation banners"),
      ("Display", "the meter chip"),
    ] {
      XCTAssertGreaterThan(percents[folder] ?? 0, 0, "\(what) writes a percent; finding none means the scan broke")
    }
  }

  /// (F1 #4) The grid hosts History, Show Handoff and Rotate To…; F3 fills the bodies in its own folder. What a
  /// sheet leaves for after it runs at its onDismiss (review-hres SH2).
  func testTheGridHostsTheRotationSheets() throws {
    let grid = try Self.code("Sessions/SessionGridView.swift")
    XCTAssertTrue(grid.contains(".sheet(item: automationSheet, onDismiss: grid.automationSheetClosed) { sheet in"))
    for body in ["RotationHistorySheet(", "RotationHandoffSheet(", "RotateToSheet("] {
      XCTAssertTrue(grid.contains(body), body)
      XCTAssertTrue(try Self.code("Orchestration/Rotation/RotationSheets.swift").contains("struct \(body.dropLast()): View"))
    }
  }
}
