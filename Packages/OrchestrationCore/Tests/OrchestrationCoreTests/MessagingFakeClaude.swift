import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionAllocation
import SessionMessaging
import SessionPaneCore
import SessionRotation
import XCTest

@testable import OrchestrationCore

/// A fake Claude for the F2 end-to-end tests: Perl on a real PTY (`FakeCLIPanes`), never a real CLI and
/// never a model call. It turns bracketed paste on, writes its hook lines to the agent's real
/// `signals.jsonl` in the helper's spool format (SessionStart, UserPromptSubmit with the markers of the
/// WHOLE prompt, Stop), echoes typed keys, collapses a multi-line paste into `[Pasted text #N …]`, and
/// logs every byte it reads to `stdin-<gen>.log`. With `busy-<gen>` in its folder a turn runs until
/// `release-<gen>` appears. It ends on `stop`, or after 90 s. `startSource`: its `SessionStart` source — "resume"
/// for a Relaunch (lane-rsafe).
///
/// `team` (cl5a): it plays a lead whose teammate reports, as Claude 2.1.302 does (V1o F6). Its hook lines name a
/// transcript (`transcript-<gen>.jsonl`), and each `Stop` is followed there by its `turn_duration`. With `idle-<gen>`
/// in its folder it writes the teammate's `TeammateIdle` (an agent's line); with `notice-go-<gen>` the idle notice's
/// record (the running prompt's id, no `turnOrigin`) and a turn with no hook; with `notice-done-<gen>` that turn's
/// `Stop`. It reads its input all the while.
///
/// cl5b: with `tick-<gen>` in its folder, between turns it prints a teammate's ticker every 0.5 s — `tick N`, saved
/// cursor and back, visible output for rule 4's byte rule, as Claude's agent list prints its elapsed seconds (V1o F1).
/// `ClaudeBoxScreen` draws it where a test says: under the input box, or above it. Its turn prints `working` (Claude's
/// spinner on the flow's last row) and ends with `\r\n> `.
enum MessagingFakeClaude {
  static func script(
    spool: String, agent: AgentID, generation: Generation, startSource: String = "startup", team: Bool = false
  ) -> String {
    #"""
    use Time::HiRes qw(time sleep);
    use POSIX qw(strftime);
    my $dir = $ARGV[0];
    my ($spool, $agent, $gen, $team) = ('\#(spool)', '\#(agent.description)', \#(generation.rawValue), \#(team ? 1 : 0));
    my $transcript = "$dir/transcript-$gen.jsonl";
    if ($team) { open(my $f, '>', $transcript); close $f; }
    sub stamp { my $t = time; strftime("%Y-%m-%dT%H:%M:%S", gmtime($t)) . sprintf(".%03dZ", ($t - int($t)) * 1000) }
    sub record { return unless $team; open(my $f, '>>', $transcript) or die "transcript: $!"; print $f $_[0] . "\n"; close $f }
    sub turnEnd { record('{"type":"system","subtype":"turn_duration","durationMs":300,"isMeta":false,"timestamp":"' . stamp() . '"}') }
    my $t = POSIX::Termios->new; $t->getattr(0);
    $t->setlflag($t->getlflag & ~(POSIX::ICANON | POSIX::ECHO)); $t->setiflag($t->getiflag & ~(POSIX::ICRNL));
    $t->setattr(0, POSIX::TCSANOW);
    sub hook {
      my ($event, $extra) = @_;
      $extra .= ',"transcript_path":"' . $transcript . '"' if $team;
      open(my $f, '>>', $spool) or die "spool: $!";
      printf $f '{"agent":"%s","at":%.3f,"event":"%s","gen":%d,"session_id":"s%d","src":"hook","v":1%s}' . "\n",
        $agent, time, $event, $gen, $gen, $extra;
      close $f;
    }
    sub logged { open(my $f, '>>', "$dir/stdin-$gen.log"); print $f $_[0]; close $f }
    print "\e[?2004h> ";
    hook("SessionStart", ',"source":"\#(startSource)"');
    ready();
    my ($buf, $prompt, $inpaste, $turns, $pastes, $notice) = ("", "", 0, 0, 0, 0);
    my ($tick, $nexttick) = (0, 0);
    my $deadline = time + 90;
    while (time < $deadline && !-e "$dir/stop") {
      if (-e "$dir/tick-$gen" && time >= $nexttick) {
        $tick++;
        print "\e7\e[1;1Htick $tick\e8";
        $nexttick = time + 0.5;
      }
      if ($team && $notice == 0 && -e "$dir/idle-$gen") {
        unlink "$dir/idle-$gen";
        hook("TeammateIdle", sprintf(',"agent_id":"av1o-mate-FAKE000000000001","prompt_id":"p%d"', $turns));
        $notice = 1;
      } elsif ($notice == 1 && -e "$dir/notice-go-$gen") {
        unlink "$dir/notice-go-$gen";
        record(sprintf('{"type":"user","isSidechain":false,"promptId":"p%d","timestamp":"%s","message":{"role":"user","content":"Another Claude session sent a message:\\n<teammate-message teammate_id=\\"v1o-mate\\" color=\\"blue\\">\\n{\\"type\\":\\"idle_notification\\"}\\n</teammate-message>"}}', $turns, stamp()));
        print "\r\nnotice";
        $notice = 2;
      } elsif ($notice == 2 && -e "$dir/notice-done-$gen") {
        unlink "$dir/notice-done-$gen";
        hook("Stop", sprintf(',"prompt_id":"p%d","reply_head":"notice-ok","reply_length":9,"background_tasks":1', $turns));
        turnEnd();
        print "\r\n> ";
        $notice = 0;
      }
      my $rin = ''; vec($rin, 0, 1) = 1;
      next unless select(my $rout = $rin, undef, undef, 0.05) > 0;
      my $n = sysread(STDIN, my $chunk, 65536);
      last unless $n;
      logged($chunk);
      $buf .= $chunk;
      while (length $buf) {
        if ($inpaste) {
          my $end = index($buf, "\e[201~");
          last if $end < 0;
          my $text = substr($buf, 0, $end);
          $buf = substr($buf, $end + 6);
          $inpaste = 0;
          $prompt .= $text;
          # Claude 2.1.295 collapses a paste only past 2 line breaks (V1i W): a draft's line break plus a line stays inline.
          my $breaks = () = $text =~ /\n/g;
          if ($breaks > 2) { $pastes++; print "[Pasted text #$pastes +" . ($breaks + 1) . " lines]"; }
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
          if (-e "$dir/busy-$gen") {
            sleep 0.05 until (-e "$dir/release-$gen" || time > $deadline);
            unlink "$dir/busy-$gen", "$dir/release-$gen";
          } else {
            sleep 0.3;
          }
          hook("Stop", sprintf(',"prompt_id":"p%d","reply_head":"ok","reply_length":2,"background_tasks":0', $turns));
          turnEnd();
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
  }
}

/// A `SessionPane` as the monitor reads it — the App's `SessionPaneOutput`, for tests.
struct MessagingPaneOutput: PaneOutputSource {
  let pane: SessionPane

  func output(after cursor: UInt64?) -> PaneOutput {
    let (frames, missed) = pane.scrollback.frames(after: cursor)
    let (nanos, now) = (PaneClock.nowNanos(), Date())
    return PaneOutput(
      frames: frames.map { frame in
        let ago = nanos > frame.monotonicNanoseconds ? Double(nanos - frame.monotonicNanoseconds) / 1_000_000_000 : 0
        return PaneOutput.Frame(sequence: frame.sequence, bytes: frame.bytes, at: now.addingTimeInterval(-ago))
      },
      missedFrames: missed)
  }

  var exitedAt: Date? {
    pane.activity.snapshot().exitedAtNanos.map { stamp in
      Date().addingTimeInterval(-Double(PaneClock.nowNanos() &- stamp) / 1_000_000_000)
    }
  }
}

/// The App's side of the delivery loop, over fake Claude panes: the SHOWN panes only (a staged one is
/// never a recipient), one arbiter per agent, and the injector — AgentSignalsCore's runner over the
/// pane's real monitor, as `PaneInjector` runs it. `pump()` drains every monitor and feeds each recorded
/// prompt to the ledger, as the App's signals observer does.
final class MessagingFakePanes: MessageDeliveryPanes, @unchecked Sendable {
  struct Shown {
    let pane: SessionPane
    let monitor: AgentPaneMonitor
    let agent: AgentRef
  }

  let monitors = AgentPaneMonitors()
  let support = SignalSupport()
  /// lane-rsafe: each pane draws Claude's input box (`ClaudeBoxScreen`) from what goes into it, and the verdict
  /// and the injector look at it as the App does (`AgentSignalsService.verdict`, `PaneInjector`). Off: no screen.
  var drawsClaudeBox = false
  /// cl5b: each pane keeps its lead region as the App's view does (`FakeLeadRegion`), its box drawn in Claude 2.1.302's
  /// layout (`ClaudeBoxScreen.isRegionLayout`), and the verdict and the injector read it with the screen. Needs
  /// `drawsClaudeBox`. Off: no region, the byte rule.
  var drawsLeadRegion = false
  private let lock = NSLock()
  private var boxes: [UUID: ClaudeBoxScreen] = [:]
  private var regions: [UUID: FakeLeadRegion] = [:]
  private var classifiers: [UUID: PaneInputClassifier] = [:]
  private var shown: [AgentID: Shown] = [:]
  private var arbiters: [AgentID: AgentAutomationArbiter] = [:]
  private var watched: [UUID: AgentRef] = [:]

  /// Watches `pane` as `agent`'s generation; `isShown` false keeps it staged (watched, never a recipient). `reports`:
  /// the session names `version` on its status line, as live Claude does — what keys on a version (the region rule)
  /// reads only a version the pane reported, never the launch's cached `--version` (corc's A2).
  @discardableResult
  func watch(
    _ pane: SessionPane, as agent: AgentRef, spool: String, version: String = "2.1.293", reports: Bool = false,
    isShown: Bool = true
  ) -> AgentPaneMonitor {
    if reports { Self.report(version, generation: agent.generation.rawValue, agent: agent.agentID.description, spool: spool) }
    let configuration = AgentPaneSignals.Configuration(
      agent: agent.agentID.description, generation: agent.generation.rawValue, subscription: .claudePersonal,
      spoolPath: spool, launchedAt: Date().addingTimeInterval(-1), launchVersion: version, expectsStatusLine: false)
    let monitor = monitors.watch(
      paneID: pane.id, configuration: configuration, source: MessagingPaneOutput(pane: pane), rolledSpoolPath: spool + ".1",
      spoolCapBytes: 8 << 20)
    lock.withLock { watched[pane.id] = agent }
    if isShown { show(Shown(pane: pane, monitor: monitor, agent: agent)) }
    return monitor
  }

  /// A status-line update naming `version`, as the helper writes it into the agent's spool.
  private static func report(_ version: String, generation: UInt64, agent: String, spool: String) {
    let stdin = Data(
      #"{"session_id":"s1","version":"\#(version)","context_window":{"context_window_size":200000,"used_percentage":null}}"#.utf8)
    let line = StatusLineProjection.line(stdin: stdin, agent: agent, generation: generation, at: Date())
    if !FileManager.default.fileExists(atPath: spool) { FileManager.default.createFile(atPath: spool, contents: nil) }
    guard let handle = FileHandle(forWritingAtPath: spool) else { return XCTFail("no spool at \(spool)") }
    defer { try? handle.close() }
    _ = try? handle.seekToEnd()
    try? handle.write(contentsOf: line)
  }

  func show(_ entry: Shown) { lock.withLock { shown[entry.agent.agentID] = entry } }
  func hide(_ agent: AgentID) { lock.withLock { shown[agent] = nil } }
  func shownEntry(_ agent: AgentID) -> Shown? { lock.withLock { shown[agent] } }

  /// The pane's drawn input box; nil unless `drawsClaudeBox`.
  func box(of pane: UUID) -> ClaudeBoxScreen? {
    guard drawsClaudeBox else { return nil }
    return lock.withLock {
      if let box = boxes[pane] { return box }
      let box = ClaudeBoxScreen()
      box.isRegionLayout = drawsLeadRegion
      boxes[pane] = box
      return box
    }
  }

  /// The pane's lead region; nil unless `drawsLeadRegion`.
  func region(of pane: UUID) -> FakeLeadRegion? {
    guard drawsClaudeBox, drawsLeadRegion else { return nil }
    return lock.withLock {
      if let region = regions[pane] { return region }
      let region = FakeLeadRegion()
      regions[pane] = region
      return region
    }
  }

  /// What the pane shows now, as both verdict paths read it: its drawn box, with its lead region when it keeps one.
  func shownScreen(of pane: SessionPane) -> PaneScreen? {
    guard let box = box(of: pane.id) else { return nil }
    guard let region = region(of: pane.id) else { return box.screen() }
    return region.look(at: pane, box: box)
  }

  /// The owner's own key, paste or Enter into `pane`, as the App's tap takes it (lane-rsafe): classified by the
  /// real classifier, recorded in the monitor with whether it only edited text, drawn in the box, then written.
  func ownerTypes(_ bytes: Data, into pane: SessionPane) throws {
    let kind = lock.withLock { classifiers[pane.id, default: PaneInputClassifier()].classify(bytes) }
    if kind.isUserInput {
      monitors.recordUserInput(pane: pane.id, isSubmitKey: kind == .enter, isTextEdit: kind.isTextEdit)
    }
    box(of: pane.id)?.took(bytes)
    region(of: pane.id)?.ownerWrote(bytes, kind: kind)
    try pane.write(bytes)
  }

  func recipient(_ agent: AgentID, kind: WriteKind) async -> MessageRecipient? {
    guard let entry = shownEntry(agent) else { return nil }
    // As `AgentSignalsService.verdict`: the look before the machine is read.
    let look = box(of: entry.pane.id).map { ClaudeBoxLook(on: $0.screen(), at: entry.monitor.now()) }
    let current = entry.monitor.current
    // As the App's verdict, which conversation the pane shows (cl5a): with no screen, the main one.
    let view = ClaudeViewReader.read(box(of: entry.pane.id)?.screen(), of: current.signals)
    // cl5b: the lead region, as the App's verdict reads it with the screen.
    let leadRegion = drawsLeadRegion ? ClaudeLeadRegion.reading(on: shownScreen(of: entry.pane), of: current.signals) : nil
    let context = VerdictContext(
      writeGate: current.signals.writeGate(support), terminal: current.signals.terminal,
      isRotationHold: current.isRotationHold, isInputLocked: current.isInputLocked, claudeBox: look, claudeView: view,
      leadRegion: leadRegion, isPlanModeWait: current.isPlanModeWait)
    let verdict = current.signals.machine.injectionVerdict(for: kind, now: Date(), context: context)
    return MessageRecipient(pane: entry.pane.id, agent: entry.agent, provider: .claude, verdict: verdict)
  }

  func arbiter(for agent: AgentID) async -> AgentAutomationArbiter {
    lock.withLock {
      if let arbiter = arbiters[agent] { return arbiter }
      let arbiter = AgentAutomationArbiter(agent: agent)
      arbiters[agent] = arbiter
      return arbiter
    }
  }

  func write(
    _ write: AutomationWrite, into pane: UUID, of agent: AgentRef, lease: AutomationLease,
    writeAhead: any AutomationWriteAhead
  ) async -> AutomationWriteOutcome {
    guard let entry = shownEntry(agent.agentID), entry.pane.id == pane, entry.agent == agent else {
      return .notWritten("Corc isn't watching this session.")
    }
    let arbiter = await arbiter(for: agent.agentID)
    let box = box(of: pane)
    let target = MonitorInjectionPane(
      monitor: entry.monitor, writer: Writer(pane: entry.pane, box: box, region: region(of: pane)), support: { [support] in support },
      arbiter: { await arbiter.holds(lease) ? .granted : .busy("not the holder") },
      screen: { [self] in drawsLeadRegion ? shownScreen(of: entry.pane) : box?.screen() })
    return await PaneInjectionRunner(sleep: { try await Task.sleep(for: .seconds($0)) })
      .run(write, into: target, writeAhead: writeAhead)
  }

  /// One drain of every watched monitor; each recorded prompt goes to `ledger` (the App's observer) —
  /// nowhere when it is nil (a run whose observer never saw the record).
  func pump(into ledger: MessageLedger?) async {
    // cl5b: the App's view looks after each frame it takes; here each pump looks at every shown pane.
    if drawsLeadRegion {
      for entry in lock.withLock({ Array(shown.values) }) { _ = shownScreen(of: entry.pane) }
    }
    for monitor in monitors.all {
      let events = monitor.poll().events
      guard let agent = lock.withLock({ watched[monitor.paneID] }) else { continue }
      for prompt in MessagingEvidence.recordedPrompts(in: events, of: agent) { _ = try? await ledger?.record(prompt) }
    }
  }

  private struct Writer: PaneByteWriter {
    let pane: SessionPane
    let box: ClaudeBoxScreen?
    /// cl5b: the pane's lead region, which notes each write as the App's injector does; nil with none.
    var region: FakeLeadRegion?
    func write(_ bytes: Data, within seconds: TimeInterval) throws {
      box?.took(bytes)
      region?.automationWrote(bytes)
      try pane.write(bytes, within: seconds)
    }
  }
}

/// Claude's input box as the fake Claude would draw it on its alternate screen (lane-rsafe): a top rule, the plain
/// prompt mark `❯` and one no-break space, the text on as many rows as it wraps to, a bottom rule, a status line,
/// the caret after the last character. It follows what goes into the pane as the fake Claude does: a paste with a
/// line break shows as its `[Pasted text #N +L lines]` placeholder, Backspace takes the last character, an Enter
/// sends a box that holds text, an ESC key draws nothing.
final class ClaudeBoxScreen: @unchecked Sendable {
  static let columns = 80
  private let lock = NSLock()
  private var text = ""
  private var pastes = 0
  private var team = TeamView.none

  /// What the fake draws for a team (cl5a), as Claude 2.1.302 does (V1o V4): no agent list; the list with the main
  /// conversation shown (`⏺ main`); or a teammate's view — `@v1o-mate` in the box's top rule, its dot filled.
  enum TeamView {
    case none
    case main
    case teammate
  }

  /// The owner opens a view: a click on an agent row, which no key tap sees (V1o V7).
  func show(_ view: TeamView) { lock.withLock { team = view } }

  /// cl5b: the screen as Claude 2.1.302 lays out its flow's bottom (V1o F3): the spinner on the flow's last row, a
  /// notice row, then the box's top rule — with view facts the PTY's size, as the App's view gives them. Off: today's
  /// rows, with no view facts.
  var isRegionLayout: Bool {
    get { lock.withLock { regionLayout } }
    set { lock.withLock { regionLayout = newValue } }
  }

  /// cl5b: the teammate's ticker drawn above the box, in the flow — a lead row (fail closed) — not in the agent list.
  var isTickerAboveTheBox: Bool {
    get { lock.withLock { tickerAbove } }
    set { lock.withLock { tickerAbove = newValue } }
  }

  private var regionLayout = false
  private var tickerAbove = false
  private var ticker = 0
  private var isTurn = false

  /// cl5b: the lead's turn drawn — its spinner on the flow's last row — for a fake that plays its turns from lines and
  /// prints nothing for them (`RotationFakeCLIHarness`).
  func showTurn(_ isShown: Bool) { lock.withLock { isTurn = isShown } }

  /// What the fake Claude printed (`MessagingFakeClaude`): `tick N` moves the ticker, `working` starts its turn
  /// (the spinner shows), `\r\n> ` ends it.
  func drew(_ output: Data) {
    let text = String(decoding: output, as: UTF8.self)
    lock.withLock {
      if let mark = text.range(of: "tick ", options: .backwards),
        let tick = Int(text[mark.upperBound...].prefix(while: \.isNumber))
      {
        ticker = tick
      }
      let start = text.range(of: "working", options: .backwards)?.lowerBound
      let end = text.range(of: "\r\n> ", options: .backwards)?.lowerBound
      switch (start, end) {
      case (let start?, let end?): isTurn = start > end
      case (.some, nil): isTurn = true
      case (nil, .some): isTurn = false
      case (nil, nil): break
      }
    }
  }

  func took(_ bytes: Data) {
    let start = PaneInputBytes.bracketedPasteStart
    let end = PaneInputBytes.bracketedPasteEnd
    lock.withLock {
      if bytes.starts(with: start), let close = bytes.range(of: end) {
        let pasted = String(decoding: bytes[bytes.index(bytes.startIndex, offsetBy: start.count)..<close.lowerBound], as: UTF8.self)
        // Claude 2.1.295 collapses a paste only past 2 line breaks (V1i W).
        guard pasted.filter({ $0 == "\n" }).count > 2 else { return text += pasted }
        pastes += 1
        text += "[Pasted text #\(pastes) +\(pasted.filter { $0 == "\n" }.count + 1) lines]"
      } else if bytes == Data([0x0D]) {
        text = ""
      } else if bytes == Data([0x7F]) {
        if !text.isEmpty { text.removeLast() }
      } else if bytes.first != 0x1B, let typed = String(data: bytes, encoding: .utf8) {
        text += typed.filter { !$0.isASCII || $0.asciiValue! >= 0x20 }
      }
    }
  }

  func screen() -> PaneScreen {
    let (shown, team, isRegion) = lock.withLock { (text, self.team, regionLayout) }
    let rule = String(repeating: "─", count: Self.columns)
    let label = " @v1o-mate "
    let topRule = team == .teammate ? String(repeating: "─", count: Self.columns - label.count - 1) + label + "─" : rule
    let width = Self.columns - 2
    var boxRows: [String] = []
    var rest = Substring(shown)
    repeat {
      let row = rest.prefix(width)
      boxRows.append((boxRows.isEmpty ? "❯\u{00A0}" : "  ") + row)
      rest = rest.dropFirst(row.count)
    } while !rest.isEmpty
    if isRegion { return regionScreen(boxRows: boxRows) }
    let list: [String] =
      switch team {
      case .none: []
      case .main: ["  ⏵⏵ accept edits on", "", "  ⏺ main", "  ◯ v1o-mate  v1o mate          idle"]
      case .teammate: ["  ⏵⏵ accept edits on", "", "  ◯ main", "  ⏺ v1o-mate  v1o mate          idle"]
      }
    let rows = ["fake Claude", ""] + [topRule] + boxRows + [rule, "  status"] + list
    let caretRow = 2 + boxRows.count
    return PaneScreen(
      rows: rows, cursorRow: caretRow, cursorColumn: max(rows[caretRow].count, 2), isCursorVisible: true,
      isAlternateScreen: true)
  }

  /// The region layout's rows (`isRegionLayout`): the flow, the spinner row, the notice row, the box, its status and
  /// mode lines and the agent list (the main conversation shown), its teammate's ticker in the list or, with
  /// `isTickerAboveTheBox`, in the flow.
  private func regionScreen(boxRows: [String]) -> PaneScreen {
    let (ticker, isTurn, tickerAbove) = lock.withLock { (self.ticker, self.isTurn, self.tickerAbove) }
    let rule = String(repeating: "─", count: Self.columns)
    let tickerText = "\(ticker)s · ↓ 67.6k tokens"
    let flow = tickerAbove ? "  ◯ v1o-mate  v1o mate  " + tickerText : "⏺ lead-ok"
    let spinner = isTurn ? "✢ Slithering… (1s · ↓ 83 tokens)" : ""
    let list = ["  ⏵⏵ accept edits on", "", "  ⏺ main", "  ◯ v1o-mate  v1o mate  " + (tickerAbove ? "idle" : tickerText)]
    let rows = ["fake Claude", flow, spinner, "", rule] + boxRows + [rule, "  status"] + list
    let caretRow = 4 + boxRows.count
    let view = ViewFacts(
      columns: Self.columns, rows: rows.count, ptyColumns: Self.columns, ptyRows: rows.count, topVisibleRow: 0,
      bufferBase: 0,
      feed: ViewFeed.Snapshot(framesHanded: 0, framesFed: 0, fedBytes: 0, secondsSinceFed: nil, secondsOldestInFlight: nil),
      focus: .init(isFirstResponder: true, isWindowKey: true, isAppActive: true, isFocusReporting: true))
    return PaneScreen(
      rows: rows, cursorRow: caretRow, cursorColumn: max(rows[caretRow].count, 2), isCursorVisible: true,
      isAlternateScreen: true, view: view)
  }
}
