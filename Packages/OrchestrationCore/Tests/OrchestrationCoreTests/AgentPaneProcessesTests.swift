import AgentBridgeCore
import AgentStateCore
import CommandOSShell
import Darwin
import Foundation
@testable import OrchestrationCore
import SessionPaneCore
import XCTest

/// core-three A8, A12, A14, I19 and S3's identity rule, on fake CLIs in real PTY panes: the bridge's
/// peer check finds a pane's MCP-like grandchild under exactly its own generation, and a pane retires
/// by signal only, its whole tracked tree with it.
final class AgentPaneProcessesTests: XCTestCase {
  private var panes: FakeCLIPanes!
  private let agent = AgentID()

  override func setUpWithError() throws {
    panes = try FakeCLIPanes()
  }

  override func tearDown() {
    panes.close()
  }

  private func ref(_ generation: UInt64) -> AgentRef {
    AgentRef(agentID: agent, generation: Generation(rawValue: generation)!)
  }

  private func identity(_ process: ProcessStartIdentity) -> AgentProcessIdentity {
    AgentProcessIdentity(pid: process.pid, startMicroseconds: process.startMicroseconds)
  }

  private var nowMicroseconds: UInt64 {
    UInt64(Date().timeIntervalSince1970 * 1_000_000) + 1_000_000
  }

  func testRolloutDiscoveryRequiresTheTrackedPaneGenerationAndLaunchStart() throws {
    let processes = AgentPaneProcesses(refreshInterval: nil)
    let pane = UUID()
    let root = identity(try XCTUnwrap(ProcessStartIdentity.read(pid: getpid())))
    XCTAssertTrue(processes.track(paneID: pane, agent: ref(1), root: root))
    XCTAssertTrue(processes.isRootRunning(ofPane: pane, agent: ref(1), root: root))
    XCTAssertFalse(processes.isRootRunning(ofPane: pane, agent: ref(2), root: root))
    XCTAssertFalse(processes.isRootRunning(ofPane: pane, agent: ref(1), root:
      AgentProcessIdentity(pid: root.pid, startMicroseconds: root.startMicroseconds + 1)))
    processes.forget(pane)
    XCTAssertFalse(processes.isRootRunning(ofPane: pane, agent: ref(1), root: root))
  }

  /// The live process table, with this test process as the top of every tree: its parent reads as
  /// launchd (pid 1). A walk that passes the panes' roots then ends here, whatever started the test
  /// run. Above this process, a run from Terminal.app meets the root-owned `login`, which
  /// `proc_pidinfo` refuses (EPERM), so the walk said `processGone` instead of `notInTree`.
  private struct TableEndingAtThisTest: AgentBridgeCore.ProcessTable {
    func record(of pid: Int32) -> AgentBridgeCore.ProcessRecord? {
      guard let record = AgentBridgeCore.LiveProcessTable().record(of: pid) else { return nil }
      guard pid == getpid() else { return record }
      return AgentBridgeCore.ProcessRecord(identity: record.identity, parentPID: 1)
    }
  }

  /// A child of the pane root that starts its own child (as a CLI starts an MCP stdio server) and
  /// writes that grandchild's pid to `$ARGV[0]/<name>`.
  private func grandchildScript(_ name: String) -> String {
    #"""
    my $c = fork;
    if ($c == 0) {
      my $g = fork;
      if ($g == 0) { sleep 30; exit 0 }
      open(my $f, ">", "$ARGV[0]/\#(name).tmp"); print $f $g; close $f; rename("$ARGV[0]/\#(name).tmp", "$ARGV[0]/\#(name)");
      sleep 30; exit 0;
    }
    ready(); sleep 30;
    """#
  }

  private func pid(named name: String) throws -> Int32 {
    let file = panes.scratch.appendingPathComponent(name).path
    XCTAssertTrue(FakeCLIPanes.waitUntil { FileManager.default.fileExists(atPath: file) }, "\(name) never started")
    return try XCTUnwrap(Int32((try? String(contentsOfFile: file, encoding: .utf8)) ?? ""))
  }

  /// ⟲ A12: a grandchild of generation 2's pane root (an MCP server's place) is verified for
  /// generation 2 only. Generation 1 — the same agent's other pane, still running — does not own it,
  /// and a generation this CommandOS runs no pane for is not its session.
  func testAGrandchildOfThePaneRootIsVerifiedForItsOwnGenerationOnly() async throws {
    let processes = AgentPaneProcesses(refreshInterval: nil)
    let predecessor = try panes.launch(#"ready(); sleep 30;"#)
    let successor = try panes.launch(grandchildScript("mcp"))
    XCTAssertTrue(processes.track(paneID: predecessor.id, agent: ref(1), root: identity(try panes.root(of: predecessor))))
    XCTAssertTrue(processes.track(paneID: successor.id, agent: ref(2), root: identity(try panes.root(of: successor))))
    let mcp = try pid(named: "mcp")
    let verifier = PeerVerifier(directory: Directory(processes: processes), processes: TableEndingAtThisTest())

    let own = await verifier.verify(peer: mcp, connectedAt: nowMicroseconds, claimed: ref(2))
    let other = await verifier.verify(peer: mcp, connectedAt: nowMicroseconds, claimed: ref(1))
    let unknown = await verifier.verify(peer: mcp, connectedAt: nowMicroseconds, claimed: ref(3))

    XCTAssertEqual(own, .verified)
    XCTAssertEqual(other, .notInTree)
    XCTAssertEqual(unknown, .notThisCommandOSsSession)
  }

  /// ⟲ S3: a process another generation already holds is never recorded for this one, so it is never
  /// reported as this generation's root (nor ended as its process).
  func testAProcessAnotherGenerationHoldsIsNeverReportedAsThisOnes() throws {
    let processes = AgentPaneProcesses(refreshInterval: nil)
    let pane = try panes.launch(#"ready(); sleep 30;"#)
    let root = identity(try panes.root(of: pane))
    XCTAssertTrue(processes.track(paneID: pane.id, agent: ref(1), root: root))

    let claimed = processes.track(paneID: UUID(), agent: ref(2), root: root)

    XCTAssertFalse(claimed)
    XCTAssertNil(processes.root(of: ref(2)))
    XCTAssertEqual(processes.root(of: ref(1)), root)
    XCTAssertEqual(processes.paneID(of: ref(1)), pane.id, "retiring generation 1 finds its own pane")
    XCTAssertNil(processes.paneID(of: ref(2)), "and generation 2 none: its claim was refused")
  }

  /// ⟲ Two panes that claim one generation make neither its root: which tree speaks for it is unknown
  /// (review-i1c M20).
  func testTwoPanesForOneGenerationGiveItNoRoot() throws {
    let processes = AgentPaneProcesses(refreshInterval: nil)
    let first = try panes.launch(#"ready(); sleep 30;"#)
    let second = try panes.launch(#"ready(); sleep 30;"#)
    XCTAssertTrue(processes.track(paneID: first.id, agent: ref(1), root: identity(try panes.root(of: first))))
    XCTAssertTrue(processes.track(paneID: second.id, agent: ref(1), root: identity(try panes.root(of: second))))

    XCTAssertNil(processes.root(of: ref(1)))
  }

  /// ⟲ An ended generation has no pane root: its pid may be reused, and it may not speak any more.
  func testAnEndedGenerationHasNoRoot() throws {
    let processes = AgentPaneProcesses(refreshInterval: nil)
    let pane = try panes.launch(#"ready(); select(undef, undef, undef, 0.2); exit 0;"#)
    XCTAssertTrue(processes.track(paneID: pane.id, agent: ref(1), root: identity(try panes.root(of: pane))))

    XCTAssertTrue(FakeCLIPanes.waitUntil { pane.activity.snapshot().exit != nil }, "the fake CLI never exited")

    XCTAssertNil(processes.root(of: ref(1)))
  }

  /// ⟲ A8, I19: retiring a pane started from the Swift concurrency pool (whose threads block SIGTERM —
  /// the child must not inherit that) sends SIGTERM first: the CLI's handler runs. Nothing is typed: the
  /// CLI reads no byte. Its MCP-like grandchild left the group and lost its parent before the
  /// retirement; the tracked tree still ends it.
  func testRetiringAPaneEndsItsTrackedTreeBySignalOnly() async throws {
    let processes = AgentPaneProcesses(grace: 3, refreshInterval: nil)
    let script = #"""
      my $t = POSIX::Termios->new; $t->getattr(0); $t->setlflag($t->getlflag & ~(ICANON | ECHO)); $t->setattr(0, TCSANOW);
      $SIG{TERM} = sub { open(my $f, ">", "$ARGV[0]/terminated"); close $f; exit 0 };
      my $m = fork;
      if ($m == 0) {
        my $g = fork;
        if ($g == 0) { POSIX::setsid(); $SIG{TERM} = 'IGNORE'; sleep 30; exit 0 }
        open(my $f, ">", "$ARGV[0]/mcp.tmp"); print $f $g; close $f; rename("$ARGV[0]/mcp.tmp", "$ARGV[0]/mcp");
        for (1..500) { last if -e "$ARGV[0]/go"; select(undef, undef, undef, 0.01) }
        exit 0;
      }
      open(my $log, ">", "$ARGV[0]/input"); select((select($log), $| = 1)[0]);
      ready();
      while (1) { my $n = sysread(STDIN, my $c, 1); last unless $n; print $log $c }
      sleep 30;
      """#
    let launcher = panes!
    let pane = try await Task.detached { try launcher.launch(script) }.value
    XCTAssertTrue(processes.track(paneID: pane.id, agent: ref(1), root: identity(try panes.root(of: pane))))
    let mcp = try pid(named: "mcp")
    defer { kill(mcp, SIGKILL) }
    processes.refreshAll()
    FileManager.default.createFile(atPath: panes.scratch.appendingPathComponent("go").path, contents: nil)
    XCTAssertTrue(FakeCLIPanes.waitUntil { ProcessStartIdentity.read(pid: mcp, parent: 1) != nil }, "never orphaned")

    let isGone = await processes.end(pane.id)

    XCTAssertTrue(isGone)
    XCTAssertTrue(FileManager.default.fileExists(atPath: panes.scratch.appendingPathComponent("terminated").path), "no SIGTERM")
    XCTAssertEqual(try String(contentsOf: panes.scratch.appendingPathComponent("input"), encoding: .utf8), "", "retire typed")
    XCTAssertTrue(FakeCLIPanes.waitUntil { kill(mcp, 0) == -1 && errno == ESRCH }, "the tracked grandchild survived")
    XCTAssertTrue(FakeCLIPanes.waitUntil { pane.activity.snapshot().exit != nil }, "the pane never saw its exit")
  }

  /// ⟲ One retirement per pane: a second call while the first runs waits for it, so the CLI hears one
  /// SIGTERM, not two.
  func testTwoRetirementsOfOnePaneSendOneSIGTERM() async throws {
    let processes = AgentPaneProcesses(grace: 0.6, refreshInterval: nil)
    let pane = try panes.launch(
      #"$SIG{TERM} = sub { open(my $f, ">>", "$ARGV[0]/terms"); print $f "TERM\n"; close $f }; ready(); while (1) { sleep 1 }"#)
    XCTAssertTrue(processes.track(paneID: pane.id, agent: ref(1), root: identity(try panes.root(of: pane))))

    async let first = processes.end(pane.id)
    // Well inside the first one's grace, after its SIGTERM.
    try await Task.sleep(for: .milliseconds(200))
    async let second = processes.end(pane.id)
    let results = await [first, second]

    XCTAssertEqual(results, [true, true])
    XCTAssertEqual(try String(contentsOf: panes.scratch.appendingPathComponent("terms"), encoding: .utf8), "TERM\n")
  }

  /// ⟲ I8: launch recovery ends a survivor by its saved identity; a saved identity whose pid now has
  /// another start time names no process of ours — nothing is signalled, and it counts as gone.
  func testRecoveryEndsASurvivorOnlyByItsSavedIdentity() async throws {
    let processes = AgentPaneProcesses(grace: 0.5, refreshInterval: nil)
    let survivor = try panes.launch(#"ready(); sleep 30;"#)
    let stranger = try panes.launch(#"ready(); sleep 30;"#)
    let strangerRoot = try panes.root(of: stranger)
    let stale = AgentProcessIdentity(pid: strangerRoot.pid, startMicroseconds: strangerRoot.startMicroseconds - 1)

    let staleIsGone = await processes.end(process: stale)
    let survivorIsGone = await processes.end(process: identity(try panes.root(of: survivor)))

    XCTAssertTrue(staleIsGone, "a reused pid is not our process")
    XCTAssertTrue(survivorIsGone)
    XCTAssertTrue(FakeCLIPanes.waitUntil { survivor.activity.snapshot().exit != nil }, "the survivor still runs")
    XCTAssertNil(stranger.activity.snapshot().exit, "the stranger was signalled")
  }
}

/// The App's conformer in miniature: the panes this test owns, by exact generation.
private struct Directory: AgentProcessDirectory {
  let processes: AgentPaneProcesses

  func paneRoot(of agent: AgentRef) async -> AgentProcessIdentity? {
    processes.root(of: agent)
  }
}
