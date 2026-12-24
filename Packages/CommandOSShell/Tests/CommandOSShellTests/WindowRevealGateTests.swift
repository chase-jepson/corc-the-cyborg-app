import XCTest

@testable import CommandOSShell

/// A notification click on a playbook result did nothing visible with every window closed (the app
/// keeps running) or with only Settings or Help open: only a window's view held `openWindow`. The app
/// now opens the Playbooks window itself, and the gate decides when: once per click, after launch and
/// an opener, never after the click was dropped.
final class WindowRevealGateTests: XCTestCase {
  /// The app at rest: launched, and the menu bar's commands handed over their opener.
  private func readyGate() -> WindowRevealGate<String> {
    var gate = WindowRevealGate<String>()
    XCTAssertNil(gate.openerArrived())
    XCTAssertNil(gate.launchFinished())
    return gate
  }

  func testAClickOpensAtOnceWhenTheAppIsReady() {
    var gate = readyGate()

    XCTAssertEqual(gate.requested("run-1"), "run-1")
  }

  /// The menu bar's commands are built before launch ends (lane-reveal probe), so a click that launched
  /// CommandOS finds an opener but must wait: a window opened mid-launch stops SwiftUI from opening the
  /// main window at all.
  func testAClickThatLaunchedTheAppWaitsForLaunchToFinish() {
    var gate = WindowRevealGate<String>()
    XCTAssertNil(gate.openerArrived())

    XCTAssertNil(gate.requested("run-1"), "opened before the main window: SwiftUI would skip it")
    XCTAssertEqual(gate.launchFinished(), "run-1")
  }

  func testAClickBeforeTheOpenerWaitsForIt() {
    var gate = WindowRevealGate<String>()
    XCTAssertNil(gate.launchFinished())

    XCTAssertNil(gate.requested("run-1"))
    XCTAssertEqual(gate.openerArrived(), "run-1")
  }

  /// SwiftUI rebuilds the commands' body (and hands the opener over again) whenever what it reads
  /// changes: a click must not open the window again each time.
  func testAClickOpensOnceThoughTheOpenerArrivesAgain() {
    var gate = WindowRevealGate<String>()
    XCTAssertNil(gate.openerArrived())
    XCTAssertNil(gate.requested("run-1"))
    XCTAssertEqual(gate.launchFinished(), "run-1")

    XCTAssertNil(gate.openerArrived(), "a rebuild opened the window again")
    XCTAssertNil(gate.openerArrived())
  }

  func testAClickOpenedAtOnceIsNotOpenedAgainByARebuild() {
    var gate = readyGate()
    XCTAssertEqual(gate.requested("run-1"), "run-1")

    XCTAssertNil(gate.openerArrived(), "a rebuild opened the window again")
  }

  /// The route drops a request no window took (`revealLifetime`): a launch or an opener that comes
  /// later must not pop the window up long after the click.
  func testADroppedClickNeverOpensLater() {
    var gate = WindowRevealGate<String>()
    XCTAssertNil(gate.requested("run-1"))

    gate.dropped("run-1")

    XCTAssertNil(gate.openerArrived())
    XCTAssertNil(gate.launchFinished())
  }

  func testDroppingAnOlderClickKeepsTheNewerOne() {
    var gate = WindowRevealGate<String>()
    XCTAssertNil(gate.requested("run-1"))
    XCTAssertNil(gate.requested("run-2"))

    gate.dropped("run-1")

    XCTAssertNil(gate.openerArrived())
    XCTAssertEqual(gate.launchFinished(), "run-2", "only the newest waiting click opens")
  }

  /// Each click is its own request: clicking the same run's notification again (after closing the
  /// window) opens it again.
  func testEveryClickOpensEvenForTheSameRun() {
    var gate = readyGate()

    XCTAssertEqual(gate.requested("run-1"), "run-1")
    XCTAssertEqual(gate.requested("run-1"), "run-1")
  }
}

/// The App's use of the gate (the app has no test target). Each pin is a silent failure: without it a
/// notification click again opens nothing while no window is open, or opens mid-launch.
final class PlaybookRevealWiringSourceTests: XCTestCase {
  private static let appSources = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CommandOSShellTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CommandOSShell
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root
    .appendingPathComponent("App/Sources")

  private func code(_ path: String) throws -> String {
    ToolbarSourcePin.withoutComments(
      try String(contentsOf: Self.appSources.appendingPathComponent(path), encoding: .utf8))
  }

  func testTheMenuBarHoldsTheWindowOpener() throws {
    let commands = try ToolbarSourcePin.block(after: ".commands", in: try code("CommandOSApp.swift"))
    XCTAssertTrue(commands.contains("PlaybookRevealCommands()"), "no opener: a click opens nothing with no window open")
  }

  /// lane-reveal probe (2026-09-30): SwiftUI never builds a commands body that is `EmptyCommands()`
  /// or a view alone, so the opener would never arrive.
  func testTheOpenerIsHandedOverFromABodySwiftUIBuilds() throws {
    let body = try ToolbarSourcePin.block(
      after: "var body: some Commands", in: try code("Playbooks/PlaybookRevealCommands.swift"))
    XCTAssertTrue(body.contains("PlaybookNotificationRoute.useWindowOpener(openWindow)"))
    XCTAssertTrue(body.contains("CommandGroup("), "SwiftUI skips a body with no command group")
    XCTAssertFalse(body.contains("EmptyCommands()"), "SwiftUI never builds an EmptyCommands body")
  }

  func testAClickThatLaunchedTheAppOpensOnceLaunchHasFinished() throws {
    let didFinish = try ToolbarSourcePin.block(
      after: "func applicationDidFinishLaunching", in: try code("AppDelegate.swift"))
    XCTAssertTrue(didFinish.contains("PlaybookNotificationRoute.launchFinished()"))
  }

  // The route itself (review-reveal LOW-1): with any of these a no-op, every gate test stays green
  // while a click in the running app opens nothing.

  private func route(_ function: String) throws -> String {
    try ToolbarSourcePin.block(after: function, in: try code("Playbooks/PlaybookNotificationRoute.swift"))
  }

  /// A notification click goes through `open(run:)`, which Corc's bubble shares (step 6 U2).
  func testAClickOpensWhatTheGateReturns() throws {
    XCTAssertTrue(try route("static func open(notificationID: String)").contains("open(run: run)"))
    XCTAssertTrue(try route("static func open(run: PlaybookRunRef)").contains("bringForward(gate.requested(run))"))
  }

  /// The drop runs on the lifetime timer: dropped at once, a click waiting on launch would never open.
  func testAClickIsDroppedFromTheGateOnlyAfterItsLifetime() throws {
    let open = try route("static func open(run: PlaybookRunRef)")
    let sleep = try XCTUnwrap(open.range(of: "Task.sleep(for: revealLifetime)"), "the drop timer moved; re-pin")
    let drop = try XCTUnwrap(open.range(of: "gate.dropped(run)"), "a dropped click could open long after it")
    XCTAssertLessThan(sleep.lowerBound, drop.lowerBound, "dropped before its lifetime ran out")
  }

  func testAWaitingClickOpensWhenTheOpenerOrLaunchArrives() throws {
    XCTAssertTrue(try route("static func useWindowOpener").contains("bringForward(gate.openerArrived())"))
    XCTAssertTrue(try route("static func launchFinished()").contains("bringForward(gate.launchFinished())"))
  }

  func testBringingForwardOpensThePlaybooksWindow() throws {
    XCTAssertTrue(try route("private static func bringForward").contains("openWindow?(id: PlaybooksView.windowID)"))
  }
}
