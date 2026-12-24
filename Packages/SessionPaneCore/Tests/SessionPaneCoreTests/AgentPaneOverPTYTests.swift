import AgentSignalsCore
import CommandOSShell
import Darwin
import Foundation
import SessionAllocation
import TerminalCore
import XCTest

@testable import SessionPaneCore

/// Core-three I1b end to end, with no real CLI and no model call: a fake Claude (a Perl script under
/// /private/tmp) runs in a real PTY pane. It turns bracketed paste on, writes its hook lines to a real
/// `signals.jsonl`, echoes a pasted line, collapses a multi-line paste into `[Pasted text #1 …]`, and
/// on a CR records the prompt's markers (`UserPromptSubmit`), then ends the turn (`Stop`). The pane's
/// output is read from its scrollback as the signals service reads it, and the injector's runner
/// writes through `SessionPane.write`.
final class AgentPaneOverPTYTests: XCTestCase {
  private static let agent = "00000000-0000-4000-8000-0000000000b1"
  private let fixtures = SpawnedFixtures()
  private var folder: URL!

  override func setUpWithError() throws {
    folder = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("commandos-i1b-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  override func tearDown() {
    fixtures.killSurvivors()
    FixtureSessionReaper.killLeftoverSessions()
    try? FileManager.default.removeItem(at: folder)
    super.tearDown()
  }

  /// The fake Claude. Arguments: the spool path and the agent id.
  private static let fakeClaude = #"""
    use strict; use warnings; use Time::HiRes qw(time sleep);
    my ($spool, $agent) = @ARGV;
    $| = 1;
    system("stty raw -echo");
    sub hook {
      my ($event, $extra) = @_;
      open(my $f, '>>', $spool) or die "spool: $!";
      printf $f '{"v":1,"src":"hook","agent":"%s","gen":1,"at":%.3f,"event":"%s","session_id":"s1"%s}' . "\n",
        $agent, time, $event, $extra;
      close $f;
    }
    print "\e[?2004h> ";
    hook("SessionStart", ',"source":"startup"');
    my ($buf, $prompt, $inpaste, $turns, $pastes) = ("", "", 0, 0, 0);
    while (sysread(STDIN, my $chunk, 4096)) {
      $buf .= $chunk;
      while (length $buf) {
        if ($inpaste) {
          my $end = index($buf, "\e[201~");
          last if $end < 0;
          my $text = substr($buf, 0, $end);
          $buf = substr($buf, $end + 6);
          $inpaste = 0;
          $prompt .= $text;
          if ($text =~ /\n/) { $pastes++; my $lines = () = $text =~ /\n/g; print "[Pasted text #$pastes +" . ($lines + 1) . " lines]"; }
          else { print $text; }
        } elsif (index($buf, "\e[200~") == 0) {
          $buf = substr($buf, 6);
          $inpaste = 1;
        } elsif (substr($buf, 0, 1) eq "\r") {
          $buf = substr($buf, 1);
          next unless length $prompt;
          $turns++;
          my %seen;
          my $markers = join(",", map { '"' . $_ . '"' } grep { !$seen{$_}++ } map { lc } ($prompt =~ /\b([0-9a-fA-F]{16,64})\b/g));
          hook("UserPromptSubmit", sprintf(',"prompt_id":"p%d","prompt_markers":[%s]', $turns, $markers));
          $prompt = "";
          print "\r\nworking";
          sleep 0.3;
          hook("Stop", sprintf(',"prompt_id":"p%d","reply_head":"ok","reply_length":2,"background_tasks":0', $turns));
          print "\r\n> ";
        } else {
          my $key = substr($buf, 0, 1);
          $buf = substr($buf, 1);
          $prompt .= $key;
          print $key;
        }
      }
    }
    """#

  /// The pane as the signals service drains it: its output from the scrollback, then the spool.
  private final class PTYPane: InjectionPane, @unchecked Sendable {
    let pane: SessionPane
    private let lock = NSLock()
    private var signals: AgentPaneSignals
    private var cursor: UInt64?

    init(pane: SessionPane, spool: String) {
      self.pane = pane
      signals = AgentPaneSignals(
        .init(
          agent: AgentPaneOverPTYTests.agent, generation: 1, subscription: .claudePersonal, spoolPath: spool,
          launchedAt: Date(), launchVersion: "2.1.293", expectsStatusLine: false))
    }

    var current: AgentPaneSignals { lock.withLock { signals } }

    func drain() async -> InjectionPaneState {
      lock.withLock {
        let (frames, _) = pane.scrollback.frames(after: cursor)
        for frame in frames {
          let secondsAgo = Double(PaneClock.nowNanos() &- frame.monotonicNanoseconds) / 1_000_000_000
          signals = signals.feedingOutput(frame.bytes, at: Date().addingTimeInterval(-secondsAgo))
          cursor = frame.sequence
        }
        let now = Date()
        signals = signals.draining(now: now).signals
        return InjectionPaneState(
          now: now, signals: signals, context: VerdictContext(writeGate: .allowed, terminal: signals.terminal))
      }
    }

    func write(_ bytes: Data) async throws { try pane.write(bytes) }

    func writeEnter(_ bytes: Data, decidedAt: Date) async throws -> Bool {
      try lock.withLock {
        if let typed = signals.machine.lastUserInputAt, typed >= decidedAt { return false }
        try pane.write(bytes)
        return true
      }
    }
    func noteBytesWentIn() async {}
    func noteAutomationWrite(at time: Date) async { lock.withLock { signals = signals.notingAutomationWrite(at: time) } }
    func openBreaker(at time: Date, reason: String) async { lock.withLock { signals = signals.openingBreaker(at: time, reason: reason) } }
    func watchRecord(_ id: UUID, markers: [String], since: Date) async {
      lock.withLock { signals = signals.watchingRecord(id, markers: markers, since: since) }
    }
    func endWatch(_ id: UUID) async { lock.withLock { signals = signals.endingWatch(id) } }
  }

  private struct NoRecord: AutomationWriteAhead {
    func typing(_ write: AutomationWrite) async throws {}
    func finished(_ write: AutomationWrite, outcome: AutomationWriteOutcome) async {}
  }

  private func launchFakeClaude() throws -> (SessionRegistry, PTYPane, String) {
    let script = folder.appendingPathComponent("fake-claude.pl")
    let spool = folder.appendingPathComponent("signals.jsonl").path
    try Data(Self.fakeClaude.utf8).write(to: script)
    let registry = SessionRegistry(launcher: SessionLauncher(launchEnvironment: ProcessLaunchEnvironment(base: [:])))
    let id = fixtures.record(
      registry,
      try registry.create(
        request: SessionLaunchRequest(
          commandName: "perl", configuredExecutablePath: "/usr/bin/perl", arguments: [script.path, spool, Self.agent],
          projectDirectory: folder.path)))
    let pane = try XCTUnwrap(registry.pane(id))
    return (registry, PTYPane(pane: pane, spool: spool), spool)
  }

  /// The owner's first turn (corc4's M6 ruling: no automatic write before it), then waits (bounded)
  /// until the pane sits at its prompt with paste mode on and quiet output.
  private func waitUntilReady(_ pane: PTYPane, timeout: TimeInterval = 15) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline, await pane.drain().signals.machine.state == .starting {
      try await Task.sleep(for: .milliseconds(50))
    }
    try pane.pane.write(Data("hi".utf8))
    try pane.pane.write(Data("\r".utf8))
    while Date() < deadline {
      let state = await pane.drain()
      let verdict = state.signals.machine.injectionVerdict(for: .message, now: state.now, context: state.context)
      if verdict.isAllowed { return }
      try await Task.sleep(for: .milliseconds(100))
    }
    XCTFail("the fake Claude never got ready: \(await pane.drain().signals.machine.state)")
  }

  /// ⟲ A message typed into a real PTY: the preface's echo, then the body's placeholder, then the CR;
  /// the fake CLI records both markers and the runner reports the prompt recorded.
  func testAMessageGoesIntoAFakeClaudeOverARealPTY() async throws {
    let (_, pane, spool) = try launchFakeClaude()
    try await waitUntilReady(pane)
    let body = try PromptBody.framing(try PromptSanitizer.sanitizeBody("please review\nthe diff").get(), nonce: "0000beef0000beef").get()
    let line = try PromptLine.messagePreface(id: "1a2b3c4d5e6f7a8b", sender: "claude·personal·opus 2").get()
    let write = AutomationWrite(kind: .message, injection: try PromptInjection.make(line: line, body: body).get())
    let outcome = await PaneInjectionRunner(sleep: { try await Task.sleep(for: .seconds($0)) })
      .run(write, into: pane, writeAhead: NoRecord())
    guard case .recorded = outcome else { return XCTFail("\(outcome)") }
    let recorded = try String(contentsOfFile: spool, encoding: .utf8)
    XCTAssertTrue(recorded.contains(#""prompt_markers":["1a2b3c4d5e6f7a8b","0000beef0000beef"]"#), recorded)
  }

  /// ⟲ A real permission prompt's hook line (written by the CLI while it sits at the prompt) holds every
  /// write: nothing reaches the PTY.
  func testAPermissionPromptOverARealPTYGetsNoByte() async throws {
    let (_, pane, spool) = try launchFakeClaude()
    try await waitUntilReady(pane)
    let handle = try XCTUnwrap(FileHandle(forWritingAtPath: spool))
    try handle.seekToEnd()
    try handle.write(contentsOf: Data(
      #"{"v":1,"src":"hook","agent":"\#(Self.agent)","gen":1,"at":\#(Date().timeIntervalSince1970),"event":"PermissionRequest","session_id":"s1","tool_name":"Bash"}"#.utf8 + [0x0A]))
    try handle.close()
    let marker = "c0ffee00c0ffee00"
    let write = AutomationWrite(
      kind: .deliverNow, injection: PromptInjection(line: try PromptLine.request("Corc ping \(marker): reply ok.", marker: marker).get()))
    let outcome = await PaneInjectionRunner(sleep: { try await Task.sleep(for: .seconds($0)) })
      .run(write, into: pane, writeAhead: NoRecord())
    XCTAssertEqual(outcome, .notWritten(InjectionHold.permissionPrompt.text))
    try await Task.sleep(for: .milliseconds(300))
    let shown = await pane.drain().signals.terminal.visibleText(since: TerminalModeTracker().mark) ?? ""
    XCTAssertFalse(shown.contains(marker), "the paste reached the PTY: \(shown)")
  }
}
