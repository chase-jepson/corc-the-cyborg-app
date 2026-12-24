import AgentStateCore
import Foundation
import XCTest

@testable import AgentBridgeCore

/// Caller identity from the socket peer (plan §3.9, A12, I3, S5 #4), on a fake process table.
final class PeerVerifierTests: XCTestCase {
  // Pane A: root 100 → claude 110 → mcp helper 120. Pane B: root 200 → claude 210 → helper 220.
  private let table = FakeProcessTable([
    (100, 1, 1_000), (110, 100, 1_100), (120, 110, 1_200),
    (200, 1, 2_000), (210, 200, 2_100), (220, 210, 2_200),
  ])
  private let directory = FakeDirectory([
    TestAgents.a: AgentProcessIdentity(pid: 100, startMicroseconds: 1_000),
    TestAgents.b: AgentProcessIdentity(pid: 200, startMicroseconds: 2_000),
  ])
  private let connectedAt: UInt64 = 5_000

  private var verifier: PeerVerifier { PeerVerifier(directory: directory, processes: table) }

  /// ⟲ A helper in A's tree speaks for A.
  func testAHelperInTheClaimedTreeIsVerified() async {
    let verdict = await verifier.verify(peer: 120, connectedAt: connectedAt, claimed: TestAgents.a)
    XCTAssertEqual(verdict, .verified)
    let root = await verifier.verify(peer: 100, connectedAt: connectedAt, claimed: TestAgents.a)
    XCTAssertEqual(root, .verified, "the pane root itself")
  }

  /// ⟲ I3: a helper in A's tree claiming B is refused, and so is the reverse.
  func testAHelperClaimingAnotherAgentIsRefused() async {
    let aAsB = await verifier.verify(peer: 120, connectedAt: connectedAt, claimed: TestAgents.b)
    XCTAssertEqual(aAsB, .notInTree)
    let bAsA = await verifier.verify(peer: 220, connectedAt: connectedAt, claimed: TestAgents.a)
    XCTAssertEqual(bAsA, .notInTree)
  }

  /// ⟲ A generation this CommandOS has no live pane for — ended, another process's, or never — is
  /// refused before any walk (A14).
  func testAGenerationWithNoPaneHereIsRefused() async {
    let verdict = await verifier.verify(peer: 120, connectedAt: connectedAt, claimed: TestAgents.aNext)
    XCTAssertEqual(verdict, .notThisCommandOSsSession)
  }

  /// ⟲ A reused pid breaks the chain: a peer newer than its connection, or a parent newer than its
  /// child, proves nothing.
  func testAReusedPidIsRefused() async {
    let newPeer = FakeProcessTable([(100, 1, 1_000), (130, 100, 9_000)])
    let late = await PeerVerifier(directory: directory, processes: newPeer).verify(peer: 130, connectedAt: connectedAt, claimed: TestAgents.a)
    XCTAssertEqual(late, .pidReused)

    // The pane root's pid now names a newer process than the helper below it.
    let reusedRoot = FakeProcessTable([(100, 1, 1_300), (110, 100, 1_100), (120, 110, 1_200)])
    let verdict = await PeerVerifier(
      directory: FakeDirectory([TestAgents.a: AgentProcessIdentity(pid: 100, startMicroseconds: 1_300)]),
      processes: reusedRoot
    ).verify(peer: 120, connectedAt: connectedAt, claimed: TestAgents.a)
    XCTAssertEqual(verdict, .pidReused)
  }

  /// A pane root whose start time differs (the pane ended, its pid reused) never matches.
  func testARootWithAnotherStartTimeNeverMatches() async {
    let verdict = await PeerVerifier(
      directory: FakeDirectory([TestAgents.a: AgentProcessIdentity(pid: 100, startMicroseconds: 999)]), processes: table
    ).verify(peer: 120, connectedAt: connectedAt, claimed: TestAgents.a)
    XCTAssertEqual(verdict, .notInTree)
  }

  func testAGoneOrUnknownPeerIsRefused() async {
    let gone = await verifier.verify(peer: 999, connectedAt: connectedAt, claimed: TestAgents.a)
    XCTAssertEqual(gone, .processGone)
    let looping = FakeProcessTable([(300, 300, 1_000)])
    let loop = await PeerVerifier(directory: directory, processes: looping).verify(peer: 300, connectedAt: connectedAt, claimed: TestAgents.a)
    XCTAssertEqual(loop, .notInTree)
  }

  /// The live table reads this process and its parent.
  func testTheLiveTableReadsThisProcess() throws {
    let record = try XCTUnwrap(LiveProcessTable().record(of: getpid()))
    XCTAssertEqual(record.identity.pid, getpid())
    XCTAssertEqual(record.parentPID, getppid())
    XCTAssertLessThanOrEqual(record.identity.startMicroseconds, BridgeServer.nowMicroseconds())
    XCTAssertNil(LiveProcessTable().record(of: -1))
  }
}

/// A process table from `(pid, parent, start)` rows.
struct FakeProcessTable: ProcessTable {
  let rows: [Int32: ProcessRecord]

  init(_ rows: [(Int32, Int32, UInt64)]) {
    self.rows = Dictionary(uniqueKeysWithValues: rows.map { pid, parent, start in
      (pid, ProcessRecord(identity: AgentProcessIdentity(pid: pid, startMicroseconds: start), parentPID: parent))
    })
  }

  func record(of pid: Int32) -> ProcessRecord? { rows[pid] }
}

/// Pane roots by agent generation.
struct FakeDirectory: AgentProcessDirectory {
  let roots: [AgentRef: AgentProcessIdentity]

  init(_ roots: [AgentRef: AgentProcessIdentity]) {
    self.roots = roots
  }

  func paneRoot(of agent: AgentRef) async -> AgentProcessIdentity? { roots[agent] }
}
