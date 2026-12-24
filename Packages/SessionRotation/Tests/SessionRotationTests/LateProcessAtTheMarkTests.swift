import AgentStateCore
import Foundation
import XCTest
@testable import SessionRotation

/// The mark stops only what ran when its run typed the handoff request (headed-89 U6, 2026-11-05). An on-screen run at the mark stopped the owner's own Claude Stop hook, which its looks found
/// later. What the CLI starts for itself, a Stop hook among them, is no background process at all now (lane-mark6 item 1, `CLIHelperWaitTests`). What this file's runs find late is the agent's
/// own work: a job its handoff turn started, before that turn's end. It is waited for, up to `lateWaitLimit` for the whole run, and never stopped. If it still runs then, the run goes back to its
/// banner, and the next run at the mark finds it from its start. Git still holds, and below the mark nothing changes.
final class LateProcessAtTheMarkTests: XCTestCase {
  /// The CLI's own pid, which every direct child names as its parent.
  private let root: Int32 = 92_000
  /// Claude's Bash tool runs `sleep 900` in the background under its own zsh.
  private var shell: ProtectedOperation { ProtectedOperation(kind: .process, name: "zsh", pid: 92_734, parent: root) }
  private var sleep: ProtectedOperation { ProtectedOperation(kind: .process, name: "sleep", pid: 92_741, parent: 92_734) }
  /// A late job: one the handoff turn starts, in U6's shape (`node`, which runs a nested `claude`, which starts a server, `node` again). Born inside that turn, it is the agent's work.
  private var lateJob: [ProtectedOperation] {
    [
      ProtectedOperation(kind: .process, name: "node", pid: 93_001, parent: root),
      ProtectedOperation(kind: .process, name: "claude.exe", pid: 93_002, parent: 93_001),
      ProtectedOperation(kind: .process, name: "node", pid: 93_003, parent: 93_002),
    ]
  }

  /// One run at the mark over `scans`, each answered in order; the clock moves on through each wait between looks, or each wait at the look for git.
  private func runAtTheMark(
    _ fixture: RotationFixture, protected: [ProtectedOperation], scans: [[ProtectedOperation]], waits: Int = 0, waitsForGit: Int = 0
  ) async -> RotationStatus? {
    await fixture.control.queueBackgroundScans(scans)
    async let advances = fixture.clock.advanceEachWait(by: ProtectedOperation.heldAfter, times: waits)
    async let gitAdvances = fixture.clock.advanceEachWait(by: RotationCoordinator.gitLookPoll, times: waitsForGit)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, protected: protected))
    let ended = await fixture.runEnd()
    let made = await advances
    let madeForGit = await gitAdvances
    XCTAssertEqual(made, waits, "waits between looks")
    XCTAssertEqual(madeForGit, waitsForGit, "waits at the look for git")
    return ended
  }

  // MARK: The U6 timeline

  /// ⟲ Mutant "a late process stops too" (the code before this fix). The run began with zsh and sleep. The late job (node → claude → node) started in the handoff turn, so the kickoff's look
  /// finds it: the run waits for it, before the launch, and goes on once it has ended. Retire then stops zsh and sleep with the old session, and nothing else: the late job was gone by then, and
  /// nothing ever named it. The kickoff and the owner's line name only what the run began with.
  func testTheU6TimelineWaitsForTheHookAndStopsOnlyWhatRanBefore() async throws {
    let fixture = try await RotationFixture.make()
    let began = [shell, sleep]
    let withHook = began + lateJob
    // The kickoff's look: the late job runs at three looks 2 s apart, then it has ended. Then the two looks at the switch, then the look for git.
    let ended = await runAtTheMark(fixture, protected: began, scans: [withHook, withHook, withHook, began, began, began, began], waits: 3)

    XCTAssertEqual(ended?.phase, .rotated, "\(String(describing: ended?.wait))")
    XCTAssertNil(ended?.lastRollback)
    let entries = await fixture.log.entries
    XCTAssertEqual(entries.filter { $0 == "scan#1" }.count, 7, "\(entries)")
    let launch = try XCTUnwrap(entries.firstIndex(of: "launch#2"), "\(entries)")
    XCTAssertEqual(entries[..<launch].filter { $0 == "scan#1" }.count, 4, "launched while the late job still ran: \(entries)")
    let end = try XCTUnwrap(entries.firstIndex(of: "end#1"), "\(entries)")
    XCTAssertEqual(entries[..<end].filter { $0 == "scan#1" }.count, 7, "ended the old session before the last look: \(entries)")

    // One job: Claude's Bash tool ran sleep under its zsh, so the words name sleep alone (the item after U6). Retire still stops both.
    let kickoff = try await unwrap(await fixture.launcher.lastKickoff)
    XCTAssertTrue(kickoff.contains("background process was still running: sleep."), kickoff)
    XCTAssertFalse(kickoff.contains("node"), kickoff)
    XCTAssertFalse(kickoff.contains("claude.exe"), kickoff)
    XCTAssertEqual(ended?.stoppedNote, "Rotated at 95%. Corc stopped sleep.")
    await expectEqual(await fixture.launcher.requests.count, 1)
    await expectEqual(await fixture.coordinator.guards.goalRollbacks, 0)
  }

  /// ⟲ Mutants "a late process stops too", "the wait has no end", "the wait is per look". The late job outlives the run's one wait: 60 s after the first look that held it, the run goes back to
  /// its banner, which names it. Nothing launched, nothing ended, and the owner's line claims nothing. The next run at the mark began with the late job still running, so it stops it then: it is the
  /// agent's work, as a hook never is.
  func testALateJobThatOutlivesTheWaitSendsTheRunBackAndTheNextRunStopsIt() async throws {
    let fixture = try await RotationFixture.make()
    let began = [shell, sleep]
    let withHook = began + lateJob
    // The first look sees it; the next holds it and starts the wait; the look at its end sends the run back.
    let waits = Int(RotationCoordinator.lateWaitLimit / ProtectedOperation.heldAfter) + 1
    let rolled = await runAtTheMark(fixture, protected: began, scans: Array(repeating: withHook, count: waits + 1), waits: waits)

    XCTAssertEqual(rolled?.wait, .backgroundProcesses(lateJob))
    await expectEqual(await fixture.coordinator.lastRollback, .backgroundProcessesStarted(lateJob))
    XCTAssertNil(rolled?.stoppedNote)
    await expectEqual(await fixture.log.contains("end#1"), false, "stopped a process that started late")
    await expectEqual(await fixture.launcher.requests.count, 0, "launched a fresh session while the late job ran")
    await expectEqual(await fixture.log.count(prefix: "scan#"), waits + 1)

    // The next run at the mark begins with the late job running: it is that run's to stop.
    let next = await runAtTheMark(fixture, protected: withHook, scans: [withHook, withHook, withHook, withHook])
    XCTAssertEqual(next?.phase, .rotated, "\(String(describing: next?.wait))")
    await expectTrue(await fixture.log.contains("end#1"))
    // lane-mark16 (headed-mark7 R4, item 5's counts): the late job's two node processes read "node (2)".
    XCTAssertEqual(next?.stoppedNote, "Rotated at 95%. Corc stopped sleep, node (2), claude.exe.")
  }

  /// ⟲ Mutant "each look gets its own minute": the run waits 60 s in all. A late process held at the kickoff's look for most of it, and another at the switch, share the one wait: the second
  /// sends the run back when it runs out, not 60 s after its own first look.
  func testTheRunWaitsOneMinuteInAll() async throws {
    let fixture = try await RotationFixture.make()
    let build = ProtectedOperation(kind: .process, name: "npm", pid: 4_242, parent: root)
    let first = ProtectedOperation(kind: .process, name: "node", pid: 5_001, parent: root)
    let second = ProtectedOperation(kind: .process, name: "python3", pid: 5_002, parent: root)
    // The kickoff's look: `first` is seen, then held for 50 s of the 60 (25 waits of 2 s), then it has ended.
    let heldAtKickoff = Int(RotationCoordinator.lateWaitLimit / ProtectedOperation.heldAfter) - 5
    let kickoffLooks = Array(repeating: [build, first], count: heldAtKickoff + 1) + [[build]]
    // At the switch: the first look sees npm alone. The second sees `second`, and the next holds it until the run's wait runs out, 10 s on: 5 waits.
    let atSwitch = [[build], [build, second]] + Array(repeating: [build, second], count: 5)
    let rolled = await runAtTheMark(fixture, protected: [build], scans: kickoffLooks + atSwitch, waits: heldAtKickoff + 1 + 5)

    XCTAssertEqual(rolled?.wait, .backgroundProcesses([second]), "\(String(describing: rolled))")
    await expectEqual(await fixture.coordinator.lastRollback, .backgroundProcessesStarted([second]))
    await expectEqual(await fixture.log.contains("end#1"), false)
    await expectEqual(await fixture.log.contains("journal:cutoverWon"), false)
  }

  // MARK: What a process the run began with starts

  /// ⟲ Mutant "a job's child is late": a build the run began with starts its compiler at every look. That is the build's own work: it passes with it and isn't named, so a build at the mark never
  /// sends the run back. Git it starts still holds.
  func testWhatAProcessTheRunBeganWithStartsPassesWithIt() async throws {
    let build = ProtectedOperation(kind: .process, name: "npm", pid: 4_242, parent: root)
    let compiler = ProtectedOperation(kind: .process, name: "swift-frontend", pid: 5_100, parent: 5_050)
    let driver = ProtectedOperation(kind: .process, name: "swift-build", pid: 5_050, parent: 4_242)
    let running = [build, driver, compiler]
    let fixture = try await RotationFixture.make()
    let ended = await runAtTheMark(fixture, protected: [build], scans: [running, running, running, running])
    XCTAssertEqual(ended?.phase, .rotated, "\(String(describing: ended?.wait))")
    XCTAssertEqual(ended?.stoppedNote, "Rotated at 95%. Corc stopped npm.")
    let kickoff = try await unwrap(await fixture.launcher.lastKickoff)
    XCTAssertTrue(kickoff.contains("background process was still running: npm."), kickoff)

    let withGit = try await RotationFixture.make()
    let git = ProtectedOperation(kind: .process, name: "git", pid: 5_200, parent: 4_242)
    let held = await runAtTheMark(withGit, protected: [build], scans: [[build, git], [build, git]], waits: 1)
    XCTAssertEqual(held?.wait, .backgroundProcesses([git]))
    await expectEqual(await withGit.log.contains("end#1"), false)
  }

  // MARK: The look for git

  /// ⟲ Mutant "the look for git sees only git". A late process first found at the very last look, the look for git, is waited for there too, and the run switches only once it has ended. The
  /// looks it follows come again after that wait, as after a wait for git.
  func testALateProcessAtTheLookForGitIsWaitedFor() async throws {
    let fixture = try await RotationFixture.make()
    let build = ProtectedOperation(kind: .process, name: "npm", pid: 4_242, parent: root)
    let late = ProtectedOperation(kind: .process, name: "node", pid: 6_001, parent: root)
    // The kickoff's look and the two at the switch see npm. The look for git sees node twice, then npm alone.
    let ended = await runAtTheMark(fixture, protected: [build], scans: [[build], [build], [build], [build, late], [build, late], [build]], waitsForGit: 2)
    XCTAssertEqual(ended?.phase, .rotated, "\(String(describing: ended?.wait))")
    XCTAssertEqual(ended?.stoppedNote, "Rotated at 95%. Corc stopped npm.")
    let entries = await fixture.log.entries
    let end = try XCTUnwrap(entries.firstIndex(of: "end#1"), "\(entries)")
    XCTAssertEqual(entries[..<end].filter { $0 == "scan#1" }.count, 6, "ended the old session while it ran: \(entries)")
    await expectEqual(await fixture.control.dependentLookCount, 3, "the looks come again after the wait")
  }
}
