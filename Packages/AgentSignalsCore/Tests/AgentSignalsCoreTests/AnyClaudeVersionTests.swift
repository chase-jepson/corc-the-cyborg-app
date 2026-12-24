import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// lane-anyver — Chase, 2026-10-23: "We need to update this so that commandos (corc) auto-drives any version of
/// claude". Writes run on every Claude version CommandOS can read; safety rests on the live, per-pane, fail-closed
/// checks. What still keys on a version keys on the pane's own report, never the launch's cached `--version` (A2).
final class AnyClaudeVersionTests: XCTestCase {
  private let support = SignalSupport()
  private var folders: [TempFolder] = []

  override func tearDown() {
    folders.forEach { $0.remove() }
    folders = []
    super.tearDown()
  }

  // MARK: The write gate (P1)

  /// ⟲ P1: every Claude version CommandOS can read is written to — an update pauses nothing.
  func testClaudeWritesRunOnEveryVersionCommandOSCanRead() {
    for version in ["2.1.293", "2.1.309", "2.1.311", "2.1.311 (Claude Code)", "v2.2.0", "V3.0.0", "3.0"] {
      XCTAssertEqual(support.writeGate(provider: .claude, version: version), .allowed, version)
    }
  }

  /// ⟲ P1 KEEP, mutant "versionUnknown writes": a Claude version CommandOS can't read holds, fail closed.
  func testAClaudeVersionCommandOSCantReadHolds() {
    for version in [nil, "", "unknown", "dev", "Claude Code", "2.1.311-beta", "2..311", "2.1.311."] as [String?] {
      XCTAssertEqual(
        support.writeGate(provider: .claude, version: version), .paused(.versionUnknown(.claude)), "\(String(describing: version))")
    }
  }

  /// ⟲ CX6 (H1), mutant "`versionUnknown` writing": Codex follows the same rule once its writes are on: every version Corc
  /// can read, a made-up one too; one it can't read holds. With its writes off, none writes (A20).
  func testCodexWritesRunOnEveryVersionItCanReadOnceOn() {
    let on = SignalSupport(isCodexWriteEnabled: true)
    for version in ["0.157.1", "0.161.0", "codex-cli 0.164.0", "0.999.0", "v1.0"] {
      XCTAssertEqual(on.writeGate(provider: .codex, version: version), .allowed, version)
      XCTAssertEqual(support.writeGate(provider: .codex, version: version), .paused(.providerWritesOff(.codex)), version)
    }
    for version in [nil, "", "unknown", "0.164.0-alpha", "0..164"] as [String?] {
      XCTAssertEqual(on.writeGate(provider: .codex, version: version), .paused(.versionUnknown(.codex)), "\(String(describing: version))")
      XCTAssertEqual(support.writeGate(provider: .codex, version: version), .paused(.providerWritesOff(.codex)), "\(String(describing: version))")
    }
  }

  // MARK: The team hooks (P3)

  /// ⟲ P3, mutant "team hooks registered below 2.1.302": the two team hooks go to every Claude version at or past
  /// 2.1.302, compared as numbers, and to none below it or one that doesn't read as numbers.
  func testTheTeamHooksGoToEveryVersionFrom2_1_302() {
    XCTAssertEqual(SignalSupport.teamHookMinimumVersion, "2.1.302")
    for version in ["2.1.302", "2.1.302 (Claude Code)", "2.1.303", "2.1.311", "2.1.1000", "v2.1.400", "2.2.0", "2.2", "3.0"] {
      XCTAssertTrue(SignalSupport.takesTeamHooks(version), version)
    }
    for version in [nil, "", "2.1.301", "2.1.30", "2.1.3", "2.1", "2.0.999", "1.9.400", "2.1.311-beta", "2.1.+302", "dev"]
      as [String?]
    {
      XCTAssertFalse(SignalSupport.takesTeamHooks(version), "\(String(describing: version))")
    }
  }

  // MARK: The view reader off the proven list (P3, A1)

  /// The V1o main view with its footer drawn by a version that changed the list: other dots, and no `@` label.
  private func changedFooter(_ screen: PaneScreen) -> PaneScreen {
    PaneScreen(
      rows: screen.rows.map { $0.replacingOccurrences(of: "⏺", with: "●").replacingOccurrences(of: "◯", with: "○") },
      cursorRow: screen.cursorRow, cursorColumn: screen.cursorColumn, isCursorVisible: false, isAlternateScreen: true)
  }

  /// ⟲ P3, mutant "a changed layout reads as main": off the proven list, a session with an agent whose footer reads as
  /// no list — a changed list, or the list gone — is unclear, and holds before the first byte. On a proven layout no
  /// list stays no list (the team ended), byte for byte as before.
  func testOffTheProvenListNoListWithAnAgentIsUnclear() throws {
    let changed = changedFooter(try V1oScreenFixture.screen("A120 a05"))
    let gone = try V1oScreenFixture.screen("G120 g11-ctrlc")
    for screen in [changed, gone] {
      XCTAssertEqual(ClaudeViewReader.read(screen, hasAgents: true, isProvenLayout: false), .unclear)
      XCTAssertEqual(ClaudeViewReader.read(screen, hasAgents: true, isProvenLayout: true), .noList)
      XCTAssertEqual(ClaudeViewReader.read(screen, hasAgents: false, isProvenLayout: false), .noList)
    }
    let held = AgentInputStateMachine.claudeAtPrompt().injectionVerdict(
      for: .message, now: Clock.at(30),
      context: openContext(claudeView: ClaudeViewReader.read(changed, hasAgents: true, isProvenLayout: false)))
    XCTAssertEqual(held.holds, [.claudeScreenUnclear])
  }

  /// ⟲ A1, mutant "the teammate-row element is dropped": off the proven list, `⏺ main` alone under the box, with an
  /// agent alive, is not the whole proven shape — unclear. On a proven layout it reads main, as before.
  func testOffTheProvenListMainAloneIsUnclear() throws {
    let main = try V1oScreenFixture.screen("A120 a05")
    let mainOnly = PaneScreen(
      rows: main.rows.filter { !$0.hasPrefix("  ◯ ") }, cursorRow: main.cursorRow, cursorColumn: main.cursorColumn,
      isCursorVisible: false, isAlternateScreen: true)
    XCTAssertEqual(ClaudeViewReader.agentList(mainOnly.rows[...])?.count, 1)
    XCTAssertEqual(ClaudeViewReader.read(mainOnly, hasAgents: true, isProvenLayout: false), .unclear)
    XCTAssertEqual(ClaudeViewReader.read(mainOnly, hasAgents: true, isProvenLayout: true), .main)
    XCTAssertEqual(ClaudeViewReader.read(main, hasAgents: true, isProvenLayout: false), .main)
  }

  /// A 120-column top rule with `label` at its right end, as the captures draw a labeled one (`────… @v1o-mate ─`).
  static func topRule(label: String) -> String {
    String(repeating: "─", count: 120 - label.count - 3) + " " + label + " ─"
  }

  /// The V1o main view (`A120 a05`, rows 1-based in the fixture) with `row` set to `text`.
  private func mainView(row: Int, _ text: String) throws -> PaneScreen {
    let main = try V1oScreenFixture.screen("A120 a05")
    var rows = main.rows
    rows[row - 1] = text
    return PaneScreen(
      rows: rows, cursorRow: main.cursorRow, cursorColumn: main.cursorColumn, isCursorVisible: false,
      isAlternateScreen: true)
  }

  /// ⟲ review F2, mutants per element: off the proven list, the main view reads main only on its whole recorded shape.
  /// The reviewer's probes each read unclear there — a "Viewing @" row above a plain top rule, the same words in the
  /// mode line, a teammate row whose end is no recorded status, a teammate row with nothing after its name, a second
  /// `main` — and so do `@` and a listed name under the box, a tail on `main`, and a listed teammate's name as the top
  /// rule's label (review-anyver delta LOW-D1); a named session's own name there reads main. On a proven layout each reads as
  /// before, byte for byte. The lead's own flow names teammates with `@` in its main view (V1o, K10): that reads main.
  func testOffTheProvenListTheReviewersProbesAreUnclear() throws {
    let probes = [
      ("Viewing above the box", try mainView(row: 30, "  Viewing @v1o-mate · esc to return")),
      ("viewing in the mode line", try mainView(row: 37, "  viewing @v1o-mate · esc to return")),
      ("@name in the status line", try mainView(row: 36, "  probe-status @v1o-mate")),
      ("no recorded status", try mainView(row: 40, "  ◯ v1o-mate  ▶ SHOWN NOW")),
      ("nothing after the name", try mainView(row: 40, "  ◯ x")),
      ("a second main", try mainView(row: 40, "  ◯ main")),
      ("a second main with a recorded end", try mainView(row: 40, "  ◯ main  lead mate          12s · ↓ 1.0k tokens")),
      ("main with a tail", try mainView(row: 39, "  ⏺ main  lead")),
      ("a listed teammate's name in the top rule", try mainView(row: 33, Self.topRule(label: "v1o-mate"))),
    ]
    XCTAssertEqual(
      ClaudeViewReader.read(try mainView(row: 33, Self.topRule(label: "@v1o-mate")), hasAgents: true, isProvenLayout: false),
      .teammate(name: "v1o-mate"), "the helper's rule reads as the box's top rule")
    for (name, screen) in probes {
      XCTAssertEqual(ClaudeViewReader.inputBox(screen.rows)?.top, 32, "\(name): the box still reads")
      XCTAssertEqual(ClaudeViewReader.read(screen, hasAgents: true, isProvenLayout: false), .unclear, name)
      XCTAssertEqual(
        ClaudeViewReader.read(screen, hasAgents: true, isProvenLayout: true), Self.provenReadingBefore(screen, hasAgents: true),
        name)
    }
    XCTAssertEqual(
      ClaudeViewReader.read(try mainView(row: 12, "⏺ Teammate @v1o-mate finished"), hasAgents: true, isProvenLayout: false),
      .main)
    XCTAssertEqual(
      ClaudeViewReader.read(try mainView(row: 33, Self.topRule(label: "lead-session")), hasAgents: true, isProvenLayout: false),
      .main, "a named session's own name in the top rule")
    for status in ["idle", "0s", "12s · ↓ 67.6k tokens", "1m 0s · ↓ 950 tokens · 1 queued", "4s · ↓ 1.2M tokens"] {
      let row = "  ◯ v1o-mate  v1o mate" + String(repeating: " ", count: 20) + status
      XCTAssertEqual(ClaudeViewReader.read(try mainView(row: 40, row), hasAgents: true, isProvenLayout: false), .main, status)
    }
  }

  /// ⟲ A1: every captured look of a team session that reads main on its proven layout reads main off the proven list
  /// too — an idle lead with working teammates (CT-176's case) never newly reads unclear. The captures' teammate rows:
  /// `◯`/`⏺`, a name, then its description and a ticker, `· 1 queued`, `idle`, `0s`; a sub-agent's
  /// (`general-purpose`); the focused list's `❯ `. Every one is a list row (`ClaudeViewReader.listRow`).
  func testOffTheProvenListEveryCapturedMainLookReadsMain() throws {
    var mainLooks = 0
    for (name, screen) in try V1oScreenFixture.screens() {
      guard ClaudeViewReader.read(screen, hasAgents: true, isProvenLayout: true) == .main else { continue }
      mainLooks += 1
      XCTAssertEqual(ClaudeViewReader.read(screen, hasAgents: true, isProvenLayout: false), .main, name)
    }
    for (name, screen, recorded) in try K10TeamScreens.looks() {
      XCTAssertEqual("\(ClaudeViewReader.read(screen, hasAgents: true, isProvenLayout: true))", recorded, name)
      guard recorded == "main" else { continue }
      mainLooks += 1
      XCTAssertEqual(ClaudeViewReader.read(screen, hasAgents: true, isProvenLayout: false), .main, name)
    }
    XCTAssertGreaterThan(mainLooks, 30)
    for row in try K10TeamScreens.teammateRows() {
      XCTAssertNotNil(ClaudeViewReader.listRow(row), row)
    }
  }

  /// ⟲ A1: on a proven layout the reader is byte for byte today's, on every captured look, with an agent and without.
  func testOnTheProvenListEveryCapturedLookReadsAsBefore() throws {
    var looks: [(String, PaneScreen)] = try V1oScreenFixture.screens().map { ($0.key, $0.value) }
    looks += try V1pScreenFixture.screens().map { ($0.key, $0.value) }
    looks += try K10TeamScreens.looks().map { ($0.name, $0.screen) }
    for (name, screen) in looks {
      for hasAgents in [true, false] {
        XCTAssertEqual(
          ClaudeViewReader.read(screen, hasAgents: hasAgents, isProvenLayout: true),
          Self.provenReadingBefore(screen, hasAgents: hasAgents), "\(name) agents \(hasAgents)")
      }
    }
    XCTAssertGreaterThan(looks.count, 100)
  }

  /// `ClaudeViewReader.read` on a proven layout as main 1a031635 had it.
  private static func provenReadingBefore(_ screen: PaneScreen, hasAgents: Bool) -> ClaudeViewReading {
    guard !screen.isRedrawing else { return .unclear }
    guard screen.isAlternateScreen else { return hasAgents ? .notFullScreen : .noList }
    guard let box = ClaudeViewReader.inputBox(screen.rows) else { return .unclear }
    if let label = ClaudeViewReader.topRuleLabel(screen.rows[box.top]), label.first == "@" {
      return .teammate(name: String(label.dropFirst()))
    }
    guard let list = ClaudeViewReader.agentList(screen.rows[(box.bottom + 1)...]) else { return .unclear }
    guard !list.isEmpty else { return .noList }
    let shown = list.indices.filter { list[$0].isShown }
    guard !list.contains(where: \.isFocused), shown.count == 1, let index = shown.first else { return .unclear }
    if index > 0 { return .teammate(name: list[index].name) }
    return list[index].name == "main" ? .main : .unclear
  }

  // MARK: The pane's own version (A2)

  private func folder() throws -> TempFolder {
    let folder = try TempFolder()
    folders.append(folder)
    try folder.write("signals.jsonl", "")
    return folder
  }

  /// A Claude pane whose launch read `launchVersion` from the `--version` cache; `hasTeamHooks`: the launch's own fact
  /// (nil: what that version would have registered).
  private func pane(_ folder: TempFolder, launchVersion: String? = "2.1.311", hasTeamHooks: Bool? = nil) -> AgentPaneSignals {
    AgentPaneSignals(
      .init(
        agent: testAgent, generation: 1, subscription: .claudePersonal, spoolPath: folder.path("signals.jsonl"),
        launchedAt: Clock.at(0), launchVersion: launchVersion, expectsStatusLine: true, hasTeamHooks: hasTeamHooks))
  }

  private func hook(_ folder: TempFolder, _ event: String, at seconds: TimeInterval, _ fields: [String: Any] = [:]) throws {
    var stdin = fields
    stdin["hook_event_name"] = event
    stdin["session_id"] = "s1"
    stdin["transcript_path"] = folder.path("transcript.jsonl")
    let line = ClaudeHookProjection.line(
      stdin: try JSONSerialization.data(withJSONObject: stdin), event: event, agent: testAgent, generation: 1,
      at: Clock.at(seconds))
    try folder.append("signals.jsonl", String(decoding: line, as: UTF8.self))
  }

  /// A status line from `version`; `tokens` false leaves out `current_usage`.
  private func statusLine(
    _ folder: TempFolder, at seconds: TimeInterval, version: String, used: Double? = 40, window: Int = 200_000,
    tokens: Int? = 80_000
  ) throws {
    var context: [String: Any] = ["context_window_size": window, "used_percentage": used ?? NSNull()]
    if let tokens {
      context["current_usage"] = [
        "input_tokens": tokens, "output_tokens": 5, "cache_creation_input_tokens": 0, "cache_read_input_tokens": 0,
      ]
    }
    let stdin: [String: Any] = ["session_id": "s1", "version": version, "model": ["id": "claude-opus"], "context_window": context]
    let line = StatusLineProjection.line(
      stdin: try JSONSerialization.data(withJSONObject: stdin), agent: testAgent, generation: 1, at: Clock.at(seconds))
    try folder.append("signals.jsonl", String(decoding: line, as: UTF8.self))
  }

  /// One owner turn that ends cleanly at `seconds + 2`: its `Stop`, and the transcript's `turn_duration` that confirms
  /// it (`ClaudeStopConfirmation`). `stop`: the `Stop` hook's fields.
  private func cleanTurn(
    _ folder: TempFolder, at seconds: TimeInterval,
    stop: [String: Any] = ["prompt_id": "p1", "last_assistant_message": "Done.", "background_tasks": [] as [Any]]
  ) throws {
    try hook(folder, "UserPromptSubmit", at: seconds, ["prompt_id": "p1", "prompt": "fix it"])
    try hook(folder, "Stop", at: seconds + 2, stop)
    if !FileManager.default.fileExists(atPath: folder.path("transcript.jsonl")) { try folder.write("transcript.jsonl", "") }
    try folder.append("transcript.jsonl", turnDurationLine(at: Clock.at(seconds + 2.1)))
  }

  /// An agent's own hook line: the session has an agent with a conversation of its own.
  private func agentLine(_ folder: TempFolder, at seconds: TimeInterval) throws {
    try hook(folder, "PreToolUse", at: seconds, ["tool_name": "Bash", "agent_id": "aFAKE0000000000001", "agent_type": "mate"])
  }

  private func drained(_ signals: AgentPaneSignals, at seconds: TimeInterval) -> AgentPaneSignals {
    signals.draining(now: Clock.at(seconds)).signals
  }

  /// ⟲ A2, mutant "stale cache → proven": the view reader's layout key is the version the pane reported. A launch
  /// cache that still says 2.1.308 while 2.1.311 runs never makes the pane read as proven; neither does a pane that
  /// reported none yet.
  func testTheLayoutKeyReadsThePanesOwnVersion() throws {
    let folder = try folder()
    var signals = pane(folder, launchVersion: "2.1.308 (Claude Code)")
    try agentLine(folder, at: 1)
    signals = drained(signals, at: 2)
    XCTAssertTrue(signals.machine.dependents.hasAgentConversations)
    let gone = try V1oScreenFixture.screen("G120 g11-ctrlc")
    XCTAssertEqual(ClaudeViewReader.read(gone, of: signals), .unclear, "no report: unproven, whatever the cache says")
    try statusLine(folder, at: 3, version: "2.1.311")
    signals = drained(signals, at: 4)
    XCTAssertEqual(ClaudeViewReader.read(gone, of: signals), .unclear, "2.1.311 runs: unproven")
    try statusLine(folder, at: 5, version: "2.1.308")
    signals = drained(signals, at: 6)
    XCTAssertEqual(ClaudeViewReader.read(gone, of: signals), .noList, "2.1.308 reported: proven")
  }

  /// A Claude pane's screen with its lead region proven at the bottom at 10 s, and an input at 15 s that may scroll
  /// only on a version whose scroll inputs no probe measured.
  private func region(_ signals: AgentPaneSignals) -> LeadRegionReading? {
    let snapshot = ClaudeLeadRegionWatch.Snapshot(
      sessionID: UUID(uuidString: "00000000-0000-4000-8000-0000000000c1")!, drawnThrough: 30, quietSince: Clock.at(20),
      bottomProvenAt: Clock.at(10), strictScrollInputAt: Clock.at(15))
    let screen = PaneScreen(rows: ["❯"], cursorRow: 0, cursorColumn: 2, isCursorVisible: false, isAlternateScreen: true)
    return ClaudeLeadRegion.reading(on: screen.with(leadRegion: snapshot), of: signals)
  }

  /// ⟲ A2, mutant "stale cache → proven" (the region rule and the scroll key) and P3 KEEP (the region rule off the
  /// proven list): the region rule reads only a pane whose own report names a proven layout; its scroll key is the
  /// same report.
  func testTheRegionRuleAndItsScrollKeyReadThePanesOwnVersion() throws {
    let folder = try folder()
    var signals = pane(folder, launchVersion: "2.1.308")
    XCTAssertNil(region(signals), "no report: the byte rule, whatever the cache says")
    try statusLine(folder, at: 1, version: "2.1.311")
    signals = drained(signals, at: 2)
    XCTAssertNil(region(signals), "2.1.311: no proven layout, the byte rule")
    try statusLine(folder, at: 3, version: "2.1.302")
    signals = drained(signals, at: 4)
    XCTAssertEqual(region(signals)?.isAtBottom, false, "2.1.302 reported: the strict scroll list, though the cache says 2.1.308")
    try statusLine(folder, at: 5, version: "2.1.308")
    signals = drained(signals, at: 6)
    XCTAssertEqual(region(signals)?.isAtBottom, true, "2.1.308 reported: its measured scroll inputs")
  }

  /// ⟲ A2, mutant "the region rule without the team hooks": a pane whose launch registered no team hooks — its
  /// `--version` cache said 2.1.300, stale after an update — gets no region rule even once it reports a proven layout:
  /// the rule leans on the hooks' report hold.
  func testTheRegionRuleNeedsTheTeamHooksItsLaunchRegistered() throws {
    let folder = try folder()
    var signals = pane(folder, launchVersion: "2.1.300 (Claude Code)")
    try statusLine(folder, at: 1, version: "2.1.308")
    signals = drained(signals, at: 2)
    XCTAssertNil(region(signals), "no team hooks at launch: the byte rule")
  }

  /// ⟲ review-anyver LOW-2, mutant "the cache read again": the launch's own team-hook fact decides, whatever the
  /// `--version` cache says now.
  func testTheLaunchsTeamHookFactDecidesNotTheCache() throws {
    for (launchVersion, hasTeamHooks, isRead) in [("2.1.308", false, false), (nil, true, true)] as [(String?, Bool, Bool)] {
      let folder = try folder()
      var signals = pane(folder, launchVersion: launchVersion, hasTeamHooks: hasTeamHooks)
      try statusLine(folder, at: 1, version: "2.1.308")
      signals = drained(signals, at: 2)
      XCTAssertEqual(region(signals) != nil, isRead, "\(String(describing: launchVersion)) \(hasTeamHooks)")
    }
  }

  // MARK: The self-check holds (P5)

  /// A pane on 2.1.311 after a clean turn whose `Stop` lost a field: its self-check failed.
  private func failedPane(_ folder: TempFolder, launchVersion: String? = "2.1.311", reports: Bool = true) throws
    -> AgentPaneSignals
  {
    var signals = pane(folder, launchVersion: launchVersion)
    try hook(folder, "SessionStart", at: 0.5, ["source": "startup"])
    if reports { try statusLine(folder, at: 0.6, version: "2.1.311", used: nil, tokens: nil) }
    try hook(folder, "UserPromptSubmit", at: 1, ["prompt_id": "p1", "prompt": "fix it"])
    try hook(folder, "Stop", at: 3, ["prompt_id": "p1", "background_tasks": [] as [Any]])
    signals = drained(signals, at: 4)
    return signals
  }

  /// ⟲ P5, mutant "a failed self-check still writes": a change the pane's own self-check found holds every write kind
  /// at every check — Deliver Now, the handoff request and Continue too — with its findings as the reason: event and
  /// field names, never a value.
  func testAFailedSelfCheckHoldsEveryWrite() throws {
    let signals = try failedPane(try folder())
    let pause = WritePause.contractChanged(
      .claude, version: "2.1.311", findings: ["Claude's Stop hook data has no last_assistant_message."])
    XCTAssertEqual(signals.selfCheck.result, .failed(["Claude's Stop hook data has no last_assistant_message."]))
    XCTAssertEqual(signals.writeGate(support), .paused(pause))
    XCTAssertEqual(
      pause.text,
      "Automation paused: Claude 2.1.311 changed in a way Corc can't read. Claude's Stop hook data has no "
        + "last_assistant_message.")
    for kind in WriteKind.allCases {
      for checkpoint in [VerdictCheckpoint.beforePaste, .beforeBody, .beforeEnter] {
        let verdict = signals.machine.injectionVerdict(
          for: kind, checkpoint: checkpoint, now: Clock.at(30), context: openContext(gate: signals.writeGate(support)))
        XCTAssertTrue(verdict.holds.contains(.writesPaused(pause)), "\(kind) \(checkpoint)")
      }
    }
    let notice = try XCTUnwrap(PausedVersionNotice(signals.writeGate(support), provider: .claude))
    XCTAssertEqual(notice.text, pause.text)
  }

  /// ⟲ review-anyver F3 (M13): a finding stays for the generation — a `/clear`, a compaction or a resume in the same
  /// pane starts no new self-check, so the pane stays paused (Chase's "Stop until fixed"; a Relaunch is a new one).
  func testAFindingOutlivesAClearACompactionAndAResume() throws {
    let folder = try folder()
    var signals = try failedPane(folder)
    var at: TimeInterval = 5
    for source in ["clear", "compact", "resume"] {
      try hook(folder, "SessionStart", at: at, ["source": source])
      signals = drained(signals, at: at + 1)
      at += 2
      guard case .paused(.contractChanged) = signals.writeGate(support) else {
        return XCTFail("after SessionStart(\(source)): \(signals.writeGate(support))")
      }
    }
  }

  /// ⟲ P5, A2: the pause names only the version the pane itself reported — never the launch's cached one.
  func testThePauseNamesOnlyTheReportedVersion() throws {
    let signals = try failedPane(try folder(), launchVersion: "2.1.308", reports: false)
    XCTAssertEqual(
      signals.writeGate(support),
      .paused(.contractChanged(.claude, version: nil, findings: ["Claude's Stop hook data has no last_assistant_message."])))
    XCTAssertEqual(
      signals.writeGate(support).pauseText,
      "Automation paused: Claude changed in a way Corc can't read. Claude's Stop hook data has no last_assistant_message.")
  }

  /// ⟲ P5: a pending self-check holds nothing — the verdict's own rules still apply; a version CommandOS can't read
  /// and Codex writes off come first.
  func testAPendingSelfCheckHoldsNothing() throws {
    let folder = try folder()
    var signals = pane(folder)
    try hook(folder, "SessionStart", at: 0.5, ["source": "startup"])
    try statusLine(folder, at: 0.6, version: "2.1.311", used: nil, tokens: nil)
    signals = drained(signals, at: 1)
    guard case .pending = signals.selfCheck.result else { return XCTFail("\(signals.selfCheck.result)") }
    XCTAssertEqual(signals.writeGate(support), .allowed)
    XCTAssertNil(PausedVersionNotice(signals.writeGate(support), provider: .claude))

    let unread = try failedPane(try self.folder(), launchVersion: nil, reports: false)
    XCTAssertEqual(unread.writeGate(support), .paused(.versionUnknown(.claude)), "a version it can't read comes first")
  }

  // MARK: Exact readings (P4 (b), scoped)

  /// ⟲ P4, mutants per element: a Claude reading on 2.1.311 is exact only once this pane's self-check saw its `Stop`,
  /// a status line with its window and one with its token counts, and found nothing. Before: CommandOS's estimate,
  /// with the caveat; after a finding: the same, for the generation.
  func testAReadingIsExactOnlyOnceTheSelfCheckSawWhatItRestsOn() throws {
    let folder = try folder()
    var signals = pane(folder)
    try hook(folder, "SessionStart", at: 0.5, ["source": "startup"])
    try statusLine(folder, at: 1, version: "2.1.311", tokens: nil)
    signals = drained(signals, at: 1.5)
    XCTAssertEqual(signals.reading(now: Clock.at(2)).label, .estimated, "no Stop yet")
    XCTAssertEqual(signals.reading(now: Clock.at(2)).caveats, [.signalsUnconfirmed(waitingFor: nil)])

    try cleanTurn(folder, at: 2)
    try statusLine(folder, at: 5, version: "2.1.311", tokens: nil)
    signals = drained(signals, at: 5.5)
    XCTAssertEqual(signals.reading(now: Clock.at(6)).label, .estimated, "no token counts seen yet")
    XCTAssertEqual(
      signals.reading(now: Clock.at(6)).caveats, [.signalsUnconfirmed(waitingFor: "a status-line update with its token counts")],
      "review-anyver LOW-3: after the Stop, what is missing")
    XCTAssertEqual(
      ContextMeterText(reading: signals.reading(now: Clock.at(6)), now: Clock.at(6)).help,
      "Context: about 40% used. Estimate: Corc is waiting for a status-line update with its token counts. "
        + "Source: Claude's status line; 200K window.")

    try statusLine(folder, at: 6, version: "2.1.311")
    signals = drained(signals, at: 6.5)
    let exact = signals.reading(now: Clock.at(7))
    XCTAssertEqual(exact.label, .exact)
    XCTAssertEqual(exact.caveats, [])
    XCTAssertEqual(ContextMeterText(reading: exact, now: Clock.at(7)).chip, "40%")

    try hook(folder, "Notification", at: 7, [:])
    signals = drained(signals, at: 8)
    let changed = signals.reading(now: Clock.at(8))
    XCTAssertEqual(changed.label, .estimated, "a finding")
    XCTAssertEqual(changed.caveats, [.signalsChanged])
  }

  /// The self-check after a `Stop` line (an agent's when `agentID` is set) and a status line with `window`, both
  /// with every field.
  private func check(stopAgent agentID: String?, window: Int) throws -> SignalSelfCheck {
    let reader = SignalSpoolReader(agent: testAgent, generation: 1, subscription: testAccount)
    let agent = agentID.map { #","agent_id":"\#($0)""# } ?? ""
    let stop = ClaudeHookProjection.line(
      stdin: Data(
        (#"{"hook_event_name":"Stop","session_id":"s","transcript_path":"/private/tmp/t.jsonl","prompt_id":"p","#
          + #""last_assistant_message":"x","background_tasks":[]"# + agent + "}").utf8),
      event: "Stop", agent: testAgent, generation: 1, at: Clock.at(1))
    guard case .hook(let hook) = reader.read(line: stop) else { throw Fixture.FixtureError.missing("Stop") }
    let status = StatusLineProjection.line(
      stdin: Data(
        (#"{"version":"2.1.311","context_window":{"context_window_size":\#(window),"used_percentage":4,"#
          + #""current_usage":{"input_tokens":1,"output_tokens":1,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}"#)
          .utf8),
      agent: testAgent, generation: 1, at: Clock.at(2))
    guard case .statusLine(let sample) = reader.read(line: status) else { throw Fixture.FixtureError.missing("status") }
    return SignalSelfCheck(provider: .claude).observing(hook).observing(sample)
  }

  /// ⟲ P4: a teammate's `Stop`, or a status line with no window, proves nothing for an exact reading; the main chain's
  /// `Stop` and a window do.
  func testOnlyTheMainChainsStopAndAWindowCount() throws {
    XCTAssertNil(try check(stopAgent: nil, window: 200_000).exactReadCaveat)
    XCTAssertEqual(
      try check(stopAgent: "aFAKE0000000000001", window: 200_000).exactReadCaveat, .signalsUnconfirmed(waitingFor: nil))
    XCTAssertEqual(
      try check(stopAgent: nil, window: 0).exactReadCaveat,
      .signalsUnconfirmed(waitingFor: "a status-line update with a window"))
  }

  /// ⟲ P4, M10: the reading-based full-context block fires on 2.1.311 once its reading is exact, and never on a pane
  /// whose self-check found a change (its reading is an estimate).
  func testTheFullContextBlockFiresOnAnyVersionOnlyOnAnExactReading() throws {
    let folder = try folder()
    var signals = pane(folder)
    try hook(folder, "SessionStart", at: 0.5, ["source": "startup"])
    try cleanTurn(folder, at: 1)
    signals = drained(signals, at: 3.5)
    try statusLine(folder, at: 4, version: "2.1.311", used: 100, tokens: 200_000)
    signals = drained(signals, at: 5)
    guard case .contextExhausted = signals.machine.state else { return XCTFail("\(signals.machine.state)") }

    let changed = try self.folder()
    var failing = pane(changed)
    try hook(changed, "SessionStart", at: 0.5, ["source": "startup"])
    try cleanTurn(changed, at: 1, stop: ["prompt_id": "p1", "background_tasks": [] as [Any]])
    failing = drained(failing, at: 3.5)
    try statusLine(changed, at: 4, version: "2.1.311", used: 100, tokens: 200_000)
    failing = drained(failing, at: 5)
    XCTAssertEqual(failing.reading(now: Clock.at(5)).caveats, [.signalsChanged])
    XCTAssertEqual(failing.machine.state, .atPrompt(since: Clock.at(3)), "the turn ended cleanly: only the estimate holds the block")
  }

  // MARK: Team hooks a version ignores or refuses (P3)

  /// ⟲ P3: a version that refused CommandOS's `--settings` runs no hook: no first turn end, so no write — every kind
  /// holds `firstTurnPending`, whatever its status line says.
  func testAVersionThatRunsNoHookNeverWrites() throws {
    let folder = try folder()
    var signals = pane(folder)
    try statusLine(folder, at: 1, version: "2.1.399")
    signals = drained(signals, at: 2)
    for kind in WriteKind.allCases {
      let verdict = signals.machine.injectionVerdict(
        for: kind, now: Clock.at(30), context: openContext(gate: signals.writeGate(support)))
      XCTAssertTrue(verdict.holds.contains(.firstTurnPending), "\(kind)")
    }
  }

  /// ⟲ P3: a version that ignored the two team hooks leaves rule 4 to the byte rule — no lead region off the proven
  /// list — so a teammate's ticker holds a message as on 2.1.300.
  func testAVersionThatIgnoresTheTeamHooksHoldsByTheByteRule() throws {
    let folder = try folder()
    var signals = pane(folder)
    try hook(folder, "SessionStart", at: 0.5, ["source": "startup"])
    try cleanTurn(folder, at: 1)
    try statusLine(folder, at: 4, version: "2.1.399")
    try agentLine(folder, at: 5)
    signals = drained(signals, at: 6)
    XCTAssertNil(region(signals))
    let ticking = TerminalModeTracker.readyForPaste(lastOutput: 4).feeding(Data("1s · ↓ 2.0k tokens".utf8), at: Clock.at(29.8))
    let verdict = signals.machine.injectionVerdict(
      for: .message, now: Clock.at(30),
      context: VerdictContext(
        writeGate: signals.writeGate(support), terminal: ticking, isRotationHold: false, isInputLocked: false,
        arbiter: .granted, claudeView: .main, leadRegion: region(signals)))
    XCTAssertTrue(verdict.holds.contains(.recentOutput), "\(verdict.holds)")
  }

  // MARK: A cut hook line keeps what it lacked (review-anyver LOW-4)

  /// A `UserPromptSubmit` with no `prompt_id`, a prompt that carries 32 markers, and `noise` bytes of control
  /// characters (six bytes each once escaped) in its session id: the helper's own spool line.
  private func cutPromptLine(noise: Int) throws -> Data {
    let markers = (0..<32).map { String(format: "%016x", 0x1a2b_3c4d_5e6f_0000 + $0) }.joined(separator: " ")
    let stdin: [String: Any] = [
      "hook_event_name": "UserPromptSubmit", "session_id": String(repeating: "\u{01}", count: noise),
      "transcript_path": "/private/tmp/t.jsonl", "prompt": "Corc message " + markers,
      "permission_mode": String(repeating: "\u{01}", count: 256), "source": String(repeating: "\u{01}", count: 256),
    ]
    return ClaudeHookProjection.line(
      stdin: try JSONSerialization.data(withJSONObject: stdin), event: "UserPromptSubmit", agent: testAgent, generation: 1,
      at: Clock.at(1))
  }

  /// ⟲ review-anyver LOW-4, mutants per trim: a hook line cut to fit the spool's cap keeps the fields its event lacked —
  /// at the last trim (markers dropped) and in the bare line — so the self-check still sees the change.
  func testACutHookLineKeepsWhatItLacked() throws {
    let reader = SignalSpoolReader(agent: testAgent, generation: 1, subscription: testAccount)
    var lastTrim: Data?
    for noise in stride(from: 0, through: 256, by: 2) {
      let line = try cutPromptLine(noise: noise)
      let text = String(decoding: line, as: UTF8.self)
      if text.contains(#""trimmed":true"#), !text.contains("prompt_markers"), text.contains("session_id") {
        lastTrim = line
        break
      }
    }
    let bare = ClaudeHookProjection.line(
      stdin: try JSONSerialization.data(
        withJSONObject: [
          "hook_event_name": "Stop", "transcript_path": "/private/tmp/t.jsonl", "background_tasks": [] as [Any],
        ].merging(
          ["session_id", "prompt_id", "error", "reason", "trigger", "source", "tool_name", "permission_mode", "notification_type"]
            .map { ($0, String(repeating: "\u{01}", count: 256)) }
        ) { first, _ in first }),
      event: "Stop", agent: testAgent, generation: 1, at: Clock.at(1))
    XCTAssertFalse(String(decoding: bare, as: UTF8.self).contains("session_id"), "the bare line")
    let cases = [("the last trim", try XCTUnwrap(lastTrim, "no noise size reached the last trim"), "prompt_id"), ("bare", bare, "last_assistant_message")]
    for (name, line, field) in cases {
      guard case .hook(let hook) = reader.read(line: line) else { return XCTFail("\(name): no hook line") }
      XCTAssertEqual(hook.missingFields, [field], name)
      guard case .failed = SignalSelfCheck(provider: .claude).observing(hook).result else { return XCTFail(name) }
    }
  }

  // MARK: No committed live capture fails the self-check (P5)

  /// The hook events CommandOS registers (`AutomationLaunchArguments.claudeHookEvents` and `claudeTeamHookEvents`,
  /// OrchestrationCore): only these reach a spool.
  static let registeredEvents: Set<String> = [
    "SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PermissionRequest", "Notification", "PreCompact",
    "PostCompact", "Stop", "StopFailure", "SessionEnd", "TeammateIdle", "SubagentStop",
  ]

  /// Every committed live hook capture: C0 (2.1.293), V1h (2.1.295), V1l/V1m/V1n and V1k (2.1.296), V1k (2.1.300,
  /// 2.1.302, 2.1.303, 2.1.308, 2.1.310, the team runs of 2.1.303, 2.1.308 and 2.1.310), V1o (2.1.302 team).
  static let hookCaptures = [
    "fixture:claude/hook-stdin.jsonl", "fixture:claude/v1h-hook-stdin-2.1.295.jsonl",
    "fixture:claude/v1l-hook-stdin-2.1.296.jsonl", "fixture:claude/v1m-hook-stdin-2.1.296.jsonl",
    "fixture:claude/v1n-hook-stdin-2.1.296.jsonl", "fixture:claude/v1o-hook-stdin-2.1.302-team.jsonl",
    "docs/evidence/v1k-claude-2-1-296/hook-stdin-2.1.296.jsonl", "docs/evidence/v1k-claude-2-1-300/hook-stdin-2.1.300.jsonl",
    "docs/evidence/v1k-claude-2-1-302/hook-stdin-2.1.302.jsonl", "docs/evidence/v1k-claude-2-1-303/hook-stdin-2.1.303.jsonl",
    "docs/evidence/v1k-claude-2-1-303/team-hook-stdin-2.1.303.jsonl",
    "docs/evidence/v1k-claude-2-1-308/hook-stdin-2.1.308.jsonl",
    "docs/evidence/v1k-claude-2-1-308/team-hook-stdin-2.1.308.jsonl",
    "docs/evidence/v1k-claude-2-1-310/hook-stdin-2.1.310.jsonl",
    "docs/evidence/v1k-claude-2-1-310/team-hook-stdin-2.1.310.jsonl",
    "docs/evidence/v1o-claude-team-footer/hook-stdin-2.1.302-team.jsonl",
  ]

  /// ⟲ P5, M12: every committed live capture, through the helper's own projections and the app's reader, leaves the
  /// self-check unfailed: every registered hook of every capture, C0's status lines and raw transcripts. The later
  /// versions' status lines and transcripts are committed as summaries only; their re-checks recorded what the same
  /// projections read (`testTheRecheckedVersionsRecordedNoMissingField`).
  func testNoCommittedLiveCaptureFailsTheSelfCheck() throws {
    let reader = SignalSpoolReader(agent: testAgent, generation: 1, subscription: testAccount)
    var replayed = 0
    for capture in Self.hookCaptures {
      var check = SignalSelfCheck(provider: .claude)
      for raw in try CaptureFile.lines(capture) {
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: raw) as? [String: Any], capture)
        guard let stdin = object["stdin"] as? [String: Any] else { continue }
        let event = (stdin["hook_event_name"] ?? object["event"] ?? object["_hook"]) as? String ?? ""
        guard Self.registeredEvents.contains(event) else { continue }
        let line = ClaudeHookProjection.line(
          stdin: try JSONSerialization.data(withJSONObject: stdin), event: event, agent: testAgent, generation: 1,
          at: Clock.at(1))
        guard case .hook(let hook) = reader.read(line: line) else { return XCTFail("\(capture): \(event) is no hook line") }
        check = check.observing(hook)
        replayed += 1
      }
      if case .failed(let findings) = check.result { XCTFail("\(capture): \(findings)") }
    }
    XCTAssertGreaterThan(replayed, 250)

    var check = SignalSelfCheck(provider: .claude)
    for raw in try Fixture.lines("claude/statusline-stdin.jsonl") {
      guard case .statusLine(let sample) = reader.read(
        line: StatusLineProjection.line(stdin: raw, agent: testAgent, generation: 1, at: Clock.at(2)))
      else { return XCTFail("no status line") }
      check = check.observing(sample)
    }
    for path in ["claude/transcript-one-turn-sigterm.jsonl", "claude/compaction-and-turn-end.jsonl", "claude/api-error-record-auth-failed.jsonl"] {
      for raw in try Fixture.lines(path) { check = check.observing(ClaudeTranscriptParser.parse(line: raw)) }
    }
    if case .failed(let findings) = check.result { XCTFail("C0 status lines and transcripts: \(findings)") }
  }

  /// P5: each V1k re-check ran every live hook line and status line of its version through the same projections and
  /// recorded none with a missing field (2.1.300, 2.1.302, 2.1.303: `real-code-readings.json`; 2.1.308:
  /// `statusline-2.1.308.json`, its hooks replayed above).
  func testTheRecheckedVersionsRecordedNoMissingField() throws {
    for version in ["300", "302", "303"] {
      let readings = try CaptureFile.object("docs/evidence/v1k-claude-2-1-\(version)/real-code-readings.json")
      XCTAssertEqual(readings["hook_lines_with_missing_fields"] as? Int, 0, version)
      XCTAssertEqual(readings["status_samples_with_missing_fields"] as? Int, 0, version)
      XCTAssertGreaterThan(readings["status_samples_read"] as? Int ?? 0, 50, version)
    }
    let statusLines = try CaptureFile.object("docs/evidence/v1k-claude-2-1-308/statusline-2.1.308.json")
    let projected = try XCTUnwrap(statusLines["real_projection_all_runs"] as? [String: Any])
    XCTAssertEqual(projected["with_missing_fields"] as? Int, 0)
    XCTAssertEqual(projected["unreadable"] as? Int, 0)
    XCTAssertGreaterThan(projected["samples"] as? Int ?? 0, 100)
  }
}

extension WriteGate {
  /// The pause's words; nil when writes are allowed.
  var pauseText: String? {
    guard case .paused(let pause) = self else { return nil }
    return pause.text
  }
}

/// A committed capture: `fixture:<path>` in the test bundle, or a path from the repository's root (docs/evidence).
enum CaptureFile {
  static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

  static func data(_ name: String, file: StaticString = #filePath, line: UInt = #line) throws -> Data {
    if name.hasPrefix("fixture:") { return try Fixture.data(String(name.dropFirst(8)), file: file, line: line) }
    return try Data(contentsOf: root.appendingPathComponent(name))
  }

  static func lines(_ name: String) throws -> [Data] {
    try data(name).split(separator: UInt8(ascii: "\n")).map { Data($0) }.filter { !$0.isEmpty }
  }

  static func object(_ name: String, file: StaticString = #filePath, line: UInt = #line) throws -> [String: Any] {
    try XCTUnwrap(try JSONSerialization.jsonObject(with: data(name)) as? [String: Any], name, file: file, line: line)
  }
}

/// The V1k K10 team screens of 2.1.303, 2.1.308 and 2.1.310 (`docs/evidence/v1k-claude-2-1-3{03,08,10}/team-screens.txt`): each
/// header names its run and moment and the reading the re-check's code made (`view=main`); rows are `NN|text`.
enum K10TeamScreens {
  static let paths = [
    "docs/evidence/v1k-claude-2-1-303/team-screens.txt", "docs/evidence/v1k-claude-2-1-308/team-screens.txt",
    "docs/evidence/v1k-claude-2-1-310/team-screens.txt",
  ]

  static func looks() throws -> [(name: String, screen: PaneScreen, recorded: String)] {
    var looks: [(String, PaneScreen, String)] = []
    for path in paths {
      let text = String(decoding: try CaptureFile.data(path), as: UTF8.self)
      for block in text.components(separatedBy: "\n===== ").dropFirst() {
        let lines = block.components(separatedBy: "\n")
        let header = lines[0].split(separator: " ").map(String.init)
        let view = try XCTUnwrap(header.first { $0.hasPrefix("view=") }, lines[0]).dropFirst(5)
        var numbered: [Int: String] = [:]
        for line in lines.dropFirst() {
          guard let bar = line.firstIndex(of: "|"), let number = Int(line[..<bar]) else { continue }
          numbered[number] = String(line[line.index(after: bar)...])
        }
        let count = numbered.keys.max() ?? 0
        let rows = (0..<count).map { numbered[$0 + 1] ?? "" }
        let screen = PaneScreen(rows: rows, cursorRow: 0, cursorColumn: 0, isCursorVisible: false, isAlternateScreen: true)
        looks.append(("\(path.split(separator: "/")[2]) \(header[0]) \(header[1])", screen, Self.reading(String(view))))
      }
    }
    return looks
  }

  /// The header's reading in `ClaudeViewReading`'s own spelling.
  private static func reading(_ view: String) -> String {
    guard view.hasPrefix("teammate(") else { return view }
    return "teammate(name: \"\(view.dropFirst(9).dropLast())\")"
  }

  /// Every agent-list row the K10 and V1o captures drew under a box: `◯`/`⏺` rows, focused or not.
  static func teammateRows() throws -> [String] {
    var texts = try paths.map { String(decoding: try CaptureFile.data($0), as: UTF8.self) }
    texts += try V1oScreenFixture.paths.map { String(decoding: try Fixture.data($0), as: UTF8.self) }
    return texts.flatMap { $0.components(separatedBy: "\n") }.compactMap { line -> String? in
      guard let bar = line.firstIndex(of: "|"), Int(line[..<bar]) != nil else { return nil }
      let row = String(line[line.index(after: bar)...])
      return ClaudeViewReader.startsAsAListRow(row) ? row : nil
    }
  }
}
