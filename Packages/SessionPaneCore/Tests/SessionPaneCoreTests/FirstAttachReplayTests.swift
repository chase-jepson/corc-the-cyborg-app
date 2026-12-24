import CommandOSShell
import Darwin
import Foundation
import TerminalCore
import XCTest

@testable import SessionPaneCore

/// Replay at adopt over a real PTY pane (core-three I1b #6, I28; I1c's `AdoptedSuccessorReplay`): a
/// staged successor's headless terminal is the pane's consumer from spawn; the view's first attach
/// replays and takes its place. Every frame must be answered exactly once: by the headless terminal
/// if it got the frame, else by the view. `FirstAttachReplay` tags what the view must not answer.
final class FirstAttachReplayTests: XCTestCase {
  private let fixtures = SpawnedFixtures()

  override func tearDown() {
    registries = []
    fixtures.killSurvivors()
    FixtureSessionReaper.killLeftoverSessions()
    super.tearDown()
  }

  /// The view's frames, from any thread: whether its answers were dropped, and whether the frame came
  /// while the attach ran.
  private final class Frames: @unchecked Sendable {
    private let lock = NSLock()
    private var frames: [(sequence: UInt64, isDropped: Bool, duringAttach: Bool)] = []
    private var attaching = false

    func add(_ sequence: UInt64, isDropped: Bool) {
      lock.withLock { frames.append((sequence, isDropped, attaching)) }
    }

    func setAttaching(_ value: Bool) { lock.withLock { attaching = value } }
    var all: [(sequence: UInt64, isDropped: Bool, duringAttach: Bool)] { lock.withLock { frames } }
  }

  private func printed(_ pane: SessionPane, _ text: String) -> Bool {
    String(decoding: pane.scrollback.snapshot.flatMap(\.bytes), as: UTF8.self).contains(text)
  }

  /// The staged pane's headless terminal: it consumes (answers) frames until adopt asks for its last
  /// consumed sequence, then consumes nothing more, though it stays the pane's consumer until the view
  /// takes its place.
  private final class Headless: @unchecked Sendable {
    private let lock = NSLock()
    private var consumed: [UInt64] = []
    private var ignored: [UInt64] = []
    private var isStopped = false

    func receive(_ sequence: UInt64) {
      lock.withLock { isStopped ? ignored.append(sequence) : consumed.append(sequence) }
    }

    /// Adopt: the last frame consumed; nothing is consumed after.
    func stop() -> UInt64? {
      lock.withLock {
        isStopped = true
        return consumed.last
      }
    }

    var answered: [UInt64] { lock.withLock { consumed } }
    var unanswered: [UInt64] { lock.withLock { ignored } }
  }

  /// The fake CLI prints a frame every tick until `stopFile` exists, then "frames end". The test ends
  /// it, not a fixed count: under load each wake-up of a nice-19 child cost ~75 ms, whatever the tick
  /// asked for, so 400 ticks outlasted the wait for the last frame. It forks nothing (`zselect`, not
  /// `sleep`); the cap only bounds it if the test never gets that far.
  private func launchPrinter(stopFile: URL) throws -> SessionPane {
    let registry = SessionRegistry(launcher: SessionLauncher(launchEnvironment: ProcessLaunchEnvironment(base: [:])))
    registries.append(registry)
    let script = """
      zmodload zsh/zselect
      for i in {1..3000}; do [[ -e $1 ]] && break; print "frame $i"; zselect -t 1; done
      print "frames end"; zselect -t 200
      """
    let id = fixtures.record(
      registry,
      try registry.create(
        request: SessionLaunchRequest(
          commandName: "zsh", configuredExecutablePath: "/bin/zsh",
          arguments: ["-f", "-c", script, "zsh", stopFile.path], projectDirectory: NSTemporaryDirectory())))
    return try XCTUnwrap(registry.pane(id))
  }

  /// A frame the view answered while the attach ran, newer than every window frame: a live frame.
  private func liveFrameCame(_ viewed: Frames, _ headless: Headless) -> Bool {
    let lastWindowFrame = headless.unanswered.max() ?? 0
    return viewed.all.contains { !$0.isDropped && $0.duringAttach && $0.sequence > lastWindowFrame }
  }

  private var registries: [SessionRegistry] = []

  /// ⟲ Each frame is answered exactly once across stage and adopt (I28, corc4's ruling). Frames the
  /// headless terminal consumed are replayed and not answered by the view. Frames that landed after
  /// its last read but before the view attached (the window) are replayed AND answered by the view.
  /// Live frames — including those the read thread delivers while the attach still runs — are
  /// answered by the view.
  func testEveryFrameIsAnsweredOnceAcrossStageAndAdopt() throws {
    let stopFile = FileManager.default.temporaryDirectory.appendingPathComponent("replay-stop-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: stopFile) }
    let pane = try launchPrinter(stopFile: stopFile)
    let headless = Headless()
    pane.focus { frame in headless.receive(frame.sequence) }
    // Waits leave room for a loaded Mac: a passing run ends as soon as the condition holds.
    XCTAssertTrue(waitUntil(timeout: 30) { headless.answered.count >= 20 }, "the fake CLI printed nothing")
    let bound = try XCTUnwrap(headless.stop())
    // The window: frames go on landing (and reach the stopped headless terminal) before the view attaches.
    XCTAssertTrue(waitUntil(timeout: 30) { headless.unanswered.count >= 5 }, "no frame landed in the window")

    let viewed = Frames()
    let replay = FirstAttachReplay(answeredThrough: bound)
    viewed.setAttaching(true)
    replay.attaching {
      pane.focus { frame in viewed.add(frame.sequence, isDropped: replay.isAnswered(frame.sequence)) }
      // The attach goes on after the frame host let go of its lock: the read thread delivers live
      // frames to the view meanwhile. It lasts until one came, however slowly the fake CLI prints.
      Thread.sleep(forTimeInterval: 0.2)
      _ = waitUntil(timeout: 30) { liveFrameCame(viewed, headless) }
    }
    viewed.setAttaching(false)
    FileManager.default.createFile(atPath: stopFile.path, contents: nil)
    XCTAssertTrue(waitUntil(timeout: 60) { printed(pane, "frames end") }, "the fake CLI never finished")
    Thread.sleep(forTimeInterval: 0.2)

    let byHeadless = Set(headless.answered)
    let dropped = viewed.all.filter(\.isDropped).map(\.sequence)
    let byView = viewed.all.filter { !$0.isDropped }.map(\.sequence)
    XCTAssertEqual(Set(dropped), byHeadless, "the view dropped a frame the headless terminal never answered, or answered one it did")
    XCTAssertTrue(Set(byView).isDisjoint(with: byHeadless), "a frame answered twice")
    XCTAssertTrue(Set(headless.unanswered).isSubset(of: Set(byView)), "a window frame nobody answered")
    XCTAssertEqual(byHeadless.union(byView), Set(viewed.all.map(\.sequence)), "a frame nobody answered")
    XCTAssertTrue(liveFrameCame(viewed, headless), "no live frame came while the attach ran")
  }

  /// ⟲ The window case, alone: a frame the view replays on the attaching thread but above the bound is
  /// answered by the view; one at or below it is not; nothing outside the attach is ever dropped.
  func testAReplayedFrameAboveTheBoundIsAnsweredByTheView() {
    let replay = FirstAttachReplay(answeredThrough: 7)
    var dropped: [UInt64] = []
    replay.attaching {
      for sequence: UInt64 in [6, 7, 8, 9] where replay.isAnswered(sequence) { dropped.append(sequence) }
    }
    XCTAssertEqual(dropped, [6, 7])
    XCTAssertFalse(replay.isAnswered(3), "outside the attach")
  }

  private func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if condition() { return true }
      usleep(5_000)
    }
    return condition()
  }
}
