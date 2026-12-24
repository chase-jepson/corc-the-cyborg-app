import Foundation
import XCTest
@testable import AgentSignalsCore

/// Live miss 2, 2026-11-03: a narrow pane that had a sub-agent held for the session, because a V1 sub-agent's box reads like main's. A cut row may read as main again only with positive
/// proof that every sub-agent the session had is V2: such a thread takes no direct input and always shows `Viewing sub-agent` (0.164 `can_accept_direct_input`,
/// `thread_blocks_direct_input`, `set_parent_owned_thread`; every frame around each switch replayed on the stand-in, `rows/m3-sub-transitions.py`). This is the rule that stops an Enter
/// into a sub-agent's view, so unknown and V1 hold as before.
final class CodexNarrowAfterSubAgentTests: XCTestCase {
  private var folders: [TempFolder] = []

  override func tearDown() {
    folders.forEach { $0.remove() }
    folders = []
    super.tearDown()
  }

  private static let child = "00000000-0000-4000-8000-00000000c9a4"
  private static let other = "00000000-0000-4000-8000-00000000c9b5"
  private static let mainID = "00000000-0000-4000-8000-00000000c9a0"
  private static let stamp = "2026-11-03T21:10:46.000Z"

  private static func line(_ type: String, _ payload: [String: Any]) throws -> Data {
    try JSONSerialization.data(withJSONObject: ["timestamp": stamp, "type": type, "payload": payload], options: [.sortedKeys])
  }

  private static func spawn(namespace: String?, call: String = "call_1") throws -> Data {
    var payload: [String: Any] = ["type": "function_call", "name": "spawn_agent", "call_id": call]
    if let namespace { payload["namespace"] = namespace }
    return try line("response_item", payload)
  }

  private static func item(_ item: [String: Any]) throws -> Data {
    try line("event_msg", ["type": "item_completed", "item": item])
  }

  private static func started(_ thread: String = child) throws -> Data {
    try item(["type": "SubAgentActivity", "id": "call_1", "kind": "started", "agent_thread_id": thread])
  }

  /// The child's first record, as 0.164 writes it (stand-in capture): `"multi_agent_version":"v2"`, `"source":{"subagent":{"thread_spawn":{…}}}`.
  private static func meta(id: String = child, version: Any = "v2", source: Any = ["subagent": ["thread_spawn": ["parent_thread_id": mainID, "depth": 1, "agent_path": "/root/m3_sub"]]]) throws -> Data {
    try line("session_meta", ["id": id, "cli_version": "0.164.0", "multi_agent_version": version, "source": source])
  }

  private func ledger(_ lines: [Data]) -> CodexSubAgentLedger {
    lines.reduce(CodexSubAgentLedger()) { ledger, line in
      let parsed = CodexRolloutRecordParser.parse(line: line)
      return parsed.record == .subAgentThread ? ledger.noting(parsed.subAgentLife, at: parsed.at) : ledger
    }
  }

  /// `lines` as the sub-agent's own file, read through the tail, under a real sessions layout.
  private func ownFile(_ lines: [Data], thread: String = child) throws -> CodexSubAgentFileRead {
    let folder = try TempFolder()
    folders.append(folder)
    let day = "sessions/" + CodexSubAgentFilesTail.days(around: Clock.at(1000))[0]
    try FileManager.default.createDirectory(atPath: folder.path(day), withIntermediateDirectories: true)
    let body = lines.map { String(decoding: $0, as: UTF8.self) + "\n" }.joined()
    try folder.write("\(day)/rollout-2026-11-03T10-00-01-\(thread).jsonl", body)
    var tail = CodexSubAgentFilesTail()
    let read = tail.look(
      at: [CodexSubAgentRef(id: thread, firstAt: Clock.at(1000))], rollout: folder.path("\(day)/rollout-2026-11-03T10-00-00-\(Self.mainID).jsonl"), open: CodexThreadFiles.openOnDisk,
      list: CodexThreadFiles.listOnDisk, now: Clock.at(1000)
    ).reads[thread]
    return try XCTUnwrap(read)
  }

  private func isV2(_ main: [Data], _ files: [String: CodexSubAgentFileRead]) -> Bool {
    ledger(main).isEverySubAgentV2(files: files)
  }

  // MARK: The proof

  /// ⟲ Its own file says V2 and thread-spawned, and every record says V2: proven. Its own file unread, gone or still empty: not.
  func testEachSubAgentsOwnFileProvesIt() throws {
    let main = [try Self.spawn(namespace: "collaboration"), try Self.started()]
    XCTAssertTrue(isV2(main, [Self.child: try ownFile([try Self.meta()])]))
    XCTAssertFalse(isV2(main, [:]), "not read")
    XCTAssertFalse(isV2(main, [Self.child: .missing]))
    XCTAssertFalse(isV2(main, [Self.child: .read(CodexSubAgentTurns())]), "no meta read")
  }

  /// ⟲ What makes Codex refuse direct input: both facts, on this thread's own meta. V1's, none, no thread spawn, or a fork's copy naming its parent: no proof.
  func testOnlyItsOwnMetaOfAV2SpawnCounts() throws {
    let main = [try Self.spawn(namespace: "collaboration"), try Self.started()]
    let cases: [(String, Data)] = [
      ("v1", try Self.meta(version: "v1")),
      ("no version", try Self.meta(version: NSNull())),
      ("not spawned by a thread", try Self.meta(source: "cli")),
      ("a parent's copy", try Self.meta(id: Self.mainID)),
    ]
    for (name, line) in cases {
      XCTAssertFalse(isV2(main, [Self.child: try ownFile([line])]), name)
    }
  }

  /// ⟲ Mutant "an unknown spawn counts as V2": a spawn in another namespace or none, a kind no capture holds, an item with no thread, a spawn with no thread yet.
  func testAnUnknownRecordIsNotV2() throws {
    let proven = [Self.child: try ownFile([try Self.meta()])]
    let started = try Self.started()
    XCTAssertFalse(isV2([try Self.spawn(namespace: nil), started], proven), "no namespace")
    XCTAssertFalse(isV2([try Self.spawn(namespace: "other"), started], proven), "another namespace")
    XCTAssertFalse(isV2([started, try Self.item(["type": "SubAgentActivity", "id": "x", "kind": "paused", "agent_thread_id": Self.child])], proven), "a new kind")
    XCTAssertFalse(isV2([started, try Self.item(["type": "SubAgentActivity", "id": "x", "kind": "started"])], proven), "no thread")
    XCTAssertFalse(isV2([try Self.spawn(namespace: "collaboration", call: "call_2")], [:]), "a spawn with no thread: a view Corc can't name")
    XCTAssertFalse(CodexSubAgentLedger.unreadable.isEverySubAgentV2(files: [:]))
    let sendOnly = try Self.line("response_item", ["type": "function_call", "namespace": "collaboration", "name": "send_message", "call_id": "call_3"])
    XCTAssertFalse(isV2([sendOnly], [:]), "no thread named at all")
  }

  /// ⟲ Mutant "a V1 sub-agent counts": V1's records, from the capture, hold. A session can't mix past the ledger: one V1 record among V2's holds for good, from any launch, in any order.
  func testAV1RecordHoldsForGood() throws {
    let v1 = try Fixture.lines("codex/cx9-subagent-rollout.jsonl").compactMap { raw -> Data? in
      let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: raw) as? [String: Any])
      guard object["cx9"] as? String == "v1" else { return nil }
      return try JSONSerialization.data(withJSONObject: try XCTUnwrap(object["line"]), options: [.sortedKeys])
    }
    let spawned = "00000000-0000-4000-8000-00000000c9ac"
    let everyFile = [Self.child: try ownFile([try Self.meta()]), spawned: try ownFile([try Self.meta(id: spawned)], thread: spawned)]
    XCTAssertFalse(isV2(v1, everyFile), "even with a V2 meta")
    let v2 = [try Self.spawn(namespace: "collaboration", call: "call_2"), try Self.started()]
    XCTAssertFalse(isV2(v2 + v1, everyFile))
    XCTAssertFalse(isV2(v1 + v2, everyFile))
    XCTAssertFalse(ledger(v2).merged(with: ledger(v1)).isEverySubAgentV2(files: everyFile))
    let spawnOnly = try Self.spawn(namespace: "multi_agent_v1")
    XCTAssertFalse(isV2([spawnOnly], [:]), "V1's call alone, as a legacy history leaves it")
  }

  /// ⟲ A grandchild: the child's file names it, and it must prove itself too. A V1 record in a child's file holds, and so does its call alone.
  func testANestedSubAgentMustProveItself() throws {
    let main = [try Self.spawn(namespace: "collaboration"), try Self.started()]
    var watch = CodexThreadWatch(launchedAt: Clock.at(0)).following("/private/tmp/rollout.jsonl")
    watch = watch.withHistory(ofFollow: watch.follow, subAgents: ledger(main))
    var tail = CodexSubAgentFilesTail()
    let folder = try TempFolder()
    folders.append(folder)
    let day = "sessions/" + CodexSubAgentFilesTail.days(around: Clock.at(1000))[0]
    try FileManager.default.createDirectory(atPath: folder.path(day), withIntermediateDirectories: true)
    let rollout = folder.path("\(day)/rollout-2026-11-03T10-00-00-\(Self.mainID).jsonl")
    func write(_ thread: String, _ lines: [Data]) throws {
      try folder.write("\(day)/rollout-2026-11-03T10-00-01-\(thread).jsonl", lines.map { String(decoding: $0, as: UTF8.self) + "\n" }.joined())
    }
    func look(_ times: Int = 1) {
      for _ in 0..<times {
        let report = tail.look(at: watch.subAgentThreads, rollout: rollout, open: CodexThreadFiles.openOnDisk, list: CodexThreadFiles.listOnDisk, now: Clock.at(1000))
        watch = watch.withSubAgentFiles(report, at: Clock.at(5000))
      }
    }
    try write(Self.child, [try Self.meta()])
    look()
    XCTAssertTrue(watch.isEverySubAgentV2)
    try write(Self.child, [try Self.meta(), try Self.started(Self.other)])
    look()
    XCTAssertFalse(watch.isEverySubAgentV2, "the grandchild is unread")
    try write(Self.other, [try Self.meta(id: Self.other)])
    look(2)
    XCTAssertTrue(watch.isEverySubAgentV2)
    try write(Self.child, [try Self.meta(), try Self.started(Self.other), try Self.spawn(namespace: "multi_agent_v1", call: "call_9")])
    look()
    XCTAssertFalse(watch.isEverySubAgentV2, "V1's call in a child's file")
  }

  /// ⟲ The watch: a scan still running can't say; typing off forgets what was read, so it holds.
  func testTheWatchFailsClosed() throws {
    let main = ledger([try Self.spawn(namespace: "collaboration"), try Self.started()])
    let watch = CodexThreadWatch(launchedAt: Clock.at(0)).following("/private/tmp/rollout.jsonl")
    let report = CodexSubAgentFilesReport(reads: [Self.child: try ownFile([try Self.meta()])], nested: CodexSubAgentLedger())
    XCTAssertFalse(watch.withSubAgentFiles(report, at: Clock.at(9)).isEverySubAgentV2, "history pending")
    let scanned = watch.withHistory(ofFollow: watch.follow, subAgents: main).withSubAgentFiles(report, at: Clock.at(9))
    XCTAssertTrue(scanned.isEverySubAgentV2)
    XCTAssertFalse(scanned.forgettingSubAgentFiles().isEverySubAgentV2)
  }

  // MARK: The frames

  private func frame(_ name: String) throws -> PaneScreen {
    try CodexScreenFixture.screen(name, in: CodexNarrowPaneTests.path)
  }

  private func read(_ screen: PaneScreen, proven: Bool, own: Bool = false) -> CodexScreenReading {
    CodexScreenReader.read(screen, hasHadSubAgent: true, threadName: CodexNarrowPaneTests.long, ownWriteStart: own ? "CommandOS" : nil, isEverySubAgentV2: proven)
  }

  /// ⟲ The live run's shape, real frames: main at each captured narrow width, cut, its sub-agent ended. Proven: main. Not proven: it holds, as before.
  func testACutMainRowReadsAsMainOnlyWithTheProof() throws {
    for name in ["long-main-labeled-idle-40", "long-main-labeled-idle-65"] {
      let shown = try frame(name)
      XCTAssertEqual(read(shown, proven: true), .mainConversation, name)
      XCTAssertEqual(read(shown, proven: false), .cannotTell(.statusLineCut), name)
      XCTAssertTrue(CodexScreenReader.showsIdleMainBox(shown, hasHadSubAgent: true, threadName: CodexNarrowPaneTests.long, isEverySubAgentV2: true), name)
      XCTAssertFalse(CodexScreenReader.showsIdleMainBox(shown, hasHadSubAgent: true, threadName: CodexNarrowPaneTests.long), name)
    }
  }

  /// ⟲ The proof changes nothing else: a V2 sub-agent's view at every captured width stays a sub-agent's, and a `/side` at every width never reads as main.
  func testTheProofNeverPassesAnotherView() throws {
    for name in ["sub-v2-120", "sub-v2-40", "sub-v2-60", "sub-v2-65", "sub-v2-70", "sub-v2-80", "sub-v2-100", "sub-v2-idle-120", "sub-v2-idle-40", "sub-v2-idle-65"] {
      guard case .subAgent = read(try frame(name), proven: true) else { return XCTFail(name) }
    }
    for width in CodexNarrowPaneTests.widths {
      XCTAssertNotEqual(read(try frame("side-\(width)"), proven: true), .mainConversation, "\(width)")
    }
  }

  /// ⟲ Why the proof must hold: a V1 sub-agent's view, cut as Codex cuts it, has main's box. So V1's records must never prove V2: it holds at every narrow width.
  func testAV1ViewAtANarrowWidthHolds() throws {
    let base = try XCTUnwrap(try CodexScreenFixture.screens(in: "codex/cx9-subagent-screens.txt")["v1-subagent-idle"])
    let cut = base.replacing([base.rows.count - 2: "  GPT-5.5 medium · /private/tmp/corc-cx/m3t/repo · Investigate w…"])
    let name = "Investigate why the checkout flow dr"
    XCTAssertEqual(CodexScreenReader.read(cut, hasHadSubAgent: true, threadName: name), .cannotTell(.statusLineCut))
    XCTAssertEqual(CodexScreenReader.read(cut, hasHadSubAgent: true, threadName: name, isEverySubAgentV2: true), .mainConversation, "only the ledger tells them apart")
  }

  // MARK: The pane

  /// A pane on real files, whose rollout has one spawn in `namespace`, whose sub-agent's own file says V2, and that shows `shown`.
  private func narrowPane(namespace: String, shows shown: PaneScreen) throws -> MonitorInjectionPane {
    let folder = try TempFolder()
    folders.append(folder)
    try folder.write("signals.jsonl", "")
    let day = "sessions/" + CodexSubAgentFilesTail.days(around: Clock.at(1000))[0]
    try FileManager.default.createDirectory(atPath: folder.path(day), withIntermediateDirectories: true)
    let name = "\(day)/rollout-2026-11-03T10-00-00-\(Self.mainID).jsonl"
    let lines = [try Self.spawn(namespace: namespace), try Self.started()]
    try folder.write(name, lines.map { String(decoding: $0, as: UTF8.self) + "\n" }.joined())
    try folder.write("session_index.jsonl", "{\"id\":\"\(Self.mainID)\",\"thread_name\":\"\(CodexNarrowPaneTests.long)\"}\n")
    try folder.write("\(day)/rollout-2026-11-03T10-00-01-\(Self.child).jsonl", String(decoding: try Self.meta(), as: UTF8.self) + "\n")
    let spool = folder.path("signals.jsonl")
    let terminal = FakeTerminal(spoolPath: spool)
    let monitor = AgentPaneMonitor(
      paneID: UUID(),
      configuration: .init(
        agent: testAgent, generation: 1, subscription: .codexPersonal, spoolPath: spool, launchedAt: Clock.at(0), launchVersion: "0.164.0", expectsStatusLine: false),
      source: terminal, spool: SharedSpool(path: spool, rolledPath: folder.path("signals.1.jsonl"), capBytes: 8 * 1024 * 1024), holds: PaneAutomationHolds(),
      clock: { Clock.at(5000) })
    monitor.followCLIFile(folder.path(name))
    monitor.waitForCodexThreadReads()
    return MonitorInjectionPane(monitor: monitor, writer: terminal, support: { SignalSupport() }, arbiter: { .granted }, screen: { shown })
  }

  /// ⟲ The whole path on real files: a pane's own drain holds a cut row until the sub-agent's own file proves it V2, then reads main. With V1's call in the rollout it holds. Mutant: the pane doesn't pass the proof on.
  func testThePanesDrainStandsOnTheProof() async throws {
    let shown = try frame("long-main-labeled-idle-65")
    for (spawn, expected) in [("collaboration", CodexScreenReading.mainConversation), ("multi_agent_v1", .cannotTell(.statusLineCut))] {
      let pane = try narrowPane(namespace: spawn, shows: shown)
      let drained = await pane.drain()
      XCTAssertEqual(drained.context.codexScreen, expected, spawn)
      XCTAssertEqual(drained.context.claudeBox?.box, expected == .mainConversation ? .empty : .notSeen, spawn)
    }
  }

  /// ⟲ The last look before Enter stands on it too, or a proven pane's message would stop short of its Enter. Without the proof, no Enter. Mutant: the last look doesn't pass the proof on.
  func testTheLastLookStandsOnTheProof() async throws {
    let idle = try frame("long-main-labeled-idle-65")
    let typed = idle.replacing([idle.cursorRow: "› CommandOS message for the session"])
    let paste = PromptInjection.pasteStart + Data("CommandOS message for the session".utf8) + PromptInjection.pasteEnd
    let proven = try narrowPane(namespace: "collaboration", shows: typed)
    _ = await proven.drain()
    try await proven.write(paste)
    let isWritten = try await proven.writeEnter(Data([0x0D]), decidedAt: Clock.at(5000))
    XCTAssertTrue(isWritten)

    let unproven = try narrowPane(namespace: "multi_agent_v1", shows: typed)
    _ = await unproven.drain()
    try await unproven.write(paste)
    do {
      _ = try await unproven.writeEnter(Data([0x0D]), decidedAt: Clock.at(5000))
      XCTFail("an Enter with no proof")
    } catch is EnterHeldBack {}
  }
}
