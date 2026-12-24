import CommandOSShell
import Darwin
import XCTest

@testable import PlaybookRunner

/// `PB2bScratch.endGroup` SIGKILLs a whole process group from a tearDown, so it may end only a group
/// a fake CLI led. Never group 0 (`killpg(0, _)` is the caller's own group) or 1, never this test
/// runner's group, never the group of a pid that names another process now, and never a group the CLI
/// did not lead. The refusal tests hand in a lister that finds a member in any group and a kill that
/// only records: a broken guard shows as a recorded kill, and nothing real is signalled.
final class PB2bScratchEndGroupTests: XCTestCase {
  /// `/bin/sleep 30` processes this test started; tearDown kills and reaps each.
  private var sleepers: [pid_t] = []

  override func tearDown() {
    for pid in sleepers {
      kill(pid, SIGKILL)
      var status: Int32 = 0
      while waitpid(pid, &status, 0) == -1, errno == EINTR {}
    }
  }

  /// ⟲ A member a reaped CLI left in its group is ended.
  func testTheGroupAReapedCLILeftIsEnded() throws {
    let cliPID = try spawnSleeper(intoGroup: 0)
    let cli = try XCTUnwrap(ProcessStartIdentity.read(pid: cliPID))
    let member = try spawnSleeper(intoGroup: cliPID)
    kill(cliPID, SIGKILL)
    var status: Int32 = 0
    XCTAssertEqual(waitpid(cliPID, &status, 0), cliPID, "the CLI was not reaped — the test is void")
    sleepers.removeAll { $0 == cliPID }

    XCTAssertTrue(PB2bScratch.endGroup(of: cli, seconds: 2))
    XCTAssertTrue(PB2bScratch.waitUntilGone(member, seconds: 2), "the member the CLI left outlived endGroup")
  }

  /// ⟲ Group 0 is the caller's own, and 1 is launchd's.
  func testGroupZeroOrOneIsNeverSignalled() {
    for pid: Int32 in [0, 1] {
      let cli = ProcessStartIdentity(pid: pid, processGroupID: pid, startMicroseconds: 0)
      XCTAssertEqual(groupsKilled(endingGroupOf: cli), [], "group \(pid)")
    }
  }

  /// ⟲ This test runner's own group, even read as a CLI that led it.
  func testThisRunnersGroupIsNeverSignalled() {
    let group = getpgrp()
    let leader = ProcessStartIdentity(
      pid: group, processGroupID: group,
      startMicroseconds: ProcessStartIdentity.read(pid: group)?.startMicroseconds ?? 0)

    XCTAssertEqual(groupsKilled(endingGroupOf: leader), [])
  }

  /// ⟲ A pid that names another process now (another start time): its group is that process's.
  func testTheGroupOfAPIDThatNamesAnotherProcessIsNeverSignalled() throws {
    let pid = try spawnSleeper(intoGroup: 0)
    let now = try XCTUnwrap(ProcessStartIdentity.read(pid: pid))
    let earlier = ProcessStartIdentity(pid: pid, processGroupID: pid, startMicroseconds: now.startMicroseconds - 1)

    XCTAssertEqual(groupsKilled(endingGroupOf: earlier), [])
  }

  /// ⟲ A CLI recorded as a member of another process's group did not create the group its pid names.
  func testAGroupTheCLIDidNotLeadIsNeverSignalled() throws {
    let pid = try spawnSleeper(intoGroup: 0)
    let otherLeader = try spawnSleeper(intoGroup: 0)
    let now = try XCTUnwrap(ProcessStartIdentity.read(pid: pid))
    let member = ProcessStartIdentity(pid: pid, processGroupID: otherLeader, startMicroseconds: now.startMicroseconds)

    XCTAssertEqual(groupsKilled(endingGroupOf: member), [])
  }

  // MARK: - Helpers

  /// The groups `endGroup` signals for `cli` when every group has a member and no kill lands.
  private func groupsKilled(endingGroupOf cli: ProcessStartIdentity) -> [Int32] {
    var killed: [Int32] = []
    let ended = PB2bScratch.endGroup(
      of: cli, seconds: 0.05, members: { _, _ in [Int32.max] }, killGroup: { killed.append($0) })
    XCTAssertTrue(ended, "a refusal reports nothing left")
    return killed
  }

  /// `group`: 0 makes a new group the sleeper leads, any other value is the group it joins.
  private func spawnSleeper(intoGroup group: pid_t) throws -> pid_t {
    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    defer { posix_spawnattr_destroy(&attributes) }
    posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP))
    posix_spawnattr_setpgroup(&attributes, group)
    let argv: [UnsafeMutablePointer<CChar>?] = [strdup("/bin/sleep"), strdup("30"), nil]
    defer { argv.forEach { free($0) } }
    var pid: pid_t = 0
    let spawned = posix_spawn(&pid, "/bin/sleep", nil, &attributes, argv, nil)
    guard spawned == 0 else { throw POSIXError(POSIXErrorCode(rawValue: spawned) ?? .EINVAL) }
    sleepers.append(pid)
    return pid
  }
}
