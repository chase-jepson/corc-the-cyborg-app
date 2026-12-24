import Darwin
import XCTest
@testable import CommandOSShell

/// PP3 #4b: reading other processes for the launch sweep. Every read that can't be trusted reads as
/// absent, so the sweep never kills on a guess.
final class ProcessTableTests: XCTestCase {
  private let tag = "COMMANDOS_AUDIT_RUN=\(UUID().uuidString)"

  // MARK: - KERN_PROCARGS2 parsing

  /// The layout `KERN_PROCARGS2` returns: argc, the exec path, NUL padding, the arguments, the
  /// environment, an empty string, then the kernel's `apple` strings.
  private func procargs(argc: Int32, strings: [String], padding: Int = 3) -> [UInt8] {
    var bytes = withUnsafeBytes(of: argc.littleEndian) { Array($0) }
    for (index, string) in strings.enumerated() {
      bytes += Array(string.utf8) + [0]
      if index == 0 { bytes += [UInt8](repeating: 0, count: padding) }
    }
    return bytes
  }

  private func parse(_ bytes: [UInt8]) -> [String]? {
    bytes.withUnsafeBytes { ProcessTable.environment(fromProcessArguments: $0) }
  }

  func testTheEnvironmentIsReadBetweenTheArgumentsAndTheEmptyString() {
    let bytes = procargs(argc: 2, strings: ["/usr/bin/tool", "tool", "-x", "A=1", tag, "", "executable_path=/x"])
    XCTAssertEqual(parse(bytes), ["A=1", tag])
  }

  /// ⟲ An argument is never read as an environment entry, even when it spells the tag: the
  /// arguments are counted out first.
  func testAnArgumentThatSpellsTheTagIsNotEnvironment() {
    let bytes = procargs(argc: 2, strings: ["/usr/bin/grep", "grep", tag, "A=1", ""])
    XCTAssertEqual(parse(bytes), ["A=1"])
  }

  /// An empty first argument reads as padding: the count then ends one string late, so an entry is
  /// lost — fail safe — and still no argument becomes an entry.
  func testAnEmptyFirstArgumentLosesAnEntryButNeverGainsOne() {
    let bytes = procargs(argc: 2, strings: ["/bin/sleep", "", tag, "A=1", "B=2", ""])
    XCTAssertEqual(parse(bytes), ["B=2"])
  }

  /// An OS binary's buffer as a non-root reader gets it: the arguments and nothing after.
  func testArgumentsOnlyReadAsNoEnvironment() {
    XCTAssertEqual(parse(procargs(argc: 2, strings: ["/bin/sleep", "sleep", "5"])), [])
  }

  func testBuffersOfTheWrongShapeReadAsUnreadable() {
    XCTAssertNil(parse([1, 0]), "shorter than argc")
    XCTAssertNil(parse(procargs(argc: -1, strings: ["/bin/x", tag])), "negative argc")
    XCTAssertNil(parse(procargs(argc: 9, strings: ["/bin/x", "a", tag])), "fewer arguments than argc")
    XCTAssertNil(parse(withUnsafeBytes(of: Int32(0)) { Array($0) } + Array("/bin/x".utf8)), "no NUL after the path")
  }

  /// A last entry the buffer cut off (no NUL) is dropped, not read as a shorter string.
  func testACutOffLastEntryIsDropped() {
    var bytes = procargs(argc: 1, strings: ["/bin/x", "x", "A=1"])
    bytes += Array(tag.utf8)
    XCTAssertEqual(parse(bytes), ["A=1"])
  }

  // MARK: - Arguments

  private func parseArguments(_ bytes: [UInt8]) -> [String]? {
    bytes.withUnsafeBytes { ProcessTable.arguments(fromProcessArguments: $0) }
  }

  /// ⟲ The `argc` strings after the exec path and its padding, and nothing after them: no environment
  /// entry is read as an argument, and an empty argument in the middle keeps its place.
  func testTheArgumentsAreTheArgcStringsAfterThePath() {
    let bytes = procargs(argc: 4, strings: ["/usr/bin/caffeinate", "caffeinate", "-i", "-t", "300", "A=1", tag, ""])
    XCTAssertEqual(parseArguments(bytes), ["caffeinate", "-i", "-t", "300"])
    XCTAssertEqual(parseArguments(procargs(argc: 3, strings: ["/bin/x", "x", "", "y", "A=1", ""])), ["x", "", "y"])
    XCTAssertEqual(parseArguments(procargs(argc: 0, strings: ["/bin/x", "A=1", ""])), [])
  }

  func testArgumentsOfTheWrongShapeReadAsUnreadable() {
    XCTAssertNil(parseArguments([1, 0]), "shorter than argc")
    XCTAssertNil(parseArguments(procargs(argc: -1, strings: ["/bin/x", "x"])), "negative argc")
    XCTAssertNil(parseArguments(procargs(argc: 9, strings: ["/bin/x", "a", "b"])), "fewer arguments than argc")
  }

  /// ⟲ A live OS binary shows its arguments (macOS 27 hides only its environment); launchd and a zombie
  /// show none.
  func testALiveProcessShowsItsArguments() throws {
    let sleep = try spawn("/bin/sleep", ["30"], environment: [tag])
    defer { reap(sleep) }
    XCTAssertTrue(waitUntil { ProcessTable.arguments(of: sleep) == ["/bin/sleep", "30"] }, "\(ProcessTable.arguments(of: sleep) ?? [])")
    XCTAssertNil(ProcessTable.arguments(of: 1))
    XCTAssertNil(ProcessTable.arguments(of: 0))
    let child = try spawn("/usr/bin/true", [], environment: [])
    var info = siginfo_t()
    XCTAssertEqual(waitid(P_PID, id_t(child), &info, WEXITED | WNOWAIT), 0)
    XCTAssertNil(ProcessTable.arguments(of: child), "a zombie's arguments were read")
    reap(child)
  }

  // MARK: - Live processes

  /// ⟲ A process outside the OS (the Xcode python) that started with the tag is found by it; the
  /// same tag on an OS binary (`/bin/sleep`) can't be read, so that process is not listed — the
  /// sweep must not kill on what it can't read.
  func testATaggedProcessIsListedOnlyWhenItsEnvironmentCanBeRead() throws {
    let python = try spawn("/usr/bin/python3", ["-c", "import time; time.sleep(30)"], environment: [tag])
    defer { reap(python) }
    let sleep = try spawn("/bin/sleep", ["30"], environment: [tag])
    defer { reap(sleep) }
    XCTAssertTrue(
      waitUntil { ProcessTable.environment(of: python)?.contains(self.tag) == true },
      "the Xcode python's environment can't be read: the tag scan has nothing it can see")

    var foundAsScanned: [ProcessStartIdentity] = []
    let listed = try XCTUnwrap(ProcessTable.processes(carrying: tag) { foundAsScanned.append($0) })

    XCTAssertEqual(listed.map(\.pid), [python])
    XCTAssertEqual(listed.first, ProcessStartIdentity.read(pid: python), "listed with its start time")
    XCTAssertEqual(foundAsScanned, listed, "each one is handed over as it is found")
    XCTAssertFalse(listed.map(\.pid).contains(sleep), "an OS binary's environment was read")
    XCTAssertEqual(ProcessTable.environment(of: sleep), [], "macOS 27 shows an OS binary's arguments only")
  }

  /// ⟲ What can't be read is never listed as carrying the tag.
  func testLaunchdAndAZombieCanNotBeRead() throws {
    XCTAssertNil(ProcessTable.environment(of: 1))
    let child = try spawn("/usr/bin/true", [], environment: [tag])
    var info = siginfo_t()
    XCTAssertEqual(waitid(P_PID, id_t(child), &info, WEXITED | WNOWAIT), 0)
    XCTAssertNil(ProcessTable.environment(of: child), "a zombie's environment was read")
    XCTAssertFalse(
      try XCTUnwrap(ProcessTable.processes(carrying: tag)).map(\.pid).contains(child), "an unreadable one was listed")
    reap(child)
  }

  func testThisUsersProcessesIncludeThisOneAndItsChild() throws {
    let child = try spawn("/bin/sleep", ["30"], environment: [])
    defer { reap(child) }
    let mine = try XCTUnwrap(ProcessTable.processes(ofUser: getuid()))
    XCTAssertTrue(mine.contains(getpid()))
    XCTAssertTrue(mine.contains(child))
    XCTAssertTrue(ProcessTable.children(of: getpid()).contains(child))
    XCTAssertFalse(try XCTUnwrap(ProcessTable.processes(ofUser: 0)).contains(child))
  }

  /// ⟲ Review L1: a pid listed as a child is read only while its parent is still that parent.
  func testAChildIsReadOnlyUnderItsParent() throws {
    let child = try spawn("/bin/sleep", ["30"], environment: [])
    defer { reap(child) }
    XCTAssertEqual(ProcessStartIdentity.read(pid: child, parent: getpid()), ProcessStartIdentity.read(pid: child))
    XCTAssertNil(ProcessStartIdentity.read(pid: child, parent: 1), "read under a parent it does not have")
  }

  /// ⟲ Review L6: a parent with more children than the buffer holds is read again with more room.
  func testAFullChildListIsReadAgainWithMoreRoom() throws {
    // Each child is reaped, even when a later spawn throws.
    var children: [pid_t] = []
    defer { children.forEach(reap) }
    for _ in 0..<5 { children.append(try spawn("/bin/sleep", ["30"], environment: [])) }
    let listed = ProcessTable.children(of: getpid(), capacity: 2)
    XCTAssertTrue(Set(children).isSubset(of: Set(listed)), "listed \(listed), started \(children)")
  }

  // MARK: - Helpers

  private func spawn(_ path: String, _ arguments: [String], environment: [String]) throws -> pid_t {
    var pid: pid_t = 0
    let argv = ([path] + arguments).map { strdup($0) } + [nil]
    let envp = (environment + ["PATH=/usr/bin:/bin"]).map { strdup($0) } + [nil]
    defer {
      argv.forEach { free($0) }
      envp.forEach { free($0) }
    }
    let status = posix_spawn(&pid, path, nil, nil, argv, envp)
    guard status == 0 else { throw NSError(domain: "spawn", code: Int(status)) }
    return pid
  }

  private func reap(_ pid: pid_t) {
    kill(pid, SIGKILL)
    var status: Int32 = 0
    waitpid(pid, &status, 0)
  }

  private func waitUntil(seconds: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
      if condition() { return true }
      usleep(20_000)
    }
    return condition()
  }
}
