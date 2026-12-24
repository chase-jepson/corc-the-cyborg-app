import AgentStateCore
import CommandOSShell
import Darwin
import Foundation
import OrchestrationCore
import SessionAllocation
import SessionPaneCore
import SessionRotation
import TerminalCore
import XCTest

/// Headless App-linked coverage of the real AgentLauncher discard, with disposable PTYs and processes.
final class RegisteredDiscardTests: XCTestCase {
  private var folder: URL!
  private var launcher: AgentLauncher!
  private var paneIDs: [UUID] = []
  private var ownedProcesses: [ProcessStartIdentity] = []
  private var fifoHolders: [Int32] = []
  private let subscription = Subscription(provider: .claude, workspace: .work)

  override func setUpWithError() throws {
    folder = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
      .appendingPathComponent("registered-discard-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let config = folder.appendingPathComponent("config", isDirectory: true)
    try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
    let trust = ["projects": [folder.path: ["hasTrustDialogAccepted": true]]]
    try JSONSerialization.data(withJSONObject: trust).write(to: config.appendingPathComponent(".claude.json"))
    let executable = folder.appendingPathComponent("fixture-claude")
    try #"""
      #!/bin/zsh -f
      trap 'printf x >> "$CORC_TEST_TERM"; exit 0' TERM
      if [[ -p "$CORC_TEST_FIFO" ]]; then
        /usr/bin/git hash-object --stdin < "$CORC_TEST_FIFO" > "$CORC_TEST_GIT_HASH" &
        git_pid=$!
        print -r -- $git_pid > "$CORC_TEST_GIT_PID"
        wait $git_pid
        print -r -- $? > "$CORC_TEST_GIT_EXIT"
      fi
      while :; do /bin/sleep 1; done
      """#.write(to: executable, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    // Explicit toolchain and environment: the test never discovers an installed CLI or an account.
    launcher = AgentLauncher(
      launchEnvironment: ProcessLaunchEnvironment(base: [
        "CORC_TEST_FIFO": folder.appendingPathComponent("git-input").path,
        "CORC_TEST_GIT_PID": folder.appendingPathComponent("git.pid").path,
        "CORC_TEST_GIT_HASH": folder.appendingPathComponent("git.hash").path,
        "CORC_TEST_GIT_EXIT": folder.appendingPathComponent("git.exit").path,
        "CORC_TEST_TERM": folder.appendingPathComponent("fresh.term").path,
      ]),
      descriptorStore: AgentSessionDescriptorStore(fileURL: folder.appendingPathComponent("sessions.json")),
      probesCodexAtLaunch: false, automation: FixtureAutomation(folder: folder),
      toolchain: AgentToolchain(
        claudeExecutablePath: executable.path, claudeConfigDirByWorkspace: [.work: config.path], codexExecutablePath: "",
        codexHomeByWorkspace: [:]))
    launcher.adoptedSuccessorReplay = FixtureReplay()
  }

  override func tearDown() {
    for fd in fifoHolders { close(fd) }
    for process in ownedProcesses where ProcessStartIdentity.read(pid: process.pid)?.startMicroseconds == process.startMicroseconds {
      kill(process.pid, SIGKILL)
    }
    for id in paneIDs { launcher.registry.detach(id)?.close() }
    try? FileManager.default.removeItem(at: folder)
    launcher = nil
  }

  private func request(_ script: String, arguments: [String] = []) -> SessionLaunchRequest {
    SessionLaunchRequest(
      commandName: "zsh", configuredExecutablePath: "/bin/zsh",
      arguments: ["-f", "-c", script, "discard-fixture"] + arguments,
      projectDirectory: folder.path)
  }

  private func makePane(_ request: SessionLaunchRequest, id: UUID = UUID(), agent: AgentRef) throws -> (UUID, SessionPane, AgentProcessIdentity) {
    let project = ProjectContext(url: folder)
    let record = AgentSessionRecord(id: id, subscription: subscription, model: "fixture", project: project, agent: agent)
    try launcher.registry.create(
      request: request, metadata: SessionPaneMetadata(kind: .agent, label: record.name, projectID: project.id),
      id: id, baseEnvironment: [:])
    paneIDs.append(id)
    let pane = try XCTUnwrap(launcher.registry.pane(id))
    if let identity = ProcessStartIdentity.read(pid: pane.session.childPID) { ownedProcesses.append(identity) }
    let process = try XCTUnwrap(launcher.trackProcess(of: id, agent: agent))
    launcher.tracker.record(record)
    return (id, pane, process)
  }

  private func makeSuccessor(of predecessor: AgentRef, successor: AgentRef) async throws -> (UUID, SessionPane, AgentProcessIdentity) {
    let handle = try await launcher.launch(SuccessorLaunchRequest(
      successor: successor, predecessor: predecessor,
      target: RotationTarget(account: subscription, model: "fixture"), kickoff: "Corc handoff: fixture"))
    // Own the registered pane before any assertion can throw. A missing process identity must still
    // leave teardown able to close the PTY and stop its child.
    paneIDs.append(handle.paneID)
    if let pid = launcher.registry.pane(handle.paneID)?.session.childPID,
      let identity = ProcessStartIdentity.read(pid: pid) { ownedProcesses.append(identity) }
    let pane = try XCTUnwrap(launcher.registry.pane(handle.paneID))
    let process = try XCTUnwrap(handle.process)
    if let identity = ProcessStartIdentity.read(pid: process.pid),
      !ownedProcesses.contains(where: { $0.pid == identity.pid && $0.startMicroseconds == identity.startMicroseconds }) {
      ownedProcesses.append(identity)
    }
    return (handle.paneID, pane, process)
  }

  private func loopingRequest(termCount: String) -> SessionLaunchRequest {
    request("trap 'printf x >> \"$1\"; exit 0' TERM; while :; do /bin/sleep 1; done", arguments: [termCount])
  }

  private func waitFor(_ description: String, seconds: TimeInterval = 8, _ condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(seconds)
    while !condition() && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
    XCTAssertTrue(condition(), description)
  }

  private func isSameRunningProcess(_ process: AgentProcessIdentity) -> Bool {
    ProcessStartIdentity.read(pid: process.pid)?.startMicroseconds == process.startMicroseconds
  }

  func testRegisteredRollbackKeepsGitThenEndsOnlyFreshPaneOnce() async throws {
    let agentID = AgentID()
    let predecessor = AgentRef(agentID: agentID, generation: .first)
    let successor = AgentRef(agentID: agentID, generation: try predecessor.generation.next())
    let sibling = AgentRef(agentID: AgentID(), generation: .first)
    let old = try makePane(loopingRequest(termCount: folder.appendingPathComponent("old.term").path), agent: predecessor)
    let other = try makePane(loopingRequest(termCount: folder.appendingPathComponent("sibling.term").path), agent: sibling)

    let fifo = folder.appendingPathComponent("git-input").path
    XCTAssertEqual(mkfifo(fifo, 0o600), 0)
    let holder = open(fifo, O_RDWR)
    XCTAssertGreaterThanOrEqual(holder, 0)
    fifoHolders.append(holder)
    let gitPIDFile = folder.appendingPathComponent("git.pid").path
    let freshTermFile = folder.appendingPathComponent("fresh.term").path
    let fresh = try await makeSuccessor(of: predecessor, successor: successor)
    try await waitFor("git started") { FileManager.default.fileExists(atPath: gitPIDFile) }
    let gitPID = try XCTUnwrap(pid_t(String(contentsOfFile: gitPIDFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
    try await waitFor("git has executed") { ProcessTable.executableName(of: gitPID) == "git" }
    ownedProcesses.append(try XCTUnwrap(ProcessStartIdentity.read(pid: gitPID)))
    XCTAssertTrue(
      ProcessTable.children(of: fresh.2.pid).contains(gitPID),
      "fixture Git must be a direct child of the tracked root (root \(fresh.2.pid), Git \(gitPID))")
    // A PID file and executable name alone do not establish that the process table can see
    // Git in the root's group when discard makes its Git-sparing decision.
    try await waitFor("Git is visible in the tracked root's process group") {
      ProcessStartIdentity.read(pid: gitPID)?.processGroupID == fresh.2.pid
        && ProcessTable.members(ofGroup: fresh.2.pid)?.contains(gitPID) == true
    }
    launcher.processes.refreshAll()
    XCTAssertTrue(launcher.staging.isStaged(fresh.0))
    XCTAssertNotNil(launcher.registry.pane(fresh.0), "the successor must be registered before rollback")
    XCTAssertNil(launcher.pane(fresh.0), "staging keeps it out of the visible pane list")
    let oldRecord = launcher.tracker.record(for: old.0)
    let siblingRecord = launcher.tracker.record(for: other.0)

    let start = Date()
    let endedNow = await launcher.discard(fresh.0)
    let elapsed = Date().timeIntervalSince(start)
    XCTAssertFalse(endedNow, "the fresh CLI is held for its Git")
    XCTAssertLessThan(elapsed, 2, "discard should return promptly while Git runs")
    XCTAssertTrue(isSameRunningProcess(fresh.2), "fresh CLI was signalled while Git ran")
    XCTAssertNotNil(ProcessStartIdentity.read(pid: gitPID), "protected Git was signalled")
    XCTAssertTrue(isSameRunningProcess(old.2))
    XCTAssertTrue(isSameRunningProcess(other.2))
    XCTAssertNil(launcher.registry.pane(fresh.0))
    XCTAssertFalse(launcher.staging.isStaged(fresh.0))
    let repeated = await launcher.discard(fresh.0)
    XCTAssertTrue(repeated, "a repeated discard has no second owner")

    let payload = Array("registered-discard\n".utf8)
    XCTAssertEqual(payload.withUnsafeBytes { write(holder, $0.baseAddress, $0.count) }, payload.count)
    close(holder)
    fifoHolders.removeAll { $0 == holder }
    let gitExitFile = folder.appendingPathComponent("git.exit").path
    try await waitFor("git completed") { FileManager.default.fileExists(atPath: gitExitFile) }
    XCTAssertEqual(try String(contentsOfFile: gitExitFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), "0")
    XCTAssertEqual(
      try String(contentsOf: folder.appendingPathComponent("git.hash"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
      "96353e867f22604129bcf8bf30464caaeb46dffb")
    try await waitFor("fresh root ended after Git") { !self.launcher.processes.isRootRunning(ofPane: fresh.0) }
    try await waitFor("fresh pane closed and tree forgotten") {
      fresh.1.activity.snapshot().exit != nil && self.launcher.processes.root(ofPane: fresh.0) == nil
    }
    XCTAssertEqual(try? String(contentsOfFile: freshTermFile, encoding: .utf8), "x", "fresh root receives one TERM")
    XCTAssertTrue(isSameRunningProcess(old.2))
    XCTAssertTrue(isSameRunningProcess(other.2))
    XCTAssertEqual(launcher.tracker.record(for: old.0), oldRecord)
    XCTAssertEqual(launcher.tracker.record(for: other.0), siblingRecord)
    XCTAssertTrue(launcher.registry.pane(old.0) === old.1)
    XCTAssertTrue(launcher.registry.pane(other.0) === other.1)
    XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("old.term").path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("sibling.term").path))
  }

  func testRegisteredRollbackWithoutGitEndsImmediately() async throws {
    let predecessor = AgentRef(agentID: AgentID(), generation: .first)
    let successor = AgentRef(agentID: predecessor.agentID, generation: try predecessor.generation.next())
    let old = try makePane(loopingRequest(termCount: folder.appendingPathComponent("old.term").path), agent: predecessor)
    let fresh = try await makeSuccessor(of: predecessor, successor: successor)
    let ended = await launcher.discard(fresh.0)
    XCTAssertTrue(ended)
    try await waitFor("fresh pane exits") { fresh.1.activity.snapshot().exit != nil }
    XCTAssertTrue(isSameRunningProcess(old.2))
    XCTAssertNil(launcher.registry.pane(fresh.0))
  }

  func testAbandonedPreAdoptSuccessorRetiresThroughTheRegisteredDiscard() async throws {
    let predecessor = AgentRef(agentID: AgentID(), generation: .first)
    let successor = AgentRef(agentID: predecessor.agentID, generation: try predecessor.generation.next())
    let old = try makePane(loopingRequest(termCount: folder.appendingPathComponent("old.term").path), agent: predecessor)
    let fresh = try await makeSuccessor(of: predecessor, successor: successor)
    XCTAssertTrue(launcher.staging.isStaged(fresh.0))
    let ended = await launcher.retire(successor)
    XCTAssertTrue(ended.isEnded)
    try await waitFor("abandoned pane exits") { fresh.1.activity.snapshot().exit != nil }
    XCTAssertFalse(launcher.staging.isStaged(fresh.0))
    XCTAssertNil(launcher.registry.pane(fresh.0))
    XCTAssertTrue(isSameRunningProcess(old.2))
  }
}

private struct FixtureReplay: AdoptedSuccessorReplay {
  func dropQueryAnswersInFirstReplay(of paneID: UUID, throughSequence: UInt64) {}
}

private struct FixtureAutomation: AgentAutomationLaunching {
  let folder: URL

  func prepareLaunch(
    agent: AgentRef, subscription: Subscription, launchDirectory: String, kickoff: String?, lineage: AgentLineageUse,
    runsThroughCodexDaemon: Bool, lookupWait: LaunchLookupWait
  ) -> AutomationLaunchArguments? {
    AutomationLaunchArguments(
      agent: agent, helperPath: "/usr/bin/true", dataRoot: folder.path,
      socketPath: folder.appendingPathComponent("unused.sock").path,
      parts: .init(hooks: false, statusLine: false, messages: false, writes: true, codexNotices: false),
      kickoff: kickoff)
  }

  func launchesWithMessageTools(subscription: Subscription, launchDirectory: String, runsThroughCodexDaemon: Bool) -> Bool { false }
  func launchLoadsCodexProfile(subscription: Subscription, launchDirectory: String, runsThroughCodexDaemon: Bool) -> Bool { false }
  func lineage(of agent: AgentID, expectingHistory: Bool) async -> LineageLoad { .empty }
  func recordLaunch(_ start: GenerationStart, of agent: AgentID, process: AgentProcessIdentity?, expectingHistory: Bool) async -> LineageLoad { .empty }
  func recordConversation(_ conversation: ConversationID, of agent: AgentRef) {}
  func relaunched(_ old: AgentID, asNewAgent new: AgentID) {}
  func relaunching(_ agent: AgentRef) async {}
  func resumedPaneStarted(_ pane: UUID) {}
  func warmLaunchLookups(launchDirectories: [String]) {}
}
