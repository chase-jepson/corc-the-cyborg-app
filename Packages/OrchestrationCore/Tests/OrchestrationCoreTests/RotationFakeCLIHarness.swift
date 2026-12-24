import AgentSignalsCore
import AgentStateCore
import CommandOSShell
import Darwin
import Foundation
import SessionAllocation
import SessionPaneCore
import SessionRotation
import TerminalCore
import XCTest
@testable import OrchestrationCore

/// Core-three F3 #7 without a live model: a rotation end to end over fake Claude CLIs on real PTYs.
/// Each fake writes its hook lines to its own spool (in the helper's format, stamped when written), echoes
/// what is pasted, logs every byte it reads, and plays its turns when Enter comes. AgentSignalsCore's
/// monitors read the panes as the App's signals service does; F3's `PaneRotationControl` writes through
/// the real `PaneInjectionRunner`; `RotationTurnWatch` reads the turns; SessionRotation's coordinator
/// decides. The executor below does what the App's `RotationService` does each tick. A `Stop` line's kept
/// reply goes into the data folder as the helper keeps it, and the turn watch reads it there. Every wait is
/// bounded and `close()` kills what the panes started.
final class RotationFakeCLIHarness: @unchecked Sendable {
  static let agentName = "agent-f3-e2e"
  static let version = "2.1.293"
  /// The rotation's nonces, in the order the coordinator asks for them.
  static let nonces = ["1111111111111111", "2222222222222222", "3333333333333333", "4444444444444444"]

  let panes: FakeCLIPanes
  let monitors = AgentPaneMonitors()
  let agentID = AgentID()
  let turnWatch: RotationTurnWatch
  let store = LineageStore(journal: InMemoryEventJournal())
  let arbiter: AgentAutomationArbiter
  let layout: AgentDataLayout
  private let lock = NSLock()
  private var _panes: [AgentRef: (pane: SessionPane, monitor: AgentPaneMonitor)] = [:]
  private var _folds: [AgentRef: RotationPaneFold] = [:]
  private var _statuses: [RotationStatus] = []
  private var _kickoffs: [String] = []
  private var _readingFraction: Double?
  private var _turnNotes: [Bool] = []
  private var _adopted = 0
  /// What came of each automation write, in order: a failed run's message names it.
  private var _writeOutcomes: [String] = []
  private var _nonce = 0
  /// A successor launch that fails with this reason (the context-full rollback).
  var launchFailure: String?
  /// The rotation's nonces as the coordinator gets them, in order and round again: a test with more than two
  /// runs gives each run its own.
  var nonceList = RotationFakeCLIHarness.nonces
  /// How many fresh sessions one test may start: generation 2 alone, unless a test's runs roll back and try
  /// again (each try takes the next generation, and the fake named by the next letter).
  var successorLimit = 1
  /// Each pane's launch-time helpers, noted as the App's tick notes them (lane-proc R2b).
  let launchProcesses = PaneLaunchProcesses()
  /// Each pane's CLI process and the tree it starts, recorded as the App's launcher records them (lane-mark12 item 7): the scans read its orphans, and retire ends a pane through
  /// it, sparing what `RetireSparing` spares, as the App's retire does. It looks every `processRefresh`, sooner than the App's second, so a fake's short-lived parent is on record.
  /// Retire's wait for a `git` the CLI's end would reach is short here (lane-mark14 item 3; the App's is 30 s).
  let processes = AgentPaneProcesses(refreshInterval: RotationFakeCLIHarness.processRefresh, rootGitWait: RotationFakeCLIHarness.rootGitWait)
  static let processRefresh: TimeInterval = 0.2
  static let rootGitWait: TimeInterval = 3
  /// How retire's look goes (lane-mark12 items 1 and 7): it reads, it can't read (nil), or it never answers.
  enum RetireLook: Sendable { case reads, fails, hangs }
  var retireLook = RetireLook.reads
  /// Retire's look deadline: the App's (`RetireSparing.lookDeadline`), unless a test of a stuck look gives a shorter one.
  var retireLookDeadline = RetireSparing.lookDeadline
  /// Runs at the start of retire, after the run's last look (lane-mark13 item 1): what a test's CLI starts here, no look saw.
  var beforeRetire: (@Sendable () async -> Void)?
  private var _hookEnds: [AgentProcessIdentity] = []
  /// Each end of a hook Rotate Anyway told Corc to end at the click (`endHook`), in order.
  var hookEnds: [AgentProcessIdentity] { lock.withLock { _hookEnds } }
  /// The Claude version each pane launches as (cl5b: the region rule's layout is proven on 2.1.302 only).
  var launchVersion = RotationFakeCLIHarness.version
  /// cl5b: each pane draws Claude 2.1.302's layout (`ClaudeBoxScreen.isRegionLayout`) and keeps its lead region as the
  /// App's view does (`FakeLeadRegion`); the tick's verdict and the injector read both, as the App's do. Off: no
  /// screen, as before.
  var drawsLeadRegion = false
  private var _screens: [UUID: (box: ClaudeBoxScreen, region: FakeLeadRegion)] = [:]
  private var _looks: [ProcessLook] = []
  private var _helperLooks: [[String]] = []
  private var _stopPhaseLooks: [[String]] = []

  /// One of the cutover's looks at a pane's processes: every name in its CLI's tree, and the ones that hold.
  struct ProcessLook: Equatable {
    let tree: [String]
    let holding: [String]
  }
  var coordinator: RotationCoordinator!

  var predecessor: AgentRef { AgentRef(agentID: agentID, generation: .first) }
  var successor: AgentRef { AgentRef(agentID: agentID, generation: Generation(rawValue: 2)!) }

  init() throws {
    panes = try FakeCLIPanes()
    arbiter = AgentAutomationArbiter(agent: agentID)
    layout = try AgentDataLayout(dataFolder: panes.scratch.appendingPathComponent("data", isDirectory: true))
    turnWatch = RotationTurnWatch(replies: LayoutCapturedReplies(layout: layout))
    try layout.makeAgentFolders(agentID)
  }

  func close() {
    try? Data().write(to: panes.scratch.appendingPathComponent("stop"))
    panes.close()
  }

  var statuses: [RotationStatus] { lock.withLock { _statuses } }
  var kickoffs: [String] { lock.withLock { _kickoffs } }
  /// The predecessor's context reading, from now on.
  func setReadingFraction(_ fraction: Double?) { lock.withLock { _readingFraction = fraction } }
  var turnNotes: [Bool] { lock.withLock { _turnNotes } }
  var adopted: Int { lock.withLock { _adopted } }
  var writeOutcomes: [String] { lock.withLock { _writeOutcomes } }
  var looks: [ProcessLook] { lock.withLock { _looks } }
  /// The cutover's looks at the CLI's own helpers that run, by name, in order.
  var helperLooks: [[String]] { lock.withLock { _helperLooks } }
  /// The looks for what the CLI started at a turn's end, before anything is typed (lane-mark6 item 7), by name, in order.
  var stopPhaseLooks: [[String]] { lock.withLock { _stopPhaseLooks } }

  func pane(of agent: AgentRef) -> (pane: SessionPane, monitor: AgentPaneMonitor)? {
    lock.withLock { _panes[agent] }
  }

  func file(_ name: String) -> URL { panes.scratch.appendingPathComponent(name) }

  /// The pane's drawn box and lead region; nil unless `drawsLeadRegion`.
  func screens(of pane: UUID) -> (box: ClaudeBoxScreen, region: FakeLeadRegion)? {
    guard drawsLeadRegion else { return nil }
    return lock.withLock {
      if let made = _screens[pane] { return made }
      let box = ClaudeBoxScreen()
      box.isRegionLayout = true
      let made = (box: box, region: FakeLeadRegion())
      _screens[pane] = made
      return made
    }
  }

  /// What the pane shows now, with its lead region, as the App's `screen(of:)` gives it; nil unless `drawsLeadRegion`.
  func shownScreen(of pane: SessionPane) -> PaneScreen? {
    screens(of: pane.id).map { $0.region.look(at: pane, box: $0.box) }
  }

  func read(_ name: String) -> String {
    (try? String(contentsOf: file(name), encoding: .utf8)) ?? ""
  }

  // MARK: The fake CLIs

  /// A fake Claude in raw mode as Claude runs (no CR-to-NL, so Enter reads as CR): paste mode on, its start lines (a session start and one clean turn), then
  /// `<name>-after-start.lines` when there are any, then a raw read loop that logs and echoes every byte.
  /// The Nth Enter appends `<name>-enter<N>.lines` (the prompt's record) at once, then its reply
  /// `<name>-enter<N>-reply.lines` — held while `<name>-enter<N>.hold` exists and `<name>-enter<N>.go`
  /// does not. With `<name>-enter<N>.spawn`, that Enter also starts a background `sleep` child, 0.35 s after its prompt's line: a model takes that long and more before its first
  /// tool call, and a birth nearer the agent's own prompt stamp than the harness's hook reach (0.3 s) is a hook (lane-mark9 item 3). Lines carry
  /// `"at":1,`, replaced by the time they are written, cut to the millisecond: a child an Enter starts a moment after
  /// its prompt's line is never born before that line's stamp (lane-mark6 item 1).
  ///
  /// Children (lane-proc): a `.spawn` file with text starts one child per line, `<mode> <argv…>`. `own`: a direct
  /// child in the fake's own process group, as a CLI starts a helper for itself. `shell`: under a `bash` that
  /// leads a session of its own, as Claude's Bash tool starts a command. `exec`: such a shell `exec`ed it — a
  /// direct child, in its own group. `wait <file>`: a child that leads a session of its own, as the agent's
  /// command does, and lives until `<file>` exists (60 s at most). `hook <file>`: the CLI's own hook of headed-89
  /// U6 — a direct child in the fake's own group, which starts a child, which starts one more (`node` → a nested
  /// `claude` → an MCP server, here three `perl`s), all until `<file>` exists (60 s at most). `sid-hook <file>`: the
  /// same hook as Claude 2.1.318 starts it, leading a session of its own (headed-mark). `orphan-job`: the agent's job whose wrapper ends (lane-mark11 item 2): a child leading a
  /// session of its own starts `sleep 60` and ends 1 s later, so launchd takes the sleep. `orphan-hook <file>`: the owner's hook whose tree ends first (headed-mark2): a child leading
  /// a session of its own starts one, which starts a last one and ends 1 s later; the first ends at 1.5 s; the last runs until `<file>` exists (60 s at most). `git-wait <file>`:
  /// a child leading a session of its own that, once `<file>` exists, starts `git hash-object --stdin` reading a pipe it holds open, so that `git` runs until the test ends (lane-mark13
  /// item 1). An empty `.spawn`
  /// file starts `exec /bin/sleep 60`: the agent's job. `<name>-enter<N>-end.spawn` starts its children right
  /// after that Enter's reply is written: at the turn's end, as Claude starts a Stop hook. `<name>-enter<N>-tool.lines` is written 0.05 s after that Enter's children start: with a
  /// `PreToolUse` in the Enter's own lines and a `PostToolUse` here, those children are born inside the agent's tool call, as a Bash-tool job is (lane-mark7 item 2). With no such file,
  /// an Enter's `.spawn` children are born inside a Bash call all the same: the fake writes `<name>-tool-pre.lines` before it starts them and `<name>-tool-post.lines` 0.05 s after,
  /// as Claude runs the agent's command between its `PreToolUse` and `PostToolUse` (lane-mark8 item 2: a direct child born outside every call within a second of the prompt's own
  /// hook is a hook, and a fake's turn is shorter than that). `<name>-enter<N>-before.lines` is written right before that Enter's children start, with no such call around them:
  /// its `PostToolUse` ends the call a moment before they are born, as Claude's `run_in_background` shell is born just after its call's end (headed-mark2 M7, lane-mark10 item 1).
  /// With `<name>.timing` ("<spawn> <reply>", seconds), every Enter waits `<spawn>` after its prompt's line, where its children start, instead of 0.35 s for an Enter with children
  /// only, and its reply comes `<reply>` after that instead of 0.2 s (`useTheAppsMargins`). A line with `"born":0.5,` (`writesBorn`) gets its helper's birth, 50 ms before the line's own time.
  /// `<name>-before-start.spawn` starts its children 0.2 s before its start lines: a fresh session's MCP launcher, born a moment before its kickoff prompt (lane-mark13 item 8a).
  /// `<name>-after-start.spawn` starts its children right after `<name>-after-start.lines`: at a fresh session's kickoff turn's end, as Claude starts its Stop hooks there.
  /// `<name>-every-enter.spawn` starts its children at every Enter. `<name>-idle.spawn` starts its children once, 1.5 s after its start lines, with no Enter: between the agent's
  /// turns, as the CLI restarts a server while the agent waits (lane-mark11 item 3). With `<name>-launch.spawn` the fake writes
  /// `<name>-launch.lines` (its session start), gets ready, starts those children 0.8 s later — past a
  /// `lateLaunchGrace` — and writes its start lines only once `<name>-launch.go` exists: the test reads
  /// the tree before the session's first prompt. A child that ends is reaped at once (no zombie in the tree).
  /// cl5b: with `<name>.tick`, between reads it prints a teammate's ticker every 0.5 s (`tick N`, as
  /// `MessagingFakeClaude` does). With `<name>.prints` ("<file> <seconds>"), once `<file>` exists it prints a line every 0.1 s for `<seconds>`, as Claude prints when its Stop hooks
  /// end (lane-mark12 item 8, headed-mark3 N2).
  static func script(_ name: String) -> String {
    #"""
    use Time::HiRes qw(time sleep);
    my $dir = $ARGV[0];
    my $name = '\#(name)';
    my $t = POSIX::Termios->new; $t->getattr(0);
    $t->setlflag($t->getlflag & ~(POSIX::ICANON | POSIX::ECHO)); $t->setiflag($t->getiflag & ~(POSIX::ICRNL));
    $t->setattr(0, POSIX::TCSANOW);
    sub slurp { open(my $f, '<', "$dir/$_[0]") or return ''; local $/; my $s = <$f>; close $f; $s }
    sub put { open(my $f, '>>', "$dir/$_[0]"); print $f $_[1]; close $f }
    our $enters = 0;
    sub stamped {
      my $s = slurp($_[0]); my $ms = int(time * 1000) / 1000; my $now = sprintf('%.3f', $ms); my $born = sprintf('%.3f', $ms - 0.05);
      $s =~ s/"at":1,/"at":$now,/g; $s =~ s/"born":0.5,/"born":$born,/g; $s =~ s/\#(RotationFakeCLIHarness.enterMark)/$enters/g; $s
    }
    $SIG{CHLD} = 'IGNORE';
    sub start_child {
      my ($mode, @argv) = split ' ', $_[0];
      my $kid = fork();
      return unless defined $kid && $kid == 0;
      $SIG{CHLD} = 'DEFAULT';
      POSIX::setsid() if $mode eq 'shell' || $mode eq 'exec' || $mode eq 'wait' || $mode eq 'sid-hook' || $mode eq 'git-wait';
      if ($mode eq 'git-wait') {
        my $until = time + 60; sleep 0.1 until -e "$dir/$argv[0]" || time > $until;
        pipe(my $r, my $w);
        my $git = fork();
        if (defined $git && $git == 0) { close $w; open(STDIN, '<&', $r); exec('/usr/bin/git', 'hash-object', '--stdin'); POSIX::_exit(127); }
        close $r; my $end = time + 60; sleep 0.1 until -e "$dir/stop" || time > $end; POSIX::_exit(0);
      }
      if ($mode eq 'hook' || $mode eq 'sid-hook') { $SIG{CHLD} = 'IGNORE'; for (1, 2) { my $next = fork(); last if !defined $next || $next != 0; } }
      if ($mode eq 'orphan-job') { POSIX::setsid(); $SIG{CHLD} = 'IGNORE'; my $job = fork(); if (defined $job && $job == 0) { exec('/bin/sleep', '60'); POSIX::_exit(127); } sleep 1; POSIX::_exit(0); }
      if ($mode eq 'orphan-hook') {
        POSIX::setsid(); $SIG{CHLD} = 'IGNORE';
        my $mid = fork();
        if (defined $mid && $mid == 0) {
          my $leaf = fork();
          if (defined $leaf && $leaf == 0) { my $until = time + 60; sleep 0.1 until -e "$dir/$argv[0]" || time > $until; POSIX::_exit(0); }
          sleep 1; POSIX::_exit(0);
        }
        sleep 1.5; POSIX::_exit(0);
      }
      if ($mode eq 'wait' || $mode eq 'hook' || $mode eq 'sid-hook') { my $until = time + 60; sleep 0.1 until -e "$dir/$argv[0]" || time > $until; POSIX::_exit(0); }
      exec('/bin/bash', '-c', join(' ', @argv) . '; true') if $mode eq 'shell';
      exec(@argv);
      POSIX::_exit(127);
    }
    sub start_children { for my $line (split /\n/, $_[0]) { start_child($line) if $line =~ /\S/; } }
    print "\e[?2004h> ";
    if (-e "$dir/$name-launch.spawn") {
      put("$name.jsonl", stamped("$name-launch.lines"));
      ready();
      sleep 0.8;
      start_children(slurp("$name-launch.spawn"));
      my $gate = time + 30;
      sleep 0.05 until -e "$dir/$name-launch.go" || time > $gate || -e "$dir/stop";
      put("$name.jsonl", stamped("$name-start.lines"));
    } else {
      if (-e "$dir/$name-before-start.spawn") { start_children(slurp("$name-before-start.spawn")); sleep 0.2; }
      put("$name.jsonl", stamped("$name-start.lines"));
      ready();
    }
    if (-e "$dir/$name-after-start.lines") { sleep 0.3; put("$name.jsonl", stamped("$name-after-start.lines")); start_children(slurp("$name-after-start.spawn")); }
    my ($deadline, $tick, $nexttick) = (time + 90, 0, 0);
    my ($spawn_after, $reply_after) = (0.35, 0.2);
    ($spawn_after, $reply_after) = split ' ', slurp("$name.timing") if -e "$dir/$name.timing";
    my $idle_at = -e "$dir/$name-idle.spawn" ? time + 1.5 : 0;
    my ($print_on, $print_for) = -e "$dir/$name.prints" ? split(' ', slurp("$name.prints")) : ('', 0);
    my ($print_until, $nextprint) = (0, 0);
    while (time < $deadline && !-e "$dir/stop") {
      if (-e "$dir/$name.tick" && time >= $nexttick) { $tick++; print "\e7\e[1;1Htick $tick\e8"; $nexttick = time + 0.5; }
      if ($print_on && !$print_until && -e "$dir/$print_on") { $print_until = time + $print_for; }
      if ($print_until && time < $print_until && time >= $nextprint) { print "\e7\e[2;1HStop hooks done\e8"; $nextprint = time + 0.1; }
      if ($idle_at && time >= $idle_at) { start_children(slurp("$name-idle.spawn")); $idle_at = 0; }
      my $rin = ''; vec($rin, 0, 1) = 1;
      next unless select(my $rout = $rin, undef, undef, 0.05) > 0;
      my $n = sysread(STDIN, my $bytes, 4096);
      last unless $n;
      put("$name-stdin.log", $bytes);
      my $echo = $bytes; $echo =~ s/\e\[20[01]~//g; $echo =~ s/\r//g; print $echo;
      next unless $bytes =~ /\r/;
      $enters += 1;
      put("$name.jsonl", stamped("$name-enter$enters.lines"));
      sleep $spawn_after if -e "$dir/$name-enter$enters.spawn" || -e "$dir/$name.timing";
      my $auto = -e "$dir/$name-enter$enters.spawn" && !-e "$dir/$name-enter$enters-tool.lines" && !-e "$dir/$name-enter$enters-before.lines" && -e "$dir/$name-tool-pre.lines";
      put("$name.jsonl", stamped("$name-tool-pre.lines")) if $auto;
      put("$name.jsonl", stamped("$name-enter$enters-before.lines")) if -e "$dir/$name-enter$enters-before.lines";
      if (-e "$dir/$name-enter$enters.spawn") { my $what = slurp("$name-enter$enters.spawn"); start_children($what =~ /\S/ ? $what : 'exec /bin/sleep 60'); }
      if ($auto) { sleep 0.05; put("$name.jsonl", stamped("$name-tool-post.lines")); }
      if (-e "$dir/$name-enter$enters-tool.lines") { sleep 0.05; put("$name.jsonl", stamped("$name-enter$enters-tool.lines")); }
      start_children(slurp("$name-every-enter.spawn"));
      next unless -e "$dir/$name-enter$enters-reply.lines";
      if (-e "$dir/$name-enter$enters.hold") {
        while (!-e "$dir/$name-enter$enters.go" && time < $deadline && !-e "$dir/stop") { sleep 0.05; }
      }
      sleep $reply_after;
      put("$name.jsonl", stamped("$name-enter$enters-reply.lines"));
      start_children(slurp("$name-enter$enters-end.spawn"));
    }
    """#
  }

  /// One status-line update naming `version`, as the helper writes it, its time left for the fake to stamp: what
  /// keys on a version (the region rule) reads only a version the pane reported (corc's A2).
  func statusLine(version: String, generation: UInt64) -> String {
    let stdin = Data(
      #"{"session_id":"s\#(generation)","version":"\#(version)","context_window":{"context_window_size":200000,"used_percentage":null}}"#
        .utf8)
    let line = StatusLineProjection.line(stdin: stdin, agent: Self.agentName, generation: generation, at: Date(timeIntervalSince1970: 1))
    return String(decoding: line, as: UTF8.self)
  }

  /// One hook line as the helper writes it, its time left for the fake to stamp. A `PreToolUse` or `PostToolUse` with no `tool_use_id` gets one, as Claude's always have, so a
  /// call's two lines pair (lane-mark9 item 1), and unique per call (lane-mark11 item 4c): each such `PreToolUse` a new one, and the next such `PostToolUse` of the same tool and
  /// prompt the oldest still open (`fakeToolUseID`).
  func hook(_ fields: [String: Any], generation: UInt64) throws -> String {
    var stdin = fields
    stdin["session_id"] = "s\(generation)"
    stdin["transcript_path"] = file("transcript-\(generation).jsonl").path
    let event = fields["hook_event_name"] as? String ?? ""
    if ["PreToolUse", "PostToolUse"].contains(event), stdin["tool_use_id"] == nil {
      stdin["tool_use_id"] = fakeToolUseID(
        isStart: event == "PreToolUse", tool: fields["tool_name"] as? String ?? "", prompt: fields["prompt_id"] as? String ?? "", generation: generation)
    }
    let data = try JSONSerialization.data(withJSONObject: stdin)
    let replies = ReplyCaptureStore(layout: layout, agent: agentID)
    let line = ClaudeHookProjection.line(
      stdin: data, event: event, agent: Self.agentName, generation: generation, at: Date(timeIntervalSince1970: 1),
      born: writesBorn ? Date(timeIntervalSince1970: 0.5) : nil, keepReply: { replies.keep($0, generation: Generation(rawValue: generation)!) })
    return String(decoding: line, as: UTF8.self)
  }

  /// Replaced by the Enter's number when the fake writes a line (lane-mark11 item 4c): a line file written at every Enter, as `<name>-tool-pre.lines` is, names a new call each time.
  static let enterMark = "ENTERNO"
  /// Each fake call's id still open, by generation, tool and prompt, oldest first; and how many were made.
  private var _openToolIDs: [String: [String]] = [:]
  private var _toolIDs = 0

  /// A fake `tool_use_id`, unique per call (review-mark3 round 4 part 4: "toolu_FAKE_<tool>_<prompt>" repeated within a prompt, so two calls could pair across). A start gets a new
  /// one; an end takes the oldest start still open of the same tool and prompt, or a new one with none open. Each carries `enterMark`, which the fake makes the Enter's number.
  private func fakeToolUseID(isStart: Bool, tool: String, prompt: String, generation: UInt64) -> String {
    let key = "\(generation)|\(tool)|\(prompt)"
    return lock.withLock {
      if !isStart, let oldest = _openToolIDs[key]?.first {
        _openToolIDs[key]?.removeFirst()
        return oldest
      }
      _toolIDs += 1
      // The Enter and the count first: a line keeps only a `tool_use_id`'s first 32 bytes (`ClaudeHookProjection.maxBareToolNameBytes`).
      let id = "toolu_FAKE\(Self.enterMark)_\(_toolIDs)_\(tool)_\(prompt)"
      if isStart { _openToolIDs[key, default: []].append(id) }
      return id
    }
  }

  /// A fresh Claude session at its prompt after one clean turn.
  func startLines(generation: UInt64, prompt: String = "fix the bug", reply: String = "Done.") throws -> String {
    try [
      hook(["hook_event_name": "SessionStart", "source": "startup"], generation: generation),
      hook(["hook_event_name": "UserPromptSubmit", "prompt_id": "p\(generation)", "prompt": prompt], generation: generation),
      hook(
        ["hook_event_name": "Stop", "prompt_id": "p\(generation)", "last_assistant_message": reply, "background_tasks": []],
        generation: generation),
    ].joined()
  }

  func write(_ text: String, to name: String) throws {
    try text.write(to: file(name), atomically: true, encoding: .utf8)
  }

  /// The agent's Bash call around an Enter's `.spawn` children, for the fake named `name` of `generation`.
  private func writeToolLines(_ name: String, generation: UInt64) throws {
    let call: [String: Any] = ["tool_name": "Bash", "prompt_id": "p\(generation)"]
    try write(try hook(call.merging(["hook_event_name": "PreToolUse"]) { $1 }, generation: generation), to: "\(name)-tool-pre.lines")
    try write(try hook(call.merging(["hook_event_name": "PostToolUse"]) { $1 }, generation: generation), to: "\(name)-tool-post.lines")
  }

  /// Starts the predecessor (generation 1) and records its launch in the journal.
  func startPredecessor() async throws {
    try writeToolLines("a", generation: 1)
    try writeTiming("a")
    let pane = try panes.launch(Self.script("a"))
    let monitor = watch(pane, generation: 1, spool: "a.jsonl")
    lock.withLock { _panes[predecessor] = (pane, monitor) }
    let start = GenerationStart(
      generation: .first, reason: .launch, account: .claudePersonal, model: "haiku", conversation: ConversationID("conv-1"))
    let root = try panes.root(of: pane)
    processes.track(paneID: pane.id, agent: predecessor, root: AgentProcessIdentity(pid: root.pid, startMicroseconds: root.startMicroseconds))
    let load = await AgentLaunchRecord.record(
      start, of: agentID, process: AgentProcessIdentity(pid: root.pid, startMicroseconds: root.startMicroseconds),
      store: store, expectingHistory: false, at: Date())
    XCTAssertNotNil(load.lineage, "\(load)")
  }

  /// The successor (generation 2), as I1c's launcher stages it: its kickoff is its initial prompt.
  func startSuccessor(kickoff: String) throws -> SuccessorHandle {
    try startSuccessor(kickoff: kickoff, as: successor)
  }

  /// The fake's name for a generation: `a` for the first, `b` for the second, and so on.
  static func fakeName(of generation: Generation) -> String {
    String(UnicodeScalar(UInt8(96 + min(max(generation.rawValue, 1), 26))))
  }

  /// A successor of any generation: a run that rolled back took generation 2, so the next try's is 3.
  func startSuccessor(kickoff: String, as ref: AgentRef) throws -> SuccessorHandle {
    let name = Self.fakeName(of: ref.generation)
    try write(kickoff, to: "\(name)-kickoff.txt")
    try writeToolLines(name, generation: ref.generation.rawValue)
    try writeTiming(name)
    let pane = try panes.launch(Self.script(name))
    let monitor = watch(pane, generation: ref.generation.rawValue, spool: "\(name).jsonl")
    lock.withLock {
      _panes[ref] = (pane, monitor)
      _kickoffs.append(kickoff)
    }
    let root = try panes.root(of: pane)
    processes.track(paneID: pane.id, agent: ref, root: AgentProcessIdentity(pid: root.pid, startMicroseconds: root.startMicroseconds))
    return SuccessorHandle(
      agent: ref, paneID: pane.id, process: AgentProcessIdentity(pid: root.pid, startMicroseconds: root.startMicroseconds),
      conversation: ConversationID("conv-\(ref.generation.rawValue)"))
  }

  private func watch(_ pane: SessionPane, generation: UInt64, spool name: String) -> AgentPaneMonitor {
    let spool = file(name).path
    let configuration = AgentPaneSignals.Configuration(
      agent: Self.agentName, generation: generation, subscription: .claudePersonal, spoolPath: spool, launchedAt: Date(),
      launchVersion: launchVersion, expectsStatusLine: false)
    return monitors.watch(
      paneID: pane.id, configuration: configuration, source: PaneOutputOfFakePane(pane: pane), rolledSpoolPath: spool + ".1",
      spoolCapBytes: 8 << 20)
  }

  // MARK: The coordinator

  func makeCoordinator(collector: any HandoffInputCollector = NoCollector()) {
    let environment = RotationEnvironment(
      store: store, arbiter: arbiter, control: PaneRotationControl(seams: Seams(harness: self)),
      launcher: Launcher(harness: self), turnEnds: turnWatch, archive: LayoutHandoffArchive(layout: layout),
      collector: collector, messages: NoMessages(),
      makeNonce: { [self] in nextNonce() },
      onStatus: { [self] status in lock.withLock { _statuses.append(status) } })
    coordinator = RotationCoordinator(agent: agentID, environment: environment)
  }

  private func nextNonce() -> String {
    lock.withLock {
      defer { _nonce += 1 }
      return nonceList[_nonce % nonceList.count]
    }
  }

  // MARK: The App's tick, minimal

  /// One tick of `RotationService`: every pane's drain to the turn watch and the fold (its activity to
  /// the coordinator, in order), an exited CLI to the turn watch, then one observation of the active
  /// generation's pane.
  func tick(
    owner: OwnerCommand? = nil, settings: RotationTrigger = RotationTrigger(minimumNotice: 0), pressure: UsagePressure? = nil
  ) async {
    // As the App's banner click (lane-mark13 item 4): Rotate Anyway carries what the newest status's banner named, then the tick goes on.
    if owner == .rotateAnyway {
      let banner = RotationBanners.display(statuses.last ?? .nominal, facts: RotationBannerFacts(percent: nil, mode: .automatic), time: { _ in "" }).banner
      await coordinator.rotateAnyway(banner?.rotateAnywayClick)
      return await tick(settings: settings, pressure: pressure)
    }
    let active = await coordinatorActive()
    for (agent, watched) in lock.withLock({ _panes }) {
      let (signals, events) = watched.monitor.poll()
      turnWatch.feed(events, of: agent)
      let fold = lock.withLock { _folds[agent] } ?? RotationPaneFold(provider: .claude, seenPromptInputAt: signals.machine.lastPromptInputAt)
      let step = fold.applying(events, lastPromptInputAt: signals.machine.lastPromptInputAt)
      lock.withLock { _folds[agent] = step.fold }
      for activity in step.activity { await coordinator.activity(activity, of: agent) }
      if signals.machine.state == .exited { turnWatch.ended(agent) }
    }
    guard let watched = pane(of: active) else { return }
    // As the App's tick (lane-mark8 item 6): the CLI's tree first, then one read of the pane's signals made after it, which tells the tree by its turns and makes the observation.
    let tree = ProtectedOperationScan.snapshot(root: watched.pane.session.childPID)
    let current = watched.monitor.current
    // cl5b: as the App's verdict, the screen's reading and its lead region — none unless `drawsLeadRegion`.
    let shown = shownScreen(of: watched.pane)
    let context = VerdictContext(
      writeGate: current.signals.writeGate(SignalSupport()), terminal: current.signals.terminal,
      isRotationHold: current.isRotationHold, isInputLocked: current.isInputLocked,
      claudeView: shown.map { ClaudeViewReader.read($0, of: current.signals) },
      leadRegion: ClaudeLeadRegion.reading(on: shown, of: current.signals), isPlanModeWait: current.isPlanModeWait)
    let holds = current.signals.machine.injectionVerdict(for: .handoffRequest, now: Date(), context: context).holds
    let reading = RotationPaneReading(
      agent: active, provider: .claude, state: current.signals.machine.state, holds: holds,
      reading: current.signals.reading(now: Date()), lastCleanTurnEndAt: current.signals.machine.lastCleanTurnEndAt,
      isTurnOpen: current.signals.machine.isTurnOpen, dependents: current.signals.machine.dependents)
    let work = lock.withLock { _folds[active] }?.work(now: Date()) ?? .none
    await noteLaunchTime(of: watched)
    // As the App's tick: the tree is told by the turns this observation reads (lane-mark6 item 1).
    let turns = current.signals.machine.turnWindows
    let made = RotationObservationMaker.observation(
      reading, work: work, protectedOperations: observedProcesses(in: tree, of: watched.pane, turns: turns), owner: owner,
      settings: settings, isOptedOut: false, usagePressure: pressure, cliHelpers: observedHelpers(in: tree, of: watched.pane, turns: turns),
      stopPhase: observedStopPhase(in: tree, of: watched.pane, turns: turns))
    await coordinator.observe(withReadingFraction(made))
  }

  /// `observation` with the context reading a test set (`readingFraction`): the fakes write no percent of their own.
  private func withReadingFraction(_ observation: RotationObservation) -> RotationObservation {
    guard let fraction = lock.withLock({ _readingFraction }), observation.agent.generation == .first else { return observation }
    let reading = RotationReading(
      generation: observation.agent.generation, fraction: fraction, usedTokens: nil, windowTokens: nil, confidence: .exact,
      source: .statusLine, isAfterLastTurnEnd: true)
    return RotationObservation(
      agent: observation.agent, reading: reading, work: observation.work, input: observation.input,
      protectedOperations: observation.protectedOperations, owner: observation.owner, usagePressure: observation.usagePressure,
      settings: observation.settings, isOptedOut: observation.isOptedOut, dependents: observation.dependents, carried: observation.carried,
      cliHelpers: observation.cliHelpers, stopPhase: observation.stopPhase)
  }

  /// As the App's tick (`RotationService.noteLaunchTime`): a tree with a process the pane's set doesn't know
  /// is noted with a drain of the pane's signals made after that tree was read.
  private func noteLaunchTime(of watched: (pane: SessionPane, monitor: AgentPaneMonitor)) async {
    let root = watched.pane.session.childPID
    let tree = ProtectedOperationScan.snapshot(root: root)
    guard launchProcesses.value(of: watched.pane.id).wantsNote(of: tree, root: root) else { return }
    let drained = await watched.monitor.drainForWrite()
    let hasTurnActivity = drained.undrained == nil ? drained.signals.machine.turnActivitySinceStart : nil
    launchProcesses.note(tree, root: root, hasTurnActivity: hasTurnActivity, pane: watched.pane.id)
  }

  /// A short startup grace, for a test of a helper from launch that starts past the App's grace (behind the folder trust dialog, 23 s in headed QA 2026-10-11): the fake's
  /// `<name>-launch.spawn` children start 0.8 s in, before its first prompt, so only the pane's launch-time set leaves them out of the wait for helpers.
  static let lateLaunchGrace: TimeInterval = 0.5
  /// The startup grace this harness's scans give: the App's own (`ProtectedOperationScan.startupGrace`, 15 s, which ends at the session's first turn: lane-mark11 item 1, item 4a),
  /// or `lateLaunchGrace` for a test of a helper from launch past it. Set it before the panes start.
  var scanStartupGrace: TimeInterval = ProtectedOperationScan.startupGrace
  /// A fake writes a turn's `Stop` line 0.2 s after its prompt's line, and starts an Enter's children right after that prompt's: those are born 0.2 s before the turn's end, and what
  /// it starts at a turn's end after it. So the harness's Stop phase starts 0.1 s before the end, where the App allows a real CLI's 2 s on Claude and 1 s on Codex
  /// (`ProtectedOperationScan.turnEndLag(for:)`, pinned by its own tests). Only the Stop phase reads it: a turn is the agent's to its end (lane-mark9 item 1).
  static let fakeTurnEndLag: TimeInterval = 0.1
  /// The margin this harness's Stop-phase looks give a turn's end: `fakeTurnEndLag`, or nil for the App's own, by the pane's CLI. Set it before the panes start.
  var turnEndLag: TimeInterval? = RotationFakeCLIHarness.fakeTurnEndLag
  /// A fake writes its lines when it plays them, with no helper's birth, and starts a turn's end children right after its `Stop` line: a hook of the fake is born from that line on,
  /// within moments. The App's reach is a second either side on Claude (`AgentTurnWindows.claudeHookReach`), longer than a fake's whole turn, so the harness gives 0.3 s after the
  /// line and none before it. Set it before the panes start; nil gives the App's own.
  var hookReach: AgentTurnWindows.HookReach? = RotationFakeCLIHarness.fakeHookReach
  static let fakeHookReach = AgentTurnWindows.HookReach(before: 0, after: 0.3)
  /// Each hook line carries its helper's birth (`born`), 50 ms before the fake writes it, as Corc's helper writes it (lane-mark8 item 1). Off: no birth, as before.
  var writesBorn = false
  /// Each fake's turn timing, written as `<name>.timing` when its pane starts: its children `spawn` seconds after its prompt's line, its reply `reply` seconds after them.
  private(set) var turnTiming: (spawn: TimeInterval, reply: TimeInterval)?

  /// lane-mark9 item 6 (review-mark3: the seam was faked where the bugs lived): the fakes play at the App's own margins. The scans take the App's Stop phase (2 s on Claude) and
  /// hook reach (a second either side), every hook line carries its helper's birth, and an Enter's turn lasts `spawnAfter + replyAfter` (3 s or more): its children start
  /// `spawnAfter` after its prompt's line, inside a Bash call (or none, with no `.spawn`), its reply `replyAfter` after them. A `PreToolUse` with no `PostToolUse` is the test's own
  /// line: write it in an Enter's lines. Call it before the panes start.
  func useTheAppsMargins(spawnAfter: TimeInterval = 1.5, replyAfter: TimeInterval = 1.5) {
    turnEndLag = nil
    hookReach = nil
    writesBorn = true
    turnTiming = (spawnAfter, replyAfter)
  }

  /// `<name>.timing` for the fake named `name`, when a timing is set.
  private func writeTiming(_ name: String) throws {
    guard let timing = turnTiming else { return }
    try write("\(timing.spawn) \(timing.reply)", to: "\(name).timing")
  }
  /// Each pane's children, placed once for good as the App's tick and looks place them (lane-mark8 item 3).
  let childVerdicts = PaneChildVerdicts()

  /// The pane's verdicts after a look at `tree` with `turns`, as the App notes them at each look, with what its orphans came under (lane-mark12 item 3).
  func verdicts(_ tree: [ProcessSnapshotEntry], root: Int32, turns: AgentTurnWindows, pane: UUID) -> ChildVerdicts {
    let origins = processes.orphans(ofPane: pane).compactMap(\.origin)
    return childVerdicts.note(tree, root: root, turns: turns, at: Date(), pane: pane, hookReach: hookReach, orphanOrigins: origins, startupGrace: scanStartupGrace)
  }

  /// The pane's turns as its signals know them now, on a drain made now (lane-mark6 item 1). None for a pane the harness doesn't watch.
  func turns(of pane: SessionPane) async -> AgentTurnWindows {
    guard let monitor = lock.withLock({ _panes.values.first { $0.pane.id == pane.id }?.monitor }) else { return .none }
    return await monitor.drainForWrite().signals.machine.turnWindows
  }

  /// The same scan as the App makes it at the cutover: the tree, then the pane's turns on a drain made after it.
  func backgroundProcesses(of pane: SessionPane) async -> [ProtectedOperation] {
    await look(at: pane).holding
  }

  /// What the App's tick observes in `tree`, read before `turns`: the background processes and any `git` in the CLI's own trees (lane-mark3 item 8), and what left the CLI's tree
  /// from the agent's work (lane-mark11 item 2).
  func observedProcesses(in tree: [ProcessSnapshotEntry], of pane: SessionPane, turns: AgentTurnWindows) -> [ProtectedOperation] {
    let root = pane.session.childPID
    let launchTime = launchProcesses.value(of: pane.id)
    let verdicts = verdicts(tree, root: root, turns: turns, pane: pane.id)
    return ProtectedOperationScan.backgroundProcesses(
      in: tree, root: root, turns: turns, startupGrace: scanStartupGrace, launchTime: launchTime, hookReach: hookReach,
      verdicts: verdicts)
      + ProtectedOperationScan.ownGit(
        in: tree, root: root, turns: turns, startupGrace: scanStartupGrace, launchTime: launchTime, hookReach: hookReach,
        verdicts: verdicts)
      + workOrphans(in: tree, of: pane, turns: turns, verdicts: verdicts)
  }

  /// What the App's tick lists of what the CLI started for itself in the same `tree` (lane-mark4 item 1). What left the tree from one of its own is never here (lane-mark12 item 2).
  func observedHelpers(in tree: [ProcessSnapshotEntry], of pane: SessionPane, turns: AgentTurnWindows) -> [ProtectedOperation] {
    let root = pane.session.childPID
    let verdicts = verdicts(tree, root: root, turns: turns, pane: pane.id)
    return ProtectedOperationScan.helpersInFlight(
      in: tree, root: root, turns: turns, startupGrace: scanStartupGrace, launchTime: launchProcesses.value(of: pane.id),
      hookReach: hookReach, verdicts: verdicts)
  }

  /// What the App's tick lists of the CLI's own Stop phase in the same `tree` (lane-mark10 item 8).
  func observedStopPhase(in tree: [ProcessSnapshotEntry], of pane: SessionPane, turns: AgentTurnWindows) -> [ProtectedOperation] {
    let root = pane.session.childPID
    let verdicts = verdicts(tree, root: root, turns: turns, pane: pane.id)
    return ProtectedOperationScan.stopPhase(
      in: tree, root: root, turns: turns, startupGrace: scanStartupGrace, launchTime: launchProcesses.value(of: pane.id), turnEndLag: turnEndLag,
      hookReach: hookReach, verdicts: verdicts)
  }

  /// What left `pane`'s CLI tree and still runs, read off its tracked tree as the App reads its launcher's (lane-mark10 item 6, lane-mark11 item 2, lane-mark12 item 7).
  func orphans(of pane: SessionPane) -> [TrackedProcessTree.Orphan] {
    processes.orphans(ofPane: pane.id)
  }

  /// Retire's look at `pane`, as the App's (`RotationPaneSeamsAdapter.retireLook`): the tree, then the pane's turns, then the verdicts; or none, or none ever (`retireLook`).
  func retireLook(at pane: SessionPane) async -> RetireSparing.Look? {
    switch retireLook {
    case .fails: return nil
    case .hangs:
      try? await Task.sleep(nanoseconds: 120_000_000_000)
      return nil
    case .reads:
      let root = pane.session.childPID
      let tree = ProtectedOperationScan.snapshot(root: root)
      let turns = await turns(of: pane)
      let verdicts = verdicts(tree, root: root, turns: turns, pane: pane.id)
      guard let rootEntry = tree.first(where: { $0.pid == root }) else { return nil }
      return RetireSparing.Look(root: rootEntry, turns: turns, launchTime: launchProcesses.value(of: pane.id), verdicts: verdicts)
    }
  }

  /// `pane`'s orphans of the agent's work as the App's scans read them with `tree` and `turns` (lane-mark11 item 2). What retire spares it reads at retire (`RetireSparing`).
  func workOrphans(in tree: [ProcessSnapshotEntry], of pane: SessionPane, turns: AgentTurnWindows, verdicts: ChildVerdicts) -> [ProtectedOperation] {
    let orphans = orphans(of: pane)
    guard !orphans.isEmpty, let root = tree.first(where: { $0.pid == pane.session.childPID }) else { return [] }
    return ProtectedOperationScan.workOrphans(
      orphans, root: root, turns: turns, startupGrace: scanStartupGrace, launchTime: launchProcesses.value(of: pane.id), hookReach: hookReach, verdicts: verdicts)
  }

  private func look(at pane: SessionPane) async -> (tree: [ProcessSnapshotEntry], holding: [ProtectedOperation]) {
    let root = pane.session.childPID
    let tree = ProtectedOperationScan.snapshot(root: root)
    let turns = await turns(of: pane)
    let verdicts = verdicts(tree, root: root, turns: turns, pane: pane.id)
    // As the App's scans: one process for each helper from launch, and what it starts holds (lane-mark4 item 3); and what left the tree from the agent's work.
    return (tree, ProtectedOperationScan.backgroundProcesses(
      in: tree, root: root, turns: turns, startupGrace: scanStartupGrace, launchTime: launchProcesses.value(of: pane.id),
      hookReach: hookReach, verdicts: verdicts) + workOrphans(in: tree, of: pane, turns: turns, verdicts: verdicts))
  }

  /// What the CLI started for itself that runs, as the App's seam reads it: the tree, then the pane's turns, without the pane's launch-time helpers.
  func helpersInFlight(of pane: SessionPane) async -> [ProtectedOperation] {
    let root = pane.session.childPID
    let tree = ProtectedOperationScan.snapshot(root: root)
    let turns = await turns(of: pane)
    let verdicts = verdicts(tree, root: root, turns: turns, pane: pane.id)
    return ProtectedOperationScan.helpersInFlight(
      in: tree, root: root, turns: turns, startupGrace: scanStartupGrace, launchTime: launchProcesses.value(of: pane.id),
      hookReach: hookReach, verdicts: verdicts)
  }

  private func coordinatorActive() async -> AgentRef {
    let load = await store.load()
    return AgentRef(agentID: agentID, generation: load.lineage?.activeGeneration ?? .first)
  }

  /// Ticks every 50 ms until `condition` holds, up to `seconds`.
  func tick(
    until condition: () async -> Bool, within seconds: TimeInterval = 20, pressure: UsagePressure? = nil
  ) async -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
      await tick(pressure: pressure)
      if await condition() { return true }
      try? await Task.sleep(nanoseconds: 50_000_000)
    }
    return await condition()
  }

  /// Ticks until a full context asks — the banner with Start Fresh Session, on every Rotation setting (Chase's
  /// Q115, 2026-10-12) — then clicks Start Fresh Session.
  func startFreshSessionWhenAsked(
    within seconds: TimeInterval = 20, file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    let isAsking = await tick(
      until: { self.statuses.last.map { $0.isContextFull && $0.wait == .askFirst } ?? false }, within: seconds)
    XCTAssertTrue(isAsking, "the full context never asked: \(String(describing: statuses.last))", file: file, line: line)
    await tick(owner: .startFreshSession)
  }

  func hasPhase(_ phase: RotationPhase) async -> Bool {
    await coordinator.phaseHistory.contains(phase)
  }

  /// How long a rollback may take from its phase to its journal line: the successor's end by signal is the long
  /// step.
  static let rollbackJournalWait: TimeInterval = 10

  /// A rollback, seen whole. The run records the phase first; it ends the successor and lifts the lock before it
  /// writes the journal, and publishes last — so statuses read right at the phase can still end at the run's
  /// last phase, and the wait a rollback shows is gone at the next observation. Ticks until the phase is in the
  /// history, then waits for the journal's line with no further tick: the coordinator sees nothing new.
  func tickUntilRolledBack(within seconds: TimeInterval = 40) async -> Bool {
    guard await tick(until: { await self.hasPhase(.rolledBack) }, within: seconds) else { return false }
    let deadline = Date().addingTimeInterval(Self.rollbackJournalWait)
    while await rollbackReasons().isEmpty, Date() < deadline {
      try? await Task.sleep(nanoseconds: 20_000_000)
    }
    return await !rollbackReasons().isEmpty
  }

  /// Why the journal says each run rolled back, oldest first (`RotationRollback.description`, one line). The
  /// durable word on a rollback: nothing rewrites it.
  func rollbackReasons() async -> [String] {
    let records = (try? await store.journal.read(stream: .lineage, after: 0)) ?? []
    return records.compactMap { record in
      guard let event = try? LineageEvent.decode(record.payload, revision: record.revision),
            case .rolledBack(_, _, let reason) = event.change
      else { return nil }
      return reason
    }
  }

  // MARK: Conformers

  /// The App's seams over the fake panes: the real injection runner, the monitors' holds, and retire
  /// by signal.
  struct Seams: RotationPaneSeams {
    let harness: RotationFakeCLIHarness

    func pane(of agent: AgentRef) async -> UUID? { harness.pane(of: agent)?.pane.id }

    func inject(
      _ write: AutomationWrite, into pane: UUID, lease: AutomationLease, writeAhead: any AutomationWriteAhead
    ) async -> AutomationWriteOutcome {
      guard let watched = harness.lock.withLock({ harness._panes.values.first { $0.pane.id == pane } }) else {
        return .notWritten("not watched")
      }
      let arbiter = harness.arbiter
      let screens = harness.screens(of: pane)
      let target = MonitorInjectionPane(
        monitor: watched.monitor, writer: FakePaneWriter(pane: watched.pane, box: screens?.box, region: screens?.region),
        support: { SignalSupport() },
        arbiter: { await arbiter.holds(lease) ? .granted : .busy("not the holder") },
        screen: { screens.map { $0.region.look(at: watched.pane, box: $0.box) } })
      let outcome = await PaneInjectionRunner(sleep: { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) })
        .run(write, into: target, writeAhead: writeAhead)
      harness.lock.withLock { harness._writeOutcomes.append("\(outcome)") }
      return outcome
    }

    func setRotationHold(_ isHeld: Bool, pane: UUID) async {
      harness.monitors.holds.setRotationHold(isHeld, pane: pane)
    }

    func setPlanModeWait(_ isWaiting: Bool, pane: UUID) async {
      harness.monitors.holds.setPlanModeWait(isWaiting, pane: pane)
    }

    func setInputLock(_ isLocked: Bool, pane: UUID) async {
      harness.monitors.holds.setInputLock(isLocked, pane: pane)
    }

    func noteRotationTurn(_ isStarting: Bool, pane: UUID) async {
      harness.lock.withLock { harness._turnNotes.append(isStarting) }
    }

    func backgroundProcesses(pane: UUID) async -> [ProtectedOperation] {
      guard let watched = harness.lock.withLock({ harness._panes.values.first { $0.pane.id == pane } }) else { return [] }
      let look = await harness.look(at: watched.pane)
      harness.lock.withLock {
        harness._looks.append(ProcessLook(tree: look.tree.dropFirst().map(\.name).sorted(), holding: look.holding.map(\.name).sorted()))
      }
      return look.holding
    }

    func stopPhaseProcesses(pane: UUID) async -> [ProtectedOperation] {
      guard let watched = harness.lock.withLock({ harness._panes.values.first { $0.pane.id == pane } }) else { return [] }
      let root = watched.pane.session.childPID
      let tree = ProtectedOperationScan.snapshot(root: root)
      let turns = await harness.turns(of: watched.pane)
      let verdicts = harness.verdicts(tree, root: root, turns: turns, pane: pane)
      let found = ProtectedOperationScan.stopPhase(
        in: tree, root: root, turns: turns, startupGrace: harness.scanStartupGrace,
        launchTime: harness.launchProcesses.value(of: pane), turnEndLag: harness.turnEndLag, hookReach: harness.hookReach,
        verdicts: verdicts)
      harness.lock.withLock { harness._stopPhaseLooks.append(found.map(\.name).sorted()) }
      return found
    }

    func helpersInFlight(pane: UUID) async -> [ProtectedOperation] {
      guard let watched = harness.lock.withLock({ harness._panes.values.first { $0.pane.id == pane } }) else { return [] }
      let helpers = await harness.helpersInFlight(of: watched.pane)
      harness.lock.withLock { harness._helperLooks.append(helpers.map(\.name).sorted()) }
      return helpers
    }

    func unsentInput(pane: UUID) async -> UnsentInput? {
      harness.lock.withLock { harness._panes.values.first { $0.pane.id == pane } }?.monitor.current.signals.machine
        .unsentInput(now: Date())
    }

    func dependents(pane: UUID) async -> SessionDependents {
      guard let monitor = harness.lock.withLock({ harness._panes.values.first { $0.pane.id == pane } })?.monitor else {
        return .none
      }
      return await monitor.drainForWrite().signals.machine.dependents
    }

    func turnSettle(pane: UUID, since handoff: HandoffMark) async -> TurnSettle {
      guard let monitor = harness.lock.withLock({ harness._panes.values.first { $0.pane.id == pane } })?.monitor else {
        return .settled
      }
      let drained = await monitor.drainForWrite()
      return drained.signals.turnSettle(now: drained.now, since: handoff)
    }

    /// As the App's (A8, lane-mark12 item 7): `RetireSparing` reads the pane's orphans, then takes the bounded look the App's retire takes, and `AgentPaneProcesses.end(_:sparing:)`
    /// ends the rest: SIGTERM to the CLI and its recorded tree, up to the grace, then the SIGKILL sweep. What left the CLI's tree from one of its own trees is spared (lane-mark10
    /// item 6, lane-mark12 item 2), and with a look that fails, every orphan (lane-mark12 item 1); what left it from the agent's work ends with the rest (lane-mark11 item 2).
    func retire(_ agent: AgentRef) async -> Bool {
      await retireOutcome(agent).isEnded
    }

    /// The same, with what the end left running for a `git` (lane-mark14 items 3 and 5), as the App's adapter reports it.
    func retireOutcome(_ agent: AgentRef) async -> RetireOutcome {
      guard let watched = harness.pane(of: agent) else { return RetireOutcome(isEnded: true) }
      if let beforeRetire = harness.beforeRetire { await beforeRetire() }
      // What the fake started is recorded while it is still its parent, so `close()` ends it too.
      harness.panes.recordTrees()
      // The orphans are read before the look and again after it (lane-mark13 item 7), as the App's retire reads them.
      let spared = await RetireSparing.spared(
        { harness.processes.orphans(ofPane: watched.pane.id) }, deadline: harness.retireLookDeadline, startupGrace: harness.scanStartupGrace, hookReach: harness.hookReach
      ) { await harness.retireLook(at: watched.pane) }
      // Never git (lane-mark13 item 1), as the App's launcher ends a retired pane.
      let report = await harness.processes.endReport(watched.pane.id, sparing: spared, neverGit: .eachChild)
      return RetireOutcome(isEnded: report.isEnded, leftForGit: report.leftForGit, isEndedButForGit: report.isEndedButForGit)
    }

    /// As the App's (lane-mark13 item 1): a real end, by identity, through `AgentPaneProcesses`. It returned true and did nothing, so no test could see what Rotate Anyway's end
    /// at the click stopped (review-mark4 M1 survived).
    func end(process: AgentProcessIdentity) async -> Bool {
      await harness.processes.end(process: process)
    }

    /// As the App's launcher: never a `git` (`.wholeTree`), and ended only for a hook that still ran (`AgentPaneProcesses.endHook`).
    func endHook(process: AgentProcessIdentity) async -> Bool {
      harness.lock.withLock { harness._hookEnds.append(process) }
      return await harness.processes.endHook(process: process)
    }
  }

  /// I1c's launcher, minimal: the successor starts with its kickoff, adopt takes the cell.
  struct Launcher: SuccessorLauncher {
    let harness: RotationFakeCLIHarness

    func launch(_ request: SuccessorLaunchRequest) async throws -> SuccessorHandle {
      if let failure = harness.launchFailure {
        harness.lock.withLock { harness._kickoffs.append(request.kickoff) }
        throw LaunchFailure(reason: failure)
      }
      XCTAssertEqual(request.successor.agentID, harness.agentID)
      XCTAssertTrue(
        (2...UInt64(1 + harness.successorLimit)).contains(request.successor.generation.rawValue),
        "an unexpected fresh session: \(request.successor)")
      // The first session, or a fresh session that rotates in its turn (lane-mark10 item 2).
      XCTAssertEqual(request.predecessor.agentID, harness.agentID)
      XCTAssertLessThan(request.predecessor.generation.rawValue, request.successor.generation.rawValue)
      return try harness.startSuccessor(kickoff: request.kickoff, as: request.successor)
    }

    func launchRefusal(for target: RotationTarget, replacing predecessor: AgentRef) async -> String? { nil }

    func launchesWithMessageTools(for target: RotationTarget, replacing predecessor: AgentRef) async -> Bool { true }
    func launchFolder(replacing predecessor: AgentRef) async -> String? { "/private/tmp/corc-fake-project" }

    func boundConversation(of successor: SuccessorHandle) async -> ConversationID? { successor.conversation }

    func adopt(_ successor: SuccessorHandle, replacing predecessor: AgentRef) async -> AdoptOutcome {
      harness.lock.withLock { harness._adopted += 1 }
      return .adopted(warning: nil)
    }

    func discard(_ paneID: UUID) async -> Bool {
      guard let watched = harness.lock.withLock({ harness._panes.values.first { $0.pane.id == paneID } }) else { return true }
      kill(watched.pane.session.childPID, SIGKILL)
      return true
    }
  }

  /// As the App's `PlainSuccessorLauncher.Failure`: its words are a `LocalizedError`'s.
  struct LaunchFailure: Error, LocalizedError {
    let reason: String
    var errorDescription: String? { reason }
  }

  struct NoCollector: HandoffInputCollector {
    func collect(for agent: AgentRef) async throws -> HandoffBuilderInput { HandoffBuilderInput(entries: []) }
  }

  struct NoMessages: RotationMessages {
    func unconfirmed(for agent: AgentRef) async -> [UnconfirmedMessage] { [] }
    func cutoverWon(agent: AgentID, from: Generation, to: Generation) async {}
  }
}

/// A fake pane's PTY as the injector writes it, each write bounded (B1).
private struct FakePaneWriter: PaneByteWriter {
  let pane: SessionPane
  /// cl5b: the pane's drawn box, which takes what is typed as the fake draws it, and its lead region, which notes the
  /// write as the App's injector does; nil with no screen.
  var box: ClaudeBoxScreen?
  var region: FakeLeadRegion?

  func write(_ bytes: Data, within seconds: TimeInterval) throws {
    box?.took(bytes)
    region?.automationWrote(bytes)
    do {
      try pane.write(bytes, within: seconds)
    } catch PTYSessionError.writeTimedOut(let written) {
      throw PaneWriteTimedOut(written: written)
    }
  }
}

/// A fake pane as the monitor reads it — the App's `SessionPaneOutput`, for the test: its frames and
/// its process's exit.
private struct PaneOutputOfFakePane: PaneOutputSource {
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

  var exitedAt: Date? {
    pane.activity.snapshot().exitedAtNanos.map { stamp in
      let nanos = PaneClock.nowNanos()
      return Date().addingTimeInterval(-(nanos > stamp ? Double(nanos - stamp) / 1_000_000_000 : 0))
    }
  }
}
