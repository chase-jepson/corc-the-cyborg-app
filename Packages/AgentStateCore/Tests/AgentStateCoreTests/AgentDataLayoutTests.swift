import Darwin
import Foundation
import SessionAllocation
import XCTest

@testable import AgentStateCore

/// S0 #4: every path of §3.7 under an injected root, private modes, and never inside a project.
final class AgentDataLayoutTests: XCTestCase {
  private var scratch: Scratch!
  private var opened: [FileEventJournal] = []
  private var claims: [BridgeSocketClaim] = []

  override func setUpWithError() throws {
    scratch = try Scratch()
  }

  override func tearDown() {
    opened.forEach { $0.close() }
    claims.forEach { $0.release() }
    scratch?.remove()
    super.tearDown()
  }

  private func layout() throws -> AgentDataLayout {
    try AgentDataLayout(dataFolder: scratch.folder("data"))
  }

  /// ⟲ The root is injected: every path is the §3.7 name under it, and none comes from HOME (A14 —
  /// a Debug build's isolated folder keeps the real HOME, so a path from HOME would land in Chase's
  /// real data).
  func testEveryPathIsItsSection37NameUnderTheInjectedRoot() throws {
    let layout = try layout()
    let agent = AgentID()
    let project = ProjectKey(projectRoot: scratch.folder("project"))
    let root = layout.dataFolder.path
    let saved = Date(timeIntervalSince1970: 1_759_857_300.5)
    let expected: [(URL, String)] = [
      (layout.agentFolder(agent), "agents/\(agent)"),
      (layout.agentLockFile(agent), "agents/\(agent)/agent.lock"),
      (layout.journalFolder(agent), "agents/\(agent)/journal"),
      (layout.lineageFile(agent), "agents/\(agent)/journal/lineage.log"),
      (layout.signalsFile(agent), "agents/\(agent)/signals.jsonl"),
      (layout.rolledSignalsFile(agent), "agents/\(agent)/signals.1.jsonl"),
      (layout.handoffsFolder(agent), "agents/\(agent)/handoffs"),
      (layout.repliesFolder(agent), "agents/\(agent)/replies"),
      (
        layout.handoffFile(agent, generation: try Generation.first.next(), savedAt: saved, kind: .handoff),
        "agents/\(agent)/handoffs/2-20251007-171500-500.md"
      ),
      (layout.messageFolder(project), "messages/\(project)"),
      (layout.ledgerFile(project), "messages/\(project)/ledger.log"),
      (layout.ledgerLockFile(project), "messages/\(project)/ledger.lock"),
      (layout.runFolder, "run"),
      (layout.bridgeLockFile, "run/agent.lock"),
    ]
    for (url, relative) in expected {
      XCTAssertEqual(url.path, root + "/" + relative)
    }
    XCTAssertEqual(layout.bridgeSocketPath().path, root + "/run/agent.sock")
    let home = NSHomeDirectory()
    for path in expected.map(\.0.path) + [layout.bridgeSocketPath().path] {
      XCTAssertFalse(path.hasPrefix(home + "/"), path)
    }
  }

  func testHandoffAndKickoffNamesCarryTheGenerationAndUTCTime() throws {
    let layout = try layout()
    let agent = AgentID()
    let saved = Date(timeIntervalSince1970: 1_759_857_300.123)
    let generation = try XCTUnwrap(Generation(rawValue: 3))
    XCTAssertEqual(
      layout.handoffFile(agent, generation: generation, savedAt: saved, kind: .handoff).lastPathComponent,
      "3-20251007-171500-123.md")
    XCTAssertEqual(
      layout.handoffFile(agent, generation: generation, savedAt: saved, kind: .kickoff).lastPathComponent,
      "3-20251007-171500-123-kickoff.md")
  }

  func testRootMustBeAPlainFullPath() {
    XCTAssertThrowsError(try AgentDataLayout(dataFolder: URL(fileURLWithPath: "/private/tmp/a/../b"))) {
      XCTAssertEqual($0 as? AgentDataError, .unsafePath("/private/tmp/a/../b"))
    }
    XCTAssertEqual(try AgentDataLayout(dataFolder: URL(fileURLWithPath: "/private/tmp/a/")).dataFolder.path, "/private/tmp/a")
  }

  /// ⟲ Folders 0700, files 0600 — journals, locks, handoffs, the ledger and the bridge lock. A folder
  /// an older build left wider is set back.
  func testFoldersAre0700AndFilesAre0600() throws {
    let layout = try layout()
    let agent = AgentID()
    let project = ProjectKey(projectRoot: scratch.folder("project"))

    let journal = try layout.openAgentJournal(agent)
    opened.append(journal)
    try journal.appendNow(stream: .lineage, expectedRevision: 0, commandID: UUID(), events: [bytes("a")])
    let handoff = try layout.writeHandoff(
      "STATUS: working", agent: agent, generation: .first, savedAt: Date(timeIntervalSince1970: 0), kind: .handoff)
    let ledger = try layout.openMessageJournal(project)
    opened.append(ledger)
    try ledger.appendNow(stream: .ledger, expectedRevision: 0, commandID: UUID(), events: [bytes("queued")])
    claims.append(try XCTUnwrap(try layout.claimBridgeSocket()))

    let folders = [
      layout.agentsFolder, layout.agentFolder(agent), layout.journalFolder(agent), layout.handoffsFolder(agent),
      layout.repliesFolder(agent), layout.messagesFolder, layout.messageFolder(project), layout.runFolder,
    ]
    for folder in folders {
      XCTAssertEqual(permissions(of: folder), 0o700, folder.path)
    }
    let files = [
      layout.agentLockFile(agent), layout.lineageFile(agent), handoff, layout.ledgerLockFile(project),
      layout.ledgerFile(project), layout.bridgeLockFile,
    ]
    for file in files {
      XCTAssertEqual(permissions(of: file), 0o600, file.path)
    }
    XCTAssertEqual(try String(contentsOf: handoff, encoding: .utf8), "STATUS: working")

    chmod(layout.agentsFolder.path, 0o755)
    try layout.makeAgentFolders(AgentID())
    XCTAssertEqual(permissions(of: layout.agentsFolder), 0o700)
  }

  /// A link inside the data folder would send agent data somewhere else: refused.
  func testALinkedFolderInsideTheDataFolderIsRefused() throws {
    let layout = try layout()
    let elsewhere = scratch.folder("elsewhere")
    try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: layout.dataFolder, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: layout.agentsFolder, withDestinationURL: elsewhere)

    XCTAssertThrowsError(try layout.makeAgentFolders(AgentID())) {
      XCTAssertEqual($0 as? AgentDataError, .notAFolder(layout.agentsFolder.path))
    }
  }

  /// ⟲ A data folder that is a project folder, or lies inside one (also through a link), is refused;
  /// a sibling project, or one whose name merely starts the same, is fine.
  func testADataFolderInsideAProjectIsRefused() throws {
    let project = scratch.folder("project")
    let inside = try AgentDataLayout(dataFolder: project.appendingPathComponent("data"))
    try FileManager.default.createDirectory(at: inside.dataFolder, withIntermediateDirectories: true)
    let link = scratch.folder("link-to-project")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: project)

    XCTAssertThrowsError(try inside.checkOutside(projectRoots: [project])) { error in
      XCTAssertEqual(error as? AgentDataError, .insideProject(dataFolder: inside.dataFolder.path, project: project.path))
    }
    XCTAssertThrowsError(try inside.checkOutside(projectRoots: [link]))
    XCTAssertThrowsError(try AgentDataLayout(dataFolder: project).checkOutside(projectRoots: [project]))

    let outside = try AgentDataLayout(dataFolder: scratch.folder("project-data"))
    XCTAssertNoThrow(try outside.checkOutside(projectRoots: [project, scratch.folder("other")]))
    XCTAssertNoThrow(try inside.checkOutside(projectRoots: []))
  }

  /// ⟲ The check does not depend on the folder being made first: a data folder that does not exist
  /// yet, spelled through `/tmp` or through a link to the project's parent, is refused all the same.
  func testADataFolderNotMadeYetInsideAProjectIsStillRefused() throws {
    let project = scratch.folder("real/project")
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    let link = scratch.folder("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: scratch.folder("real"))
    let spellings = [
      "/tmp/" + scratch.url.lastPathComponent + "/real/project/commandos-data",
      link.path + "/project/commandos-data",
    ]
    for spelling in spellings {
      let layout = try AgentDataLayout(dataFolder: URL(fileURLWithPath: spelling, isDirectory: true))
      XCTAssertFalse(FileManager.default.fileExists(atPath: spelling))
      XCTAssertThrowsError(try layout.checkOutside(projectRoots: [project]), spelling)
    }
  }

  /// ⟲ The `/System/Volumes/Data` firmlink spelling hides nothing: a data folder spelled that way is
  /// still inside its project, and so is a plain data folder inside a project spelled that way.
  func testTheDataVolumeSpellingCannotHideADataFolderInAProject() throws {
    let project = scratch.folder("project")
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    let firmlinkProject = "/System/Volumes/Data" + project.path
    XCTAssertTrue(FileManager.default.fileExists(atPath: firmlinkProject), firmlinkProject)

    let viaFirmlink = try AgentDataLayout(dataFolder: URL(fileURLWithPath: firmlinkProject + "/commandos-data"))
    XCTAssertThrowsError(try viaFirmlink.checkOutside(projectRoots: [project]))
    let plain = try AgentDataLayout(dataFolder: project.appendingPathComponent("commandos-data"))
    XCTAssertThrowsError(try plain.checkOutside(projectRoots: [URL(fileURLWithPath: firmlinkProject)]))
  }

  /// ⟲ A saved handoff is never replaced: a second one in the same millisecond gets the next name.
  func testASavedHandoffIsNeverReplaced() throws {
    let layout = try layout()
    let agent = AgentID()
    let saved = Date(timeIntervalSince1970: 1_759_857_300.5)
    let first = try layout.writeHandoff("first", agent: agent, generation: .first, savedAt: saved, kind: .handoff)
    let second = try layout.writeHandoff("second", agent: agent, generation: .first, savedAt: saved, kind: .handoff)
    XCTAssertEqual(first.lastPathComponent, "1-20251007-171500-500.md")
    XCTAssertEqual(second.lastPathComponent, "1-20251007-171500-501.md")
    XCTAssertEqual(try String(contentsOf: first, encoding: .utf8), "first")
    XCTAssertEqual(try String(contentsOf: second, encoding: .utf8), "second")
    let names = try FileManager.default.contentsOfDirectory(atPath: layout.handoffsFolder(agent).path)
    XCTAssertEqual(names.sorted(), [first.lastPathComponent, second.lastPathComponent])
  }
}

/// S0 #4, A14: the bridge socket path and the claim that guards it.
final class BridgeSocketTests: XCTestCase {
  private var scratch: Scratch!
  private var claims: [BridgeSocketClaim] = []
  private var fallbackFolders: [String] = []
  private var listeners: [Int32] = []

  override func setUpWithError() throws {
    scratch = try Scratch()
  }

  override func tearDown() {
    listeners.forEach { close($0) }
    claims.forEach { $0.release() }
    fallbackFolders.forEach { try? FileManager.default.removeItem(atPath: $0) }
    scratch?.remove()
    super.tearDown()
  }

  /// A data folder under the scratch folder whose `run/agent.sock` is exactly `bytes` long.
  private func layout(socketPathBytes bytes: Int) throws -> AgentDataLayout {
    let base = scratch.url.path + "/"
    let suffix = "/run/agent.sock"
    let fill = bytes - base.utf8.count - suffix.utf8.count
    XCTAssertGreaterThan(fill, 0)
    return try AgentDataLayout(dataFolder: URL(fileURLWithPath: base + String(repeating: "d", count: fill), isDirectory: true))
  }

  /// ⟲ A 103-byte socket path stays in `run/`; at 104 bytes it moves to a `/private/tmp` folder named
  /// for this user and this data folder, within the limit.
  func testTheSocketMovesToPrivateTmpOnlyPastTheBindLimit() throws {
    let fits = try layout(socketPathBytes: 103)
    XCTAssertEqual(fits.bridgeSocketPath(), .inDataFolder(fits.dataFolder.path + "/run/agent.sock"))

    let long = try layout(socketPathBytes: 104)
    guard case .fallback(let folder, let path) = long.bridgeSocketPath(userID: 501) else {
      return XCTFail("a 104-byte path did not fall back")
    }
    XCTAssertTrue(folder.hasPrefix("/private/tmp/commandos-501-"), folder)
    XCTAssertEqual(folder.utf8.count, "/private/tmp/commandos-501-".utf8.count + 12)
    XCTAssertEqual(path, folder + "/agent.sock")
    XCTAssertLessThanOrEqual(path.utf8.count, BridgeSocketPath.maximumBytes)
  }

  /// ⟲ The fallback name carries a hash of the data folder: two data folders never share a socket,
  /// and the server and the helpers agree on one.
  func testTheFallbackIsNamedForItsDataFolder() throws {
    let first = try layout(socketPathBytes: 120)
    let second = try AgentDataLayout(dataFolder: first.dataFolder.appendingPathComponent("other"))
    XCTAssertEqual(first.bridgeSocketPath(userID: 501), try AgentDataLayout(dataFolder: first.dataFolder).bridgeSocketPath(userID: 501))
    XCTAssertNotEqual(first.bridgeSocketPath(userID: 501).path, second.bridgeSocketPath(userID: 501).path)
    XCTAssertNotEqual(first.bridgeSocketPath(userID: 501).path, first.bridgeSocketPath(userID: 502).path)
  }

  func testAClaimMakesThePrivateTmpFolderOursAndRefusesALinkOrAnotherOwner() throws {
    let long = try layout(socketPathBytes: 130)
    guard case .fallback(let folder, _) = long.bridgeSocketPath() else { return XCTFail("no fallback") }
    fallbackFolders.append(folder)

    let claim = try XCTUnwrap(try long.claimBridgeSocket())
    XCTAssertEqual(permissions(of: URL(fileURLWithPath: folder)), 0o700)
    claim.release()

    // The folder named for another user id exists, but this user made it.
    let someoneElse = getuid() + 1
    guard case .fallback(let theirs, _) = long.bridgeSocketPath(userID: someoneElse) else { return XCTFail("no fallback") }
    fallbackFolders.append(theirs)
    try FileManager.default.createDirectory(atPath: theirs, withIntermediateDirectories: false)
    XCTAssertThrowsError(try long.claimBridgeSocket(userID: someoneElse)) {
      XCTAssertEqual($0 as? AgentDataError, .notPrivate(path: theirs, reason: "another user owns it"))
    }

    try FileManager.default.removeItem(atPath: folder)
    try FileManager.default.createSymbolicLink(atPath: folder, withDestinationPath: scratch.url.path)
    XCTAssertThrowsError(try long.claimBridgeSocket()) {
      XCTAssertEqual($0 as? AgentDataError, .notPrivate(path: folder, reason: "it is not a folder"))
    }

    // Each refused claim gave the bridge lock back.
    try FileManager.default.removeItem(atPath: folder)
    claims.append(try XCTUnwrap(try long.claimBridgeSocket()))
  }

  /// ⟲ A14: the holder removes a socket nobody serves — and never a live one, and never a file that
  /// is not a socket.
  func testAClaimRemovesAStaleSocketButNeverALiveOne() throws {
    let layout = try AgentDataLayout(dataFolder: scratch.folder("data"))
    let claim = try XCTUnwrap(try layout.claimBridgeSocket())
    claims.append(claim)
    let path = claim.socketPath.path
    XCTAssertFalse(try claim.removeStaleSocket())

    let listener = try listen(at: path)
    XCTAssertThrowsError(try claim.removeStaleSocket()) { XCTAssertEqual($0 as? AgentDataError, .socketInUse(path)) }
    XCTAssertTrue(FileManager.default.fileExists(atPath: path))

    close(listener)
    listeners.removeAll()
    XCTAssertTrue(try claim.removeStaleSocket())
    XCTAssertFalse(FileManager.default.fileExists(atPath: path))

    try bytes("not a socket").write(to: URL(fileURLWithPath: path))
    XCTAssertThrowsError(try claim.removeStaleSocket()) { XCTAssertEqual($0 as? AgentDataError, .notASocket(path)) }
    XCTAssertTrue(FileManager.default.fileExists(atPath: path))

    claim.release()
    XCTAssertThrowsError(try claim.removeStaleSocket()) { XCTAssertEqual($0 as? AgentDataError, .claimReleased) }
  }

  /// Only "nobody listens" and "nothing there" read as not served; a path too long to ask about reads
  /// as served, so it is never removed.
  func testIsServedAnswersYesUnlessNobodyListens() throws {
    let path = scratch.url.path + "/probe.sock"
    XCTAssertFalse(UnixSocket.isServed(path))
    let listener = try listen(at: path)
    XCTAssertTrue(UnixSocket.isServed(path))
    close(listener)
    listeners.removeAll()
    XCTAssertFalse(UnixSocket.isServed(path))
    XCTAssertTrue(UnixSocket.isServed("/private/tmp/" + String(repeating: "s", count: 120)))
  }

  /// ⟲ A claim whose lock file was removed is no longer held: another CommandOS can claim the bridge
  /// now, so this one removes no socket.
  func testAClaimWhoseLockFileWasRemovedRemovesNothing() throws {
    let layout = try AgentDataLayout(dataFolder: scratch.folder("data"))
    let claim = try XCTUnwrap(try layout.claimBridgeSocket())
    claims.append(claim)
    let path = claim.socketPath.path
    close(try listen(at: path))
    listeners.removeAll()

    unlink(layout.bridgeLockFile.path)
    XCTAssertFalse(claim.isHeld)
    XCTAssertThrowsError(try claim.removeStaleSocket()) { XCTAssertEqual($0 as? AgentDataError, .claimReleased) }
    XCTAssertTrue(FileManager.default.fileExists(atPath: path))
    claims.append(try XCTUnwrap(try layout.claimBridgeSocket()))
  }

  func testOneClaimPerProcess() throws {
    let layout = try AgentDataLayout(dataFolder: scratch.folder("data"))
    let first = try XCTUnwrap(try layout.claimBridgeSocket())
    XCTAssertNil(try layout.claimBridgeSocket())
    first.release()
    claims.append(try XCTUnwrap(try layout.claimBridgeSocket()))
  }

  /// A listening socket at `path`, served by this process.
  private func listen(at path: String) throws -> Int32 {
    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    XCTAssertGreaterThanOrEqual(descriptor, 0)
    listeners.append(descriptor)
    let bound = UnixSocket.withAddress(path) { Darwin.bind(descriptor, $0, $1) }
    XCTAssertEqual(bound, 0, String(cString: strerror(errno)))
    XCTAssertEqual(Darwin.listen(descriptor, 4), 0)
    return descriptor
  }
}
