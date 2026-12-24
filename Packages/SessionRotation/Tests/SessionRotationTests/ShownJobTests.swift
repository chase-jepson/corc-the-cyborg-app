import AgentStateCore
import Foundation
import XCTest
@testable import SessionRotation

/// headed-89 U6: "Waiting for 2 background processes: zsh, sleep." was one job: Claude's Bash tool runs each command under the user's own shell. A shell whose only live child is the job shows
/// and counts as the job. A shell with no live child, or more than one, shows as itself. Words and counts only: what Rotate Anyway or the mark stops doesn't change.
final class ShownJobTests: XCTestCase {
  private let shell = ProtectedOperation(kind: .process, name: "zsh", pid: 92_734, parent: 92_000)
  private let sleep = ProtectedOperation(kind: .process, name: "sleep", pid: 92_741, parent: 92_734)

  /// ⟲ Mutant "the shell shows": the wait, the pause, the rollback, the kickoff and the owner's line all name the job alone, and count one.
  func testAShellWhoseOnlyChildIsTheJobShowsAsTheJob() {
    let job = [shell, sleep]
    XCTAssertEqual(ProtectedOperation.shown(job), [sleep])
    XCTAssertEqual(RotationWait.backgroundProcesses(job).description, "Waiting for 1 background process.")
    XCTAssertEqual(
      RotationWait.processesKeepStarting(job).description,
      "Background processes keep starting during the handoff (sleep), so rotation is paused. Click Try Again when they are done.")
    XCTAssertEqual(RotationRollback.backgroundProcessesStarted(job).description, "background processes started during the handoff: sleep")
    XCTAssertEqual(RotationTemplates.processNames(job), ["sleep"])
    let kickoff = RotationTemplates.kickoff(
      handoff: "Goal", readinessNonce: "AB00000000000001", unconfirmed: [], handoffFile: nil, stoppedProcesses: RotationTemplates.processNames(job))
    XCTAssertTrue(kickoff.contains("background process was still running: sleep."), kickoff)
  }

  /// ⟲ Mutants "every shell hides", "a shell with two children hides". A shell with no live child is the job itself, and one that runs two shows beside them. A shell under a shell gives way too.
  func testOtherShellsShowAsThemselves() {
    let alone = ProtectedOperation(kind: .process, name: "bash", pid: 5_000, parent: 92_000)
    XCTAssertEqual(ProtectedOperation.shown([alone]), [alone])
    let node = ProtectedOperation(kind: .process, name: "node", pid: 92_742, parent: 92_734)
    XCTAssertEqual(ProtectedOperation.shown([shell, sleep, node]), [shell, sleep, node])
    XCTAssertEqual(RotationWait.backgroundProcesses([shell, sleep, node]).description, "Waiting for 3 background processes.")
    let outer = ProtectedOperation(kind: .process, name: "bash", pid: 92_700, parent: 92_000)
    let inner = ProtectedOperation(kind: .process, name: "zsh", pid: 92_734, parent: 92_700)
    XCTAssertEqual(ProtectedOperation.shown([outer, inner, sleep]), [sleep])
    let unknown = ProtectedOperation(kind: .process, name: "zsh", pid: 92_734)
    XCTAssertEqual(ProtectedOperation.shown([unknown, ProtectedOperation(kind: .process, name: "sleep", pid: 92_741)]).map(\.name), ["zsh", "sleep"], "no parent read")
    let node2 = ProtectedOperation(kind: .process, name: "node", pid: 7_001, parent: 92_000)
    let child = ProtectedOperation(kind: .process, name: "esbuild", pid: 7_002, parent: 7_001)
    XCTAssertEqual(ProtectedOperation.shown([node2, child]), [node2, child], "only a shell gives way")
  }

  /// ⟲ Mutant "the pass follows the words": Rotate Anyway on the banner that says "sleep" still passes the shell with it, by both pids.
  func testRotateAnywayStillPassesTheShell() async throws {
    let fixture = try await RotationFixture.make()
    let waiting = await fixture.coordinator.observe(fixture.observation(fraction: 0.85, protected: [shell, sleep]))
    XCTAssertEqual(waiting.wait, .backgroundProcesses([shell, sleep]))
    await fixture.coordinator.command(.rotateAnyway)
    await expectEqual(await fixture.coordinator.episode.overriddenProcesses, [shell.identity, sleep.identity])
  }
}
