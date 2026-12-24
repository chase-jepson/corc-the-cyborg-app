import AgentSignalsCore
import Foundation
import SessionAllocation
import SessionPaneCore
import XCTest
@testable import OrchestrationCore

/// Core-three F4 #6 — end to end over a fake Claude on a real PTY: the CLI writes its hook lines to the
/// agent's `signals.jsonl` (in the helper's own spool format), its limit record to its transcript, and
/// draws a limit screen with paid options; it logs every byte it is sent. AgentSignalsCore's monitor
/// reads the pane as the App's signals service does, the limit watch decides, and a minimal executor
/// applies its answers as the App's does: banners to a board, Show Pane to a focus count, a typed
/// "continue" to the PTY. Nothing may reach the CLI. No real CLI, no model call; every wait is bounded
/// and `close()` kills what the pane started.
final class LimitWatchFakeCLITests: XCTestCase {
  private static let agent = "agent-f4-e2e"
  private var panes: FakeCLIPanes!

  override func setUpWithError() throws {
    panes = try FakeCLIPanes()
  }

  override func tearDown() {
    panes.close()
  }

  // MARK: The fake CLI

  /// A Claude that ran one clean turn, then hit its usage limit: `StopFailure` (rate_limit), the
  /// transcript's API-error record with the reset time, and its limit screen. In raw mode, it logs
  /// every byte it reads; touching `stale` makes it send `quota_auto_resume_stale` and show the
  /// slept-through screen. It ends on `stop`, or after 60 s.
  private static let script = #"""
    my $dir = $ARGV[0];
    my $t = POSIX::Termios->new; $t->getattr(0);
    $t->setlflag($t->getlflag & ~(POSIX::ICANON | POSIX::ECHO)); $t->setattr(0, POSIX::TCSANOW);
    sub slurp { open(my $f, '<', "$dir/$_[0]") or return ''; local $/; my $s = <$f>; close $f; $s }
    sub put { open(my $f, '>>', "$dir/$_[0]"); print $f $_[1]; close $f }
    print "\e[?2004h> ";
    put('signals.jsonl', slurp('turn.lines'));
    put('signals.jsonl', slurp('limit.lines'));
    put('transcript.jsonl', slurp('transcript.lines'));
    print "\r\n You've hit your session limit - resets 3:10pm\r\n";
    print " > 1. Stop and wait for limit to reset\r\n   2. Upgrade your plan\r\n   3. Switch to extra usage\r\n";
    ready();
    my ($stale, $deadline) = (0, time + 60);
    while (time < $deadline && !-e "$dir/stop") {
      my $rin = ''; vec($rin, 0, 1) = 1;
      if (select(my $rout = $rin, undef, undef, 0.05) > 0) {
        my $n = sysread(STDIN, my $bytes, 4096);
        last unless $n;
        put('stdin.log', $bytes);
      }
      if (!$stale && -e "$dir/stale") {
        $stale = 1;
        put('signals.jsonl', slurp('stale.lines'));
        print "\r\n Usage limit reset while you were away - press enter to continue\r\n";
        put('stale-done', '');
      }
    }
    """#

  private struct Run {
    let pane: SessionPane
    let monitor: AgentPaneMonitor
    let hitAt: Date
    let resetAt: Date
  }

  /// Writes the lines the fake CLI plays, then starts it and a monitor over its pane.
  private func startLimitedClaude() throws -> Run {
    let scratch = panes.scratch
    let spool = scratch.appendingPathComponent("signals.jsonl").path
    let transcript = scratch.appendingPathComponent("transcript.jsonl").path
    let launchedAt = Date()
    let hitAt = launchedAt.addingTimeInterval(1)
    let resetAt = hitAt.addingTimeInterval(300)
    func hook(_ fields: [String: Any], at: Date) throws -> String {
      var stdin = fields
      stdin["session_id"] = "s1"
      stdin["transcript_path"] = transcript
      let data = try JSONSerialization.data(withJSONObject: stdin)
      let event = fields["hook_event_name"] as? String ?? ""
      return String(decoding: ClaudeHookProjection.line(stdin: data, event: event, agent: Self.agent, generation: 1, at: at), as: UTF8.self)
    }
    let turn = try [
      hook(["hook_event_name": "SessionStart", "source": "startup"], at: launchedAt),
      hook(["hook_event_name": "UserPromptSubmit", "prompt_id": "p1", "prompt": "fix the bug"], at: launchedAt.addingTimeInterval(0.1)),
      hook(["hook_event_name": "Stop", "prompt_id": "p1", "last_assistant_message": "Done.", "background_tasks": []], at: launchedAt.addingTimeInterval(0.5)),
      hook(["hook_event_name": "UserPromptSubmit", "prompt_id": "p2", "prompt": "now the tests"], at: launchedAt.addingTimeInterval(0.8)),
    ].joined()
    let limit = try hook(
      ["hook_event_name": "StopFailure", "error": "rate_limit", "error_details": NSNull(),
       "last_assistant_message": "You've hit your session limit · resets 3:10pm"], at: hitAt)
    let stale = try hook(
      ["hook_event_name": "Notification", "notification_type": "quota_auto_resume_stale", "message": "Usage limit reset"],
      at: resetAt.addingTimeInterval(10))
    let record: [String: Any] = [
      "type": "assistant", "isSidechain": false, "isApiErrorMessage": true, "error": "rate_limit",
      "apiError": "usage_limit_reached", "timestamp": Self.iso(hitAt.addingTimeInterval(0.2)),
      "message": ["model": "<synthetic>", "role": "assistant", "content": [["type": "text", "text": "You've hit your session limit · resets 3:10pm"]],
                  "usage": ["input_tokens": 0, "output_tokens": 0, "cache_creation_input_tokens": 0, "cache_read_input_tokens": 0]],
      "apiErrorParams": ["rate_limit_info": ["status": "rejected", "resetsAt": Int(resetAt.timeIntervalSince1970), "rateLimitType": "five_hour"]],
    ]
    let recordLine = String(decoding: try JSONSerialization.data(withJSONObject: record), as: UTF8.self) + "\n"
    for (name, text) in [("turn.lines", turn), ("limit.lines", limit), ("stale.lines", stale), ("transcript.lines", recordLine)] {
      try text.write(to: scratch.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }
    let pane = try panes.launch(Self.script)
    let configuration = AgentPaneSignals.Configuration(
      agent: Self.agent, generation: 1, subscription: .claudePersonal, spoolPath: spool, launchedAt: launchedAt,
      launchVersion: "2.1.293", expectsStatusLine: true)
    let monitor = AgentPaneMonitors().watch(
      paneID: pane.id, configuration: configuration, source: PaneOutputOfSessionPane(pane: pane),
      rolledSpoolPath: spool + ".1", spoolCapBytes: 8 << 20)
    return Run(pane: pane, monitor: monitor, hitAt: hitAt, resetAt: resetAt)
  }

  private static func iso(_ date: Date) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.string(from: date)
  }

  private func stdinLog() -> Data {
    (try? Data(contentsOf: panes.scratch.appendingPathComponent("stdin.log"))) ?? Data()
  }

  // MARK: The App's executor, minimal

  /// Drives the watch as the App's limit-watch service does — each poll's events, then its answer
  /// applied — with a fake clock for the watch's own timing.
  private final class Executor {
    let run: Run
    var watch: LimitWatchPane
    var now: Date
    var banner: PaneAutomationBanner?
    var focuses = 0
    var typed = 0

    init(_ run: Run) {
      self.run = run
      watch = LimitWatchPane(pane: run.pane.id, subscription: .claudePersonal)
      now = run.hitAt.addingTimeInterval(1)
    }

    var state: AgentInputState { run.monitor.current.signals.machine.state }

    func poll() {
      let events = run.monitor.poll().events
      let facts = LimitWatchFacts(
        state: state, paneName: "claude·personal·haiku 1", accounts: [.claudePersonal, .codexPersonal], quota: nil,
        isUsageOn: false, policy: .waitAndResume, capabilities: ResumeCapabilities(codexWritesEnabled: true, codexLimitContinue: true),
        target: FailoverTargetChoice(target: nil, assessments: []), canHandOffAutomatically: false,
        clock: ResumeClock(wall: now, awake: now.timeIntervalSince1970), jitterUnit: 0, timeText: LimitTimeText())
      let step = watch.updating(with: events, facts: facts)
      watch = step.watch
      apply(step.effects)
    }

    func click(_ action: AutomationBannerAction) {
      apply(watch.performing(action))
    }

    private func apply(_ effects: LimitWatchEffects) {
      switch effects.banner {
      case .unchanged: break
      case .clear: banner = nil
      case .show(let shown): banner = shown
      }
      if effects.focusPane { focuses += 1 }
      if effects.typeContinue {
        typed += 1
        try? run.pane.write(Data("continue\r".utf8), within: 1)
      }
    }

    /// Polls until `condition` holds, up to 5 s.
    func poll(until condition: () -> Bool) -> Bool {
      for _ in 0..<250 {
        poll()
        if condition() { return true }
        usleep(20_000)
      }
      return condition()
    }
  }

  // MARK: Tests

  /// ⟲ A limit record and Claude's limit screen with paid options → §6's banner (the reset time from the
  /// transcript), and nothing typed — through the wait, the stale path and Show Pane.
  func testALimitRecordAndThePaidOptionScreenShowTheBannerAndNothingIsTyped() throws {
    let run = try startLimitedClaude()
    let executor = Executor(run)
    XCTAssertTrue(executor.poll { executor.banner?.text.contains("should continue on its own at") == true }, "no banner: \(String(describing: executor.banner))")
    guard case .limitBlocked(let hit) = executor.state else { return XCTFail("not limit-blocked: \(executor.state)") }
    XCTAssertEqual(hit.window, .fiveHour)
    XCTAssertEqual(hit.resetsAt.map { Int($0.timeIntervalSince1970) }, Int(run.resetAt.timeIntervalSince1970))
    XCTAssertEqual(
      executor.banner?.text,
      "Claude 5-hour limit reached. Claude should continue on its own at \(LimitTimeText().time(run.resetAt)).")
    executor.now = run.resetAt.addingTimeInterval(300)
    executor.poll()
    XCTAssertEqual(executor.banner?.text, "Claude didn't continue on its own — check the pane and choose there.")
    executor.click(.showPane)
    executor.poll()
    usleep(300_000)
    XCTAssertEqual(executor.focuses, 1)
    XCTAssertEqual(executor.typed, 0)
    XCTAssertEqual(stdinLog(), Data(), "a byte reached the limit screen")
  }

  /// ⟲ Claude's stale notice (it slept through the reset and now asks for Enter): the stale banner, and
  /// Resume (Show Pane) only focuses the pane — no Enter, no "continue", nothing at all reaches it.
  func testAStaleNoticeMakesResumeFocusOnly() throws {
    let run = try startLimitedClaude()
    let executor = Executor(run)
    XCTAssertTrue(executor.poll { executor.watch.hit?.resetsAt != nil })
    executor.now = run.resetAt.addingTimeInterval(20)
    try Data().write(to: panes.scratch.appendingPathComponent("stale"))
    XCTAssertTrue(FakeCLIPanes.waitUntil { FileManager.default.fileExists(atPath: self.panes.scratch.appendingPathComponent("stale-done").path) })
    XCTAssertTrue(executor.poll { executor.banner?.text == "Claude didn't continue on its own — check the pane and choose there." })
    XCTAssertEqual(executor.banner?.buttons.first, AutomationBannerButton("Show Pane", action: .showPane))
    executor.click(.showPane)
    executor.click(.showPane)
    executor.poll()
    usleep(300_000)
    XCTAssertEqual(executor.focuses, 2)
    XCTAssertEqual(executor.typed, 0)
    XCTAssertEqual(stdinLog(), Data(), "Resume typed into the pane")
  }
}

/// A `SessionPane` as the monitor reads it — the App's `SessionPaneOutput`, for the test.
private struct PaneOutputOfSessionPane: PaneOutputSource {
  let pane: SessionPane

  func output(after cursor: UInt64?) -> PaneOutput {
    let (frames, missed) = pane.scrollback.frames(after: cursor)
    let nanos = PaneClock.nowNanos()
    let now = Date()
    return PaneOutput(
      frames: frames.map { frame in
        let age = nanos > frame.monotonicNanoseconds ? Double(nanos - frame.monotonicNanoseconds) / 1_000_000_000 : 0
        return PaneOutput.Frame(sequence: frame.sequence, bytes: frame.bytes, at: now.addingTimeInterval(-age))
      },
      missedFrames: missed)
  }

  var exitedAt: Date? { nil }
}
