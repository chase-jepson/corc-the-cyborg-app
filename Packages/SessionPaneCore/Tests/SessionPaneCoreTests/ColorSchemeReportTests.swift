import CommandOSShell
import Darwin
import Foundation
import TerminalCore
import XCTest

@testable import SessionPaneCore

/// Themes plan §7 (TH4a: Mechanism A): a theme switch tells every pane whose program turned on
/// color-scheme reports (`CSI ? 2031 h`) with `CSI ? 997 ; 1|2 n`, and panes started before the switch
/// answer color queries with the new colors. Fixtures are zsh scripts in raw mode that print what they
/// read (ESC shown as `<ESC>`) or NONE when nothing arrives in time — never a real agent.
final class ColorSchemeReportTests: XCTestCase {
  private let fixtures = SpawnedFixtures()
  private var descriptorLimit: DescriptorLimitPin?

  override func setUp() {
    super.setUp()
    descriptorLimit = DescriptorLimitPin()
  }

  override func tearDown() {
    fixtures.killSurvivors()
    FixtureSessionReaper.killLeftoverSessions()
    descriptorLimit?.restore()
    super.tearDown()
  }

  private let dark = TerminalColors(
    foreground: .init(red: 0xE8E8, green: 0xE6E6, blue: 0xE3E3), background: .init(red: 0x1616, green: 0x1616, blue: 0x1A1A))
  private let light = TerminalColors(
    foreground: .init(red: 0x0F0F, green: 0x1A1A, blue: 0x3333), background: .init(red: 0xF7F7, green: 0xF8F8, blue: 0xFBFB))

  private func shellRequest(_ script: String) -> SessionLaunchRequest {
    SessionLaunchRequest(
      commandName: "zsh", configuredExecutablePath: "/bin/zsh", arguments: ["-f", "-c", script],
      projectDirectory: NSTemporaryDirectory())
  }

  /// An interactive zsh (`-i`, no rc files): it runs each command as its own foreground job and takes
  /// the terminal back afterwards, as the shell in a real pane does.
  private func interactiveShellRequest(_ script: String) -> SessionLaunchRequest {
    SessionLaunchRequest(
      commandName: "zsh", configuredExecutablePath: "/bin/zsh", arguments: ["-f", "-i", "-c", script],
      projectDirectory: NSTemporaryDirectory())
  }

  private func makeRegistry(source: LiveTerminalColors? = nil) -> SessionRegistry {
    let launcher = SessionLauncher(launchEnvironment: ProcessLaunchEnvironment(base: [:]))
    guard let source else { return SessionRegistry(launcher: launcher) }
    return SessionRegistry(launcher: launcher, answeringColorQueriesFrom: source)
  }

  private func output(of pane: SessionPane) -> String {
    String(decoding: pane.scrollback.snapshot.flatMap(\.bytes), as: UTF8.self)
  }

  private func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if condition() { return true }
      usleep(5_000)
    }
    return condition()
  }

  /// Turns on `modes` (e.g. `?2031h`), prints READY, then prints the first 9 bytes it reads in 3 s.
  private func readerScript(modes: String) -> String {
    """
    stty raw -echo
    printf '\(modes)READY'
    if IFS= read -r -t 3 -k 9 reply; then print -rn -- "GOT:${reply//$'\\e'/<ESC>}"; else print -rn NONE; fi
    stty sane
    sleep 0.3
    """
  }

  func testAProgramThatAskedGetsTheReport() throws {
    let registry = makeRegistry()
    let id = fixtures.record(registry, try registry.create(request: shellRequest(readerScript(modes: "\\033[?2031h"))))
    defer { registry.close(id) }
    let pane = try XCTUnwrap(registry.pane(id))
    XCTAssertTrue(waitUntil(timeout: 5) { pane.reportsColorScheme }, "the scanner saw ?2031h")

    registry.reportColorScheme(isDark: false)

    XCTAssertTrue(waitUntil(timeout: 5) { self.output(of: pane).contains("GOT:") || self.output(of: pane).contains("NONE") })
    XCTAssertTrue(output(of: pane).contains("GOT:<ESC>[?997;2n"), output(of: pane))
  }

  func testAProgramThatNeverAskedGetsNothing() throws {
    let registry = makeRegistry()
    let id = fixtures.record(registry, try registry.create(request: shellRequest(readerScript(modes: "\\033[?1004h"))))
    defer { registry.close(id) }
    let pane = try XCTUnwrap(registry.pane(id))
    XCTAssertTrue(waitUntil(timeout: 5) { self.output(of: pane).contains("READY") })

    XCTAssertFalse(pane.reportColorScheme(isDark: true), "nothing sent")
    registry.reportColorScheme(isDark: true)

    XCTAssertTrue(waitUntil(timeout: 5) { self.output(of: pane).contains("NONE") || self.output(of: pane).contains("GOT:") })
    XCTAssertTrue(output(of: pane).contains("NONE"), output(of: pane))
  }

  func testTurningTheModeOffStopsReports() throws {
    let registry = makeRegistry()
    let script = readerScript(modes: "\\033[?2031h\\033[?2031l")
    let id = fixtures.record(registry, try registry.create(request: shellRequest(script)))
    defer { registry.close(id) }
    let pane = try XCTUnwrap(registry.pane(id))
    XCTAssertTrue(waitUntil(timeout: 5) { self.output(of: pane).contains("READY") })
    XCTAssertFalse(pane.reportsColorScheme)
    registry.reportColorScheme(isDark: true)
    XCTAssertTrue(waitUntil(timeout: 5) { self.output(of: pane).contains("NONE") || self.output(of: pane).contains("GOT:") })
    XCTAssertTrue(output(of: pane).contains("NONE"), output(of: pane))
  }

  /// Review round 2, LOW 3: a program in a shell pane turns the mode on and exits without `?2031l`. The
  /// shell is in the foreground again, so the next theme switch must not type `ESC[?997;…n` at its
  /// prompt.
  func testNoReportReachesTheShellAfterTheProgramThatAskedExits() throws {
    let registry = makeRegistry()
    let script = """
      zsh -f -c 'printf "\\033[?2031hASKED"; sleep 0.3'
      stty raw -echo
      printf 'BACK'
      if IFS= read -r -t 3 -k 9 reply; then print -rn -- "GOT:${reply//$'\\e'/<ESC>}"; else print -rn NONE; fi
      stty sane
      sleep 0.3
      """
    let id = fixtures.record(registry, try registry.create(request: interactiveShellRequest(script)))
    defer { registry.close(id) }
    let pane = try XCTUnwrap(registry.pane(id))
    XCTAssertTrue(waitUntil(timeout: 5) { self.output(of: pane).contains("BACK") }, output(of: pane))
    XCTAssertTrue(pane.reportsColorScheme, "precondition: the program never turned it off")

    XCTAssertFalse(pane.reportColorScheme(isDark: false), "the program that asked is gone")
    registry.reportColorScheme(isDark: false)

    XCTAssertTrue(waitUntil(timeout: 5) { self.output(of: pane).contains("NONE") || self.output(of: pane).contains("GOT:") })
    XCTAssertTrue(output(of: pane).contains("NONE"), output(of: pane))
  }

  /// A second program that asks after the first one left without `?2031l` still gets the report.
  func testANewProgramThatAsksAfterAStaleOneGetsTheReport() throws {
    let registry = makeRegistry()
    let script = """
      zsh -f -c 'printf "\\033[?2031hFIRST"; sleep 0.3'
      zsh -f -c 'stty raw -echo; printf "\\033[?2031hSECOND"; if IFS= read -r -t 3 -k 9 reply; then print -rn -- "GOT:${reply//$'"'"'\\e'"'"'/<ESC>}"; else print -rn NONE; fi; stty sane'
      sleep 0.3
      """
    let id = fixtures.record(registry, try registry.create(request: interactiveShellRequest(script)))
    defer { registry.close(id) }
    let pane = try XCTUnwrap(registry.pane(id))
    XCTAssertTrue(waitUntil(timeout: 5) { self.output(of: pane).contains("SECOND") }, output(of: pane))
    // The drain notes the second program's group when its `?2031h` arrives; give it a moment.
    XCTAssertTrue(waitUntil(timeout: 2) { pane.reportColorScheme(isDark: false) }, "the second program gets it")

    XCTAssertTrue(waitUntil(timeout: 5) { self.output(of: pane).contains("GOT:") || self.output(of: pane).contains("NONE") })
    XCTAssertTrue(output(of: pane).contains("GOT:<ESC>[?997;2n"), output(of: pane))
  }

  /// A theme switch reaches every live registry (shells and agents each have one).
  func testTheReportReachesEveryLiveRegistry() throws {
    let live = LiveSessionRegistries()
    let launcher = SessionLauncher(launchEnvironment: ProcessLaunchEnvironment(base: [:]))
    let shells = SessionRegistry(launcher: launcher, liveRegistries: live)
    let agents = SessionRegistry(launcher: launcher, liveRegistries: live)
    let script = readerScript(modes: "\\033[?2031h")
    let shellID = fixtures.record(shells, try shells.create(request: shellRequest(script)))
    let agentID = fixtures.record(agents, try agents.create(request: shellRequest(script)))
    defer {
      shells.close(shellID)
      agents.close(agentID)
    }
    let panes = [try XCTUnwrap(shells.pane(shellID)), try XCTUnwrap(agents.pane(agentID))]
    XCTAssertTrue(waitUntil(timeout: 5) { panes.allSatisfy(\.reportsColorScheme) })

    live.reportColorScheme(isDark: true)

    for pane in panes {
      XCTAssertTrue(waitUntil(timeout: 5) { self.output(of: pane).contains("GOT:") || self.output(of: pane).contains("NONE") })
      XCTAssertTrue(output(of: pane).contains("GOT:<ESC>[?997;1n"), output(of: pane))
    }
  }

  /// The program's redraw after a report is not work: the pane does not turn Working (and a Waiting
  /// pane stays Waiting).
  func testTheRedrawAfterAReportIsNotActivity() throws {
    let registry = makeRegistry()
    let id = fixtures.record(registry, try registry.create(request: shellRequest(readerScript(modes: "\\033[?2031h"))))
    defer { registry.close(id) }
    let pane = try XCTUnwrap(registry.pane(id))
    // READY is recorded (a pane is not quiet in its first seconds, so every visible frame counts) —
    // which is also why the reply below WOULD count without the report's redraw mark.
    XCTAssertTrue(waitUntil(timeout: 5) {
      pane.reportsColorScheme && pane.activity.snapshot().lastOutputAtNanos != nil
    })
    let before = pane.activity.snapshot().lastOutputAtNanos

    XCTAssertTrue(pane.reportColorScheme(isDark: true))

    XCTAssertTrue(waitUntil(timeout: 5) { self.output(of: pane).contains("GOT:") })
    XCTAssertEqual(pane.activity.snapshot().lastOutputAtNanos, before, "the reply to the report is not activity")
  }

  /// A pane started before a theme switch answers a later color query with the new colors.
  func testARunningPaneAnswersTheColorsOfTheLatestTheme() throws {
    let source = LiveTerminalColors(dark)
    let registry = makeRegistry(source: source)
    let script = """
      stty raw -echo
      printf 'READY'
      IFS= read -r -t 3 -k 2 go
      printf '\\033]11;?\\033\\\\'
      if IFS= read -r -t 2 -k 25 reply; then print -rn -- "GOT:${reply//$'\\e'/<ESC>}"; else print -rn NONE; fi
      stty sane
      sleep 0.3
      """
    let id = fixtures.record(registry, try registry.create(request: shellRequest(script)))
    defer { registry.close(id) }
    let pane = try XCTUnwrap(registry.pane(id))
    XCTAssertTrue(waitUntil(timeout: 5) { self.output(of: pane).contains("READY") })

    source.colors = light
    try pane.write(Data("go".utf8))

    XCTAssertTrue(waitUntil(timeout: 5) { self.output(of: pane).contains("GOT:") || self.output(of: pane).contains("NONE") })
    XCTAssertTrue(output(of: pane).contains("GOT:<ESC>]11;rgb:f7f7/f8f8/fbfb<ESC>\\"), output(of: pane))
  }
}
