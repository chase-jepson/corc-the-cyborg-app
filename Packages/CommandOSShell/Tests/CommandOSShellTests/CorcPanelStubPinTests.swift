import XCTest

/// Step 6 U1: the pins of the panel (`App/Sources/Corc/Panel/`). U1 edits THIS file and `CorcPanelSourcePinTests`,
/// and no other pin file. Source text only: the behavior (layout, placement, window settings, the sleep and wake
/// sequencing) is tested in `CorcAvatarCore` with real windows and the real director. These pins keep the App's glue
/// on those rules.
///
/// The file keeps its I0b name; the stub marker is gone, so the stub allow-list no longer applies to the panel.
final class CorcPanelStubPinTests: XCTestCase {
  static let service = "App/Sources/Corc/Panel/CorcPanelService.swift"
  static let panelFolder = "App/Sources/Corc/Panel"
  static let windowSource = "Packages/CorcAvatarCore/Sources/CorcAvatarHost/Panel/CorcPanelWindow.swift"

  /// Every Panel file's code (comments removed), joined.
  static func panelCode() throws -> String {
    try CorcPin.swiftFiles(under: panelFolder).map { try CorcPin.code($0) }.joined(separator: "\n")
  }

  func testThePanelFileExists() {
    CorcPin.assertFileExists(Self.service)
  }

  /// ⟲ U1 filled the stub: no Panel file keeps the marker.
  func testNoPanelFileKeepsTheStubMarker() throws {
    for path in try CorcPin.swiftFiles(under: Self.panelFolder) {
      XCTAssertFalse(try CorcPin.text(path).contains(CorcPin.marker), "\(path) still holds the I0 stub marker")
    }
  }

  /// ⟲ The panel conforms to every panel-side seam, so U2 and U3 can hold it through their narrow typealiases.
  func testThePanelConformsToEveryPanelSeam() throws {
    try CorcPin.assertConforms(
      Self.service, to: "CorcPanelHosting, CorcActivityReceiving, CorcAskCues, CorcAnswerCues, CorcKeyFocusing, CorcWorkspaceWindowShowing")
  }

  /// ⟲ The panel is never created in a snapshot run: `start()` leaves at once unless the run is live, and the init
  /// only assigns (no window, no web view, no timer, no monitor).
  func testThePanelIsNeverCreatedInASnapshotRun() throws {
    let code = try CorcPin.code(Self.service)
    let start = try XCTUnwrap(CorcPinBody.of("func start()", in: code), "start() is gone")
    let firstStatement = start.split(separator: "\n").first.map { $0.trimmingCharacters(in: .whitespaces) }
    XCTAssertEqual(firstStatement, "guard dependencies.isLive, !isStarted, !isStopped else { return }")
    let initBody = try XCTUnwrap(try CorcPin.initBody(of: Self.service), "no init")
    XCTAssertEqual(initBody.map { $0.trimmingCharacters(in: .whitespaces) }, ["self.dependencies = dependencies"])
    let panel = try Self.panelCode()
    // The only place a window, a web host or a monitor is built is behind `refresh()` / `start()`.
    for builder in ["CorcPanelWindow(", "CorcAvatarRunner(", "CorcKeyActivityWatch {", "CorcWorkspaceWatch {", "CorcScreenWatch("] {
      XCTAssertTrue(panel.contains(builder), "\(builder) is not built any more; re-pin this test")
    }
    let builtInStart = ["CorcKeyActivityWatch {", "CorcWorkspaceWatch {", "CorcScreenWatch("]
    for builder in builtInStart {
      XCTAssertTrue(start.contains(builder), "\(builder) must be built in start(), never in init")
    }
    XCTAssertTrue(
      try XCTUnwrap(CorcPinBody.of("private func makePanel()", in: try CorcPin.code(Self.panelFolder + "/CorcPanelService+Placement.swift"))).contains("CorcPanelWindow("))
  }

  /// ⟲ The panel is the package's `CorcPanelWindow` (non-activating, key only on request, out of the Window menu and
  /// ⌘`): the App builds no other window or panel class, and takes key only through `allowKey()`.
  func testThePanelIsTheNonActivatingCorcPanelWindowAndTakesKeyOnlyForTheField() throws {
    let panel = try Self.panelCode()
    for forbidden in ["NSPanel(", "NSWindow(", "NSWindowController", "makeKey", "becomeKey", "makeMain"] {
      let hits = panel.components(separatedBy: forbidden).count - 1
      // The one allowed `makeKeyAndOrderFront` is on the WORKSPACE window in showWorkspaceWindow.
      let allowed = forbidden == "makeKey" ? 1 : 0
      XCTAssertEqual(hits, allowed, "Panel code uses \(forbidden) \(hits) times")
    }
    XCTAssertTrue(panel.contains("workspace?.window?.makeKeyAndOrderFront(nil)"))
    let service = try CorcPin.code(Self.service)
    XCTAssertEqual(CorcPinBody.of("func takeKeyFocus()", in: service)?.trimmingCharacters(in: .whitespacesAndNewlines), "panel?.allowKey()")
    XCTAssertEqual(CorcPinBody.of("func resignKeyFocus()", in: service)?.trimmingCharacters(in: .whitespacesAndNewlines), "panel?.disallowKey()")
    let window = try CorcPin.code(Self.windowSource)
    XCTAssertTrue(window.contains("[.borderless, .nonactivatingPanel]"))
    XCTAssertTrue(window.contains("override var canBecomeKey: Bool { isKeyAllowed }"))
    XCTAssertTrue(window.contains("override var canBecomeMain: Bool { false }"))
    XCTAssertTrue(window.contains("isExcludedFromWindowsMenu = true"))
    let apply = try XCTUnwrap(CorcPinBody.of("public func apply(_ placement: CorcPanelPlacement)", in: window))
    let dockedStart = try XCTUnwrap(apply.range(of: "case .hidden, .docked:"))
    let floatingStart = try XCTUnwrap(apply.range(of: "case .floating(let onTop):"))
    let docked = String(apply[dockedStart.upperBound..<floatingStart.lowerBound])
    let floating = String(apply[floatingStart.upperBound...])
    XCTAssertTrue(docked.contains("collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle]"),
      "hidden and docked panels stay out of ⌘` cycling")
    XCTAssertTrue(floating.contains("collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]"),
      "both floating levels stay out of ⌘` cycling")
    let helper = try XCTUnwrap(CorcPinBody.of("private func releaseDockedKeyNow()", in: window))
    XCTAssertTrue(helper.contains("helper.collectionBehavior = [.ignoresCycle, .transient]"),
      "the temporary focus-transfer helper also stays out of ⌘` cycling")
    XCTAssertTrue(helper.contains("helper.isExcludedFromWindowsMenu = true"))
  }

  /// ⟲ Settings are read, never written: the panel assigns no `settings.` property and calls no reset.
  func testThePanelReadsSettingsAndNeverWritesThem() throws {
    let panel = try Self.panelCode()
    let assignment = try NSRegularExpression(pattern: #"settings\.\w+\s*(=|\+=|-=)[^=]"#)
    XCTAssertEqual(assignment.numberOfMatches(in: panel, range: NSRange(panel.startIndex..., in: panel)), 0, "the panel writes a setting")
    for forbidden in [".reset()", "UserDefaults.standard", ".setShellProgram"] {
      XCTAssertFalse(panel.contains(forbidden), "Panel code uses \(forbidden)")
    }
    // It reads the live settings the plan names.
    for read in ["settings.showsCorc", "settings.corcFloatsWhenMinimized", "settings.corcStaysOnTopWhileFloating", "settings.corcAnimates", "settings.corcSize"] {
      XCTAssertTrue(panel.contains(read), "the panel does not read \(read)")
    }
  }

  /// ⟲ The ask cues reach the director only through the conductor, which holds a cue back while Corc wakes
  /// (review-i0b (b)). A direct `.newAsk` or `.paneHeld` input would cut the wake.
  func testTheAskCuesGoThroughTheConductor() throws {
    let panel = try Self.panelCode()
    for direct in ["send(.newAsk)", "send(.paneHeld)", "send(.wake)"] {
      let allowed = direct == "send(.wake)" ? 1 : 0  // the hover wake
      XCTAssertEqual(panel.components(separatedBy: direct).count - 1, allowed, "Panel code sends \(direct) directly")
    }
    let service = try CorcPin.code(Self.service)
    XCTAssertEqual(CorcPinBody.of("func newAsk()", in: service)?.contains("runner?.conductor?.newAsk()"), true)
    XCTAssertEqual(CorcPinBody.of("func paneHeld()", in: service)?.contains("runner?.conductor?.paneHeld()"), true)
    XCTAssertEqual(CorcPinBody.of("func asksWaiting(_ count: Int)", in: service)?.contains("runner?.conductor?.asksWaiting(waitingCount)"), true)
    XCTAssertEqual(CorcPinBody.of("func paneActivity()", in: service)?.contains("runner?.conductor?.paneActivity()"), true)
  }

  /// ⟲ review-i0b (c): activity is a KEY press in any app window (a click alone is not activity). The watch is a
  /// key-down monitor, ignores repeats, and is built in `start()`, never in `init`.
  func testPaneActivityIsAKeyPressInAnyWindow() throws {
    let watch = try CorcPin.code(Self.panelFolder + "/CorcKeyActivityWatch.swift")
    XCTAssertTrue(watch.contains("addLocalMonitorForEvents(matching: .keyDown)"))
    XCTAssertFalse(watch.contains("mouseDown") || watch.contains("MouseDown"), "a click counts as activity")
    XCTAssertTrue(watch.contains("!event.isARepeat"))
    let start = try XCTUnwrap(CorcPinBody.of("func start()", in: try CorcPin.code(Self.service)))
    XCTAssertTrue(start.contains("keys = CorcKeyActivityWatch { [weak self] in self?.paneActivity() }"))
  }

  /// ⟲ review-i0b (d): a click on Corc sends `.userEngaged` itself; the interaction layer's click calls it.
  func testAClickOnCorcSendsUserEngaged() throws {
    let service = try CorcPin.code(Self.service)
    let click = try XCTUnwrap(CorcPinBody.of("func avatarClicked()", in: service))
    XCTAssertTrue(click.contains("send(.userEngaged)"))
    let placement = try CorcPin.code(Self.panelFolder + "/CorcPanelService+Placement.swift")
    XCTAssertTrue(placement.contains("content.interaction.onClick = { [weak self] in self?.avatarClicked() }"))
    XCTAssertTrue(placement.contains("content.interaction.onHover = { [weak self] in self?.avatarHovered() }"))
  }
}

/// The text of a function body: from the line holding `signature` to the matching closing brace.
enum CorcPinBody {
  static func of(_ signature: String, in code: String) -> String? {
    guard let start = code.range(of: signature), let open = code[start.upperBound...].firstIndex(of: "{") else { return nil }
    var depth = 0
    var index = open
    while index < code.endIndex {
      switch code[index] {
      case "{": depth += 1
      case "}":
        depth -= 1
        if depth == 0 { return String(code[code.index(after: open)..<index]) }
      default: break
      }
      index = code.index(after: index)
    }
    return nil
  }
}
