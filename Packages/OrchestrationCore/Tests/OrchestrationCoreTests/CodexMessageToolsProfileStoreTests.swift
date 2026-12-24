import AgentSignalsCore
import Darwin
import Foundation
import SessionAllocation
import XCTest

@testable import OrchestrationCore

/// The one writer in a Codex folder (CX2, A8, A13, the lane's D1, D4, D7). Every home here is a fake one this test made
/// under /private/tmp, passed in, never a default; the record goes in a data folder of the test's own.
final class CodexMessageToolsProfileStoreTests: XCTestCase {
  private var home = ""
  private var data = ""
  private var outside = ""
  private var made: [String] = []

  override func setUpWithError() throws {
    home = try folder("home")
    data = try folder("data")
    outside = try folder("outside")
  }

  override func tearDown() {
    for path in made.reversed() {
      chmod(path, 0o700)
      try? FileManager.default.removeItem(atPath: path)
    }
    made = []
    super.tearDown()
  }

  private func folder(_ name: String) throws -> String {
    let path = "/private/tmp/corc-cx2-\(name)-\(UUID().uuidString)"
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false)
    made.append(path)
    return path
  }

  private var file: String { CodexMessageToolsProfile.path(codexHome: home) }
  private var recordFile: String { data + "/codex-message-tools-file.json" }
  private var stub: Data { Data(CodexMessageToolsProfile.contents.utf8) }

  private func store(_ operations: CodexMessageToolsProfileStore.FileOperations = .init()) -> CodexMessageToolsProfileStore {
    CodexMessageToolsProfileStore(recordFile: URL(fileURLWithPath: recordFile), operations: operations)
  }

  /// Parts of a launch that gets the tools.
  private static let toolParts = AutomationLaunchArguments.Parts(
    hooks: false, statusLine: false, messages: true, writes: true, codexNotices: false)

  private func launch(_ store: CodexMessageToolsProfileStore) -> Bool {
    store.prepareLaunch(Self.toolParts, codexHome: home).passesCodexProfile
  }

  private func listing(_ folder: String) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: folder).sorted()
  }

  private func contents(_ path: String) -> Data? {
    FileManager.default.contents(atPath: path)
  }

  private func write(_ text: String, to path: String) throws {
    try Data(text.utf8).write(to: URL(fileURLWithPath: path))
  }

  // MARK: Writing

  /// ⟲ A launch that gets the tools writes the one file: Corc's bytes, 0600, no temporary file left. I5's "a fake
  /// CODEX_HOME listing after a launch": exactly that name. A later launch leaves it as it is.
  func testALaunchWritesTheOneFileOnce() throws {
    let store = store()
    XCTAssertEqual(store.state(codexHome: home), .notWritten)
    XCTAssertEqual(try listing(home), [], "reading the state writes nothing")
    XCTAssertTrue(launch(store))
    XCTAssertEqual(try listing(home), ["corc-message-tools.config.toml"])
    XCTAssertEqual(contents(file), stub)
    var info = stat()
    XCTAssertEqual(lstat(file, &info), 0)
    XCTAssertEqual(info.st_mode & 0o777, 0o600)
    let inode = info.st_ino
    XCTAssertTrue(launch(store))
    XCTAssertEqual(try listing(home), ["corc-message-tools.config.toml"])
    XCTAssertEqual(lstat(file, &info), 0)
    XCTAssertEqual(info.st_ino, inode, "the file is not written again")
  }

  /// ⟲ The record of the write lives in Corc's data folder, never in the Codex folder.
  func testTheRecordLivesInCorcsDataFolderNeverInTheCodexFolder() throws {
    XCTAssertTrue(launch(store()))
    XCTAssertEqual(try listing(data), ["codex-message-tools-file.json"])
    XCTAssertEqual(try listing(home), ["corc-message-tools.config.toml"])
    var info = stat()
    XCTAssertEqual(lstat(recordFile, &info), 0)
    XCTAssertEqual(info.st_mode & 0o777, 0o600)
    let record = try XCTUnwrap(String(data: try XCTUnwrap(contents(recordFile)), encoding: .utf8))
    XCTAssertTrue(record.contains("written"), record)
  }

  /// ⟲ Never over an existing path: anything at the name stays, byte for byte, and the launch falls back.
  func testAFileAlreadyThereIsNeverWrittenOver() throws {
    let theirs = "model = \"mine\"\n"
    try write(theirs, to: file)
    let store = store()
    XCTAssertFalse(launch(store))
    XCTAssertEqual(contents(file), Data(theirs.utf8))
    XCTAssertEqual(store.state(codexHome: home), .notOurs)
    XCTAssertEqual(store.addAgain(codexHome: home, codexWritesEnabled: true, testHome: nil), .notOurs)
    XCTAssertEqual(contents(file), Data(theirs.utf8), "Add the File Again never writes over it either")
  }

  /// ⟲ Mutant "a plain rename over an existing file" (A8, A13): a file that appears after the temporary file is whole and
  /// before it takes the name stays. The launch then reads what is there.
  func testAFileThatAppearsAtTheLastMomentIsNeverReplaced() throws {
    let theirs = Data("theirs = true\n".utf8)
    let path = file
    var operations = CodexMessageToolsProfileStore.FileOperations()
    operations.beforePlacing = { FileManager.default.createFile(atPath: path, contents: theirs) }
    let store = store(operations)
    XCTAssertFalse(launch(store))
    XCTAssertEqual(contents(path), theirs)
    XCTAssertEqual(try listing(home), [CodexMessageToolsProfile.fileName], "no temporary file left")
    XCTAssertEqual(
      CodexMessageToolsProfileStore.create(path, contents: stub, operations: .init()), .exists)
    XCTAssertEqual(contents(path), theirs)
  }

  /// ⟲ Mutant "a write that follows a symlink at the path": a dangling link's target is never made, the link stays, and
  /// the state is `notOurs`.
  func testADanglingLinkAtThePathIsNeverFollowed() throws {
    let target = outside + "/made-through-the-link"
    try FileManager.default.createSymbolicLink(atPath: file, withDestinationPath: target)
    let store = store()
    XCTAssertFalse(launch(store))
    XCTAssertEqual(store.state(codexHome: home), .notOurs)
    XCTAssertEqual(try listing(outside), [], "nothing was written through the link")
    XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: file), target)
    XCTAssertEqual(CodexMessageToolsProfileStore.create(file, contents: stub), .exists)
    XCTAssertEqual(try listing(outside), [], "create itself follows no link")
    XCTAssertEqual(store.addAgain(codexHome: home, codexWritesEnabled: true, testHome: nil), .notOurs)
    XCTAssertEqual(try listing(outside), [])
  }

  /// ⟲ A link to a file with Corc's very bytes is not Corc's: Corc reads with no link followed, and Remove leaves both.
  func testALinkToAFileWithCorcsBytesIsNotOurs() throws {
    let target = outside + "/looks-like-ours"
    FileManager.default.createFile(atPath: target, contents: stub)
    try FileManager.default.createSymbolicLink(atPath: file, withDestinationPath: target)
    let store = store()
    XCTAssertEqual(store.state(codexHome: home), .notOurs)
    XCTAssertFalse(CodexMessageToolsProfileStore.isOurs(fileAt: file))
    XCTAssertEqual(store.remove(codexHome: home), .notOurs)
    XCTAssertEqual(contents(target), stub)
    XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: file), target)
  }

  /// ⟲ A folder at the name is not Corc's either, and is left alone.
  func testAFolderAtTheNameIsNotOurs() throws {
    try FileManager.default.createDirectory(atPath: file, withIntermediateDirectories: false)
    let store = store()
    XCTAssertFalse(launch(store))
    XCTAssertEqual(store.state(codexHome: home), .notOurs)
    XCTAssertEqual(store.remove(codexHome: home), .notOurs)
  }

  /// ⟲ Mutants "the failure dropped", "never cleared" (review-cx2 item 3): a write that failed reaches the status, with its
  /// reason and Add the File Again, until a later success. The next launch still tries.
  func testAFailedWriteReachesTheStatusUntilALaterSuccess() throws {
    let store = store()
    chmod(home, 0o500)
    XCTAssertFalse(launch(store))
    XCTAssertEqual(store.state(codexHome: home), .unwritable("Permission denied."))
    chmod(home, 0o700)
    XCTAssertTrue(launch(store), "the next launch tries again")
    XCTAssertEqual(store.state(codexHome: home), .ours(userLines: []))
    try FileManager.default.removeItem(atPath: file)
    XCTAssertEqual(store.state(codexHome: home), .removedByUser, "the old failure is gone")
  }

  /// ⟲ A failed Add keeps its reason in the state too, instead of re-reading as "You removed Corc's file".
  func testAFailedAddStaysInTheStatus() throws {
    let store = store()
    XCTAssertTrue(launch(store))
    XCTAssertEqual(store.remove(codexHome: home), .removed)
    chmod(home, 0o500)
    XCTAssertEqual(store.addAgain(codexHome: home, codexWritesEnabled: true, testHome: nil), .unwritable("Permission denied."))
    XCTAssertEqual(store.state(codexHome: home), .unwritable("Permission denied."))
    chmod(home, 0o700)
    XCTAssertEqual(store.addAgain(codexHome: home, codexWritesEnabled: true, testHome: nil), .ours(userLines: []))
    XCTAssertEqual(store.state(codexHome: home), .ours(userLines: []))
  }

  /// ⟲ A launch that ran out of time says so in the state, until the file answers.
  func testALaunchTimeoutReachesTheStatus() throws {
    let store = store()
    store.noteLaunchTimeout(codexHome: home)
    XCTAssertEqual(store.state(codexHome: home), .unwritable("Corc's check of this folder took too long."))
    XCTAssertTrue(launch(store))
    XCTAssertEqual(store.state(codexHome: home), .ours(userLines: []))
  }

  /// ⟲ Mutant "one lock for every folder" (review-cx2 item 9): a folder that hangs stalls only itself. The other folder's
  /// state answers while the first is stuck in its write.
  func testAStuckFolderDoesNotStallAnother() throws {
    let other = try folder("other-home")
    let inWrite = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    var operations = CodexMessageToolsProfileStore.FileOperations()
    operations.beforePlacing = {
      inWrite.signal()
      _ = release.wait(timeout: .now() + 10)
    }
    let store = store(operations)
    let home = home
    let parts = Self.toolParts
    let stuck = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
      _ = store.prepareLaunch(parts, codexHome: home)
      stuck.signal()
    }
    XCTAssertEqual(inWrite.wait(timeout: .now() + 5), .success)
    defer {
      release.signal()
      _ = stuck.wait(timeout: .now() + 5)
    }
    let answer = BoundedWork.run(timeout: 2) { store.state(codexHome: other) }
    XCTAssertEqual(answer, .notWritten, "the other folder answered while the first was stuck")
  }

  /// ⟲ A flush that fails stops the write: no file, no temporary file, no record (`hand-rolled-atomic-save-needs-fsync`).
  func testAFailedFlushLeavesNothing() throws {
    var operations = CodexMessageToolsProfileStore.FileOperations()
    operations.flush = { _ in
      errno = EIO
      return false
    }
    let store = store(operations)
    XCTAssertFalse(launch(store))
    XCTAssertEqual(try listing(home), [])
    XCTAssertEqual(try listing(data), [])
    guard case .unwritable = store.addAgain(codexHome: home, codexWritesEnabled: true, testHome: nil) else {
      return XCTFail("the state must read unwritable")
    }
    XCTAssertEqual(try listing(home), [])
  }

  /// ⟲ A folder Corc can't write in: the launch falls back, and tries again next time. It never makes a missing folder.
  func testAFolderCorcCantWriteInFallsBack() throws {
    let store = store()
    chmod(home, 0o500)
    defer { chmod(home, 0o700) }
    XCTAssertFalse(launch(store))
    XCTAssertEqual(try listing(data), [], "a failed write records nothing")
    chmod(home, 0o700)
    XCTAssertTrue(launch(store), "the next launch tries again")
    let gone = home + "/no-such-folder"
    XCTAssertFalse(store.prepareLaunch(Self.toolParts, codexHome: gone).passesCodexProfile)
    XCTAssertFalse(FileManager.default.fileExists(atPath: gone))
  }

  /// ⟲ A record that can't be saved takes the new file away: with no record, the user's later delete would read as
  /// "never written" and the file would come back.
  func testARecordThatCantBeSavedLeavesNoFile() throws {
    var operations = CodexMessageToolsProfileStore.FileOperations()
    operations.writeRecord = { _, _ in false }
    let store = store(operations)
    XCTAssertFalse(launch(store))
    XCTAssertEqual(try listing(home), [])
    guard case .unwritable = store.addAgain(codexHome: home, codexWritesEnabled: true, testHome: nil) else {
      return XCTFail("the state must read unwritable")
    }
    XCTAssertEqual(try listing(home), [])
  }

  /// ⟲ Mutant "a plain unlink when the record fails" (review-cx2-d1 item 1, data loss): a Codex save that lands while the
  /// record fails is kept. The new file comes back with the user's line, and the launch reads what is there.
  func testACodexSaveWhileTheRecordFailsIsKept() throws {
    let path = file
    var operations = CodexMessageToolsProfileStore.FileOperations()
    operations.writeRecord = { _, _ in
      Self.codexSaves("model = \"mine\"", at: path)
      return false
    }
    XCTAssertTrue(launch(store(operations)), "the file is there, and it reads as Corc's")
    XCTAssertEqual(
      contents(path).map { String(decoding: $0, as: UTF8.self) }, "model = \"mine\"\n" + CodexMessageToolsProfile.contents)
    XCTAssertEqual(try listing(home), [CodexMessageToolsProfile.fileName], "no aside file left")
  }

  /// ⟲ A file of Corc's with no record (a crash, a moved data folder) gets its record back at the next launch, so the
  /// user's later delete still counts.
  func testCorcsFileWithNoRecordGetsItBack() throws {
    FileManager.default.createFile(atPath: file, contents: stub)
    let store = store()
    XCTAssertTrue(launch(store))
    try FileManager.default.removeItem(atPath: file)
    XCTAssertEqual(store.state(codexHome: home), .removedByUser)
    XCTAssertFalse(launch(store))
    XCTAssertFalse(FileManager.default.fileExists(atPath: file))
  }

  /// ⟲ Two Codex folders keep their own words in one record.
  func testEachCodexFolderHasItsOwnWord() throws {
    let other = try folder("other-home")
    let store = store()
    XCTAssertTrue(launch(store))
    XCTAssertTrue(store.prepareLaunch(Self.toolParts, codexHome: other).passesCodexProfile)
    try FileManager.default.removeItem(atPath: file)
    XCTAssertEqual(store.state(codexHome: home), .removedByUser)
    XCTAssertEqual(store.state(codexHome: other), .ours(userLines: []))
  }

  // MARK: The record can't be read

  /// ⟲ A record Corc can't read can't tell a deleted file from a new one: no write, the `-c` form, and the status says so.
  func testARecordCorcCantReadWritesNothing() throws {
    try write("not json", to: recordFile)
    let store = store()
    XCTAssertFalse(launch(store))
    XCTAssertEqual(try listing(home), [])
    guard case .unwritable(let why) = store.state(codexHome: home) else { return XCTFail("must read unwritable") }
    XCTAssertTrue(why.contains("won't write the file by itself"), why)
    // The owner's click recovers: it says what to do with this folder, and the record is whole again.
    XCTAssertEqual(store.addAgain(codexHome: home, codexWritesEnabled: true, testHome: nil), .ours(userLines: []))
    XCTAssertEqual(store.state(codexHome: home), .ours(userLines: []))
  }

  /// ⟲ Mutants "the copy aside gone", "the note that it forgot gone" (review-cx2 item 7): a click on one folder replaces a
  /// record Corc can't read, keeps its old bytes beside it, and the OTHER folder, whose word was in those bytes, still
  /// reads as unknown: its launch writes nothing, with no click.
  func testACorruptRecordKeepsItsBytesAndEveryOtherFolderStaysClosed() throws {
    let other = try folder("other-home")
    let store = store()
    XCTAssertTrue(store.prepareLaunch(Self.toolParts, codexHome: other).passesCodexProfile)
    XCTAssertEqual(store.remove(codexHome: other), .removed)
    try write("not json", to: recordFile)
    XCTAssertEqual(store.addAgain(codexHome: home, codexWritesEnabled: true, testHome: nil), .ours(userLines: []))
    let kept = try listing(data).filter { $0.hasPrefix("codex-message-tools-file.json.unreadable-") }
    XCTAssertEqual(kept.count, 1, "the old bytes stay beside the record")
    XCTAssertEqual(contents(data + "/" + (try XCTUnwrap(kept.first))), Data("not json".utf8))
    XCTAssertFalse(store.prepareLaunch(Self.toolParts, codexHome: other).passesCodexProfile)
    XCTAssertEqual(try listing(other), [], "no launch writes the file with no click")
    guard case .unwritable(let why) = store.state(codexHome: other) else { return XCTFail("must say it can't tell") }
    XCTAssertTrue(why.contains("lost its older notes"), why)
    XCTAssertFalse(why.contains("can't read"), "the record reads: it is the older words that are gone")
    XCTAssertEqual(store.addAgain(codexHome: other, codexWritesEnabled: true, testHome: nil), .ours(userLines: []))
  }

  /// ⟲ Remove on one folder with a corrupt record keeps the old bytes too, and the other folder stays closed.
  func testRemoveWithACorruptRecordKeepsItsBytes() throws {
    let other = try folder("other-home")
    FileManager.default.createFile(atPath: file, contents: stub)
    try write("not json", to: recordFile)
    let store = store()
    XCTAssertEqual(store.remove(codexHome: home), .removed)
    XCTAssertEqual(try listing(data).filter { $0.hasPrefix("codex-message-tools-file.json.unreadable-") }.count, 1)
    XCTAssertFalse(store.prepareLaunch(Self.toolParts, codexHome: other).passesCodexProfile)
    XCTAssertEqual(try listing(other), [])
  }

  /// ⟲ Mutant "the folder's identity ignored" (review-cx2 item 6): a Codex folder replaced at the same path starts over.
  /// Nobody removed a file from it.
  func testAReplacedCodexFolderStartsOver() throws {
    let store = store()
    XCTAssertTrue(launch(store))
    XCTAssertEqual(store.remove(codexHome: home), .removed)
    XCTAssertEqual(store.state(codexHome: home), .removedByUser)
    try FileManager.default.moveItem(atPath: home, toPath: home + "-old")
    made.append(home + "-old")
    try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: false)
    XCTAssertEqual(store.state(codexHome: home), .notWritten)
    XCTAssertTrue(launch(store))
  }

  /// ⟲ A launch never replaces a record it can't read, or it could forget another Codex folder's removed file. Corc's
  /// file still reads as Corc's, and the launch uses it.
  func testALaunchLeavesARecordItCantRead() throws {
    FileManager.default.createFile(atPath: file, contents: stub)
    try write("not json", to: recordFile)
    XCTAssertTrue(launch(store()))
    XCTAssertEqual(contents(recordFile), Data("not json".utf8))
  }

  /// ⟲ A write's reason reads as a sentence in the status line.
  func testAWritesReasonIsASentence() throws {
    let store = store()
    chmod(home, 0o500)
    defer { chmod(home, 0o700) }
    XCTAssertEqual(store.addAgain(codexHome: home, codexWritesEnabled: true, testHome: nil), .unwritable("Permission denied."))
  }

  /// ⟲ Mutant "the words don't name it" (review-cx2-d1 item 5): a link or a folder at the record's path fails every click,
  /// so the words say where it is and what to do.
  func testALinkOrAFolderAtTheRecordsPathIsNamed() throws {
    let target = outside + "/record-target"
    FileManager.default.createFile(atPath: target, contents: Data("{}".utf8))
    try FileManager.default.createSymbolicLink(atPath: recordFile, withDestinationPath: target)
    let store = store()
    for answer in [store.state(codexHome: home), store.addAgain(codexHome: home, codexWritesEnabled: true, testHome: nil)] {
      guard case .unwritable(let why) = answer else { return XCTFail("must read unwritable: \(answer)") }
      XCTAssertTrue(why.contains(recordFile), why)
      XCTAssertTrue(why.contains("something other than a file"), why)
    }
    XCTAssertEqual(try listing(home), [], "the click took its file away again")
    try FileManager.default.removeItem(atPath: recordFile)
    try FileManager.default.createDirectory(atPath: recordFile, withIntermediateDirectories: false)
    guard case .unwritable(let why) = store.state(codexHome: home) else { return XCTFail("must read unwritable") }
    XCTAssertTrue(why.contains(recordFile), why)
    FileManager.default.createFile(atPath: file, contents: stub)
    guard case .failed(let refusal) = store.remove(codexHome: home) else { return XCTFail("Remove must fail") }
    XCTAssertTrue(refusal.contains(recordFile), refusal)
    XCTAssertEqual(contents(file), stub)
  }

  /// ⟲ A record that reads but can't be parsed, or can't be saved: the words name it too.
  func testARecordThatCantBeReadOrSavedIsNamed() throws {
    try write("not json", to: recordFile)
    guard case .unwritable(let why) = store().state(codexHome: home) else { return XCTFail("must read unwritable") }
    XCTAssertTrue(why.contains(recordFile) && why.contains("won't write the file by itself"), why)
    try FileManager.default.removeItem(atPath: recordFile)
    var operations = CodexMessageToolsProfileStore.FileOperations()
    operations.writeRecord = { _, _ in false }
    guard case .unwritable(let saved) = store(operations).addAgain(codexHome: home, codexWritesEnabled: true, testHome: nil) else {
      return XCTFail("must read unwritable")
    }
    XCTAssertTrue(saved.contains(recordFile) && saved.contains("can't save"), saved)
  }

  /// ⟲ Mutant "no folder flush" (review-cx2-d1 item 4): the record's rename is flushed in its folder, after the rename, or a
  /// power loss after Remove could read as "never written" and write the file back. The real `fsync` can't be seen from a
  /// test, so the seam shows the call, its folder and its order.
  func testTheRecordsRenameFlushesItsFolderAfterTheRename() throws {
    var flushed: [String] = []
    var bytesAtFlush: Data?
    let path = recordFile
    XCTAssertTrue(
      CodexMessageToolsProfileStore.replaceRecord(Data("new".utf8), path) { folder in
        flushed.append(folder)
        bytesAtFlush = FileManager.default.contents(atPath: path)
      })
    XCTAssertEqual(flushed, [data])
    XCTAssertEqual(bytesAtFlush, Data("new".utf8), "the rename came first")
  }

  /// ⟲ A record that is a link is never followed or replaced.
  func testARecordThatIsALinkIsNeverReplaced() throws {
    let target = outside + "/record-target"
    FileManager.default.createFile(atPath: target, contents: Data("{}".utf8))
    try FileManager.default.createSymbolicLink(atPath: recordFile, withDestinationPath: target)
    XCTAssertFalse(launch(store()))
    XCTAssertEqual(contents(target), Data("{}".utf8))
    XCTAssertEqual(try listing(home), [])
  }

  // MARK: Gone, by the user's hand

  /// ⟲ D4: the user deleted the file: never written again, and every launch keeps the tools the old way.
  func testAFileTheUserDeletedIsNeverWrittenAgain() throws {
    let store = store()
    XCTAssertTrue(launch(store))
    try FileManager.default.removeItem(atPath: file)
    XCTAssertEqual(store.state(codexHome: home), .removedByUser)
    for _ in 0..<3 {
      XCTAssertFalse(launch(store))
      XCTAssertEqual(try listing(home), [])
    }
  }

  /// ⟲ Add the File Again is the only way back, and it needs the gate (D1).
  func testAddTheFileAgainBringsItBack() throws {
    let store = store()
    XCTAssertTrue(launch(store))
    try FileManager.default.removeItem(atPath: file)
    XCTAssertEqual(store.addAgain(codexHome: home, codexWritesEnabled: true, testHome: nil), .ours(userLines: []))
    XCTAssertEqual(contents(file), stub)
    XCTAssertTrue(launch(store))
  }

  /// ⟲ Mutant "the flag-off write" (D1), the owner's click: with automation off and no test home, Add writes nothing. A
  /// Debug test-home run may.
  func testAddTheFileAgainWritesNothingWithAutomationOff() throws {
    let store = store()
    XCTAssertEqual(store.addAgain(codexHome: home, codexWritesEnabled: false, testHome: nil), .notWritten)
    XCTAssertEqual(try listing(home), [])
    XCTAssertEqual(try listing(data), [])
    XCTAssertEqual(store.addAgain(codexHome: home, codexWritesEnabled: false, testHome: home), .ours(userLines: []))
    XCTAssertEqual(contents(file), stub)
  }

  // MARK: Remove

  /// ⟲ Remove deletes Corc's file, with Codex's bookkeeping in it; the record says so, and it isn't written again.
  func testRemoveDeletesOursAndItStaysGone() throws {
    let store = store()
    XCTAssertTrue(launch(store))
    let handle = try XCTUnwrap(FileHandle(forWritingAtPath: file))
    try handle.seekToEnd()
    try handle.write(contentsOf: Data("\n[tui]\nscreen_reader_detection_done = true\n\n[tui.model_availability_nux]\n\"gpt-6-sol\" = 1\n".utf8))
    try handle.close()
    XCTAssertEqual(store.remove(codexHome: home), .removed)
    XCTAssertEqual(try listing(home), [])
    XCTAssertEqual(store.state(codexHome: home), .removedByUser)
    XCTAssertFalse(launch(store))
    XCTAssertEqual(try listing(home), [])
  }

  /// ⟲ Mutant "Remove deleting a file with a user line" (A13, G2): it refuses, says exactly what is there, and changes
  /// nothing.
  func testRemoveRefusesWhileTheFileHoldsTheUsersLines() throws {
    let store = store()
    XCTAssertTrue(launch(store))
    let text = "model = \"gpt-6.1-sol\"\n" + CodexMessageToolsProfile.contents
      + "\n[projects.\"/private/tmp/r\"]\ntrust_level = \"trusted\"\n"
    try write(text, to: file)
    XCTAssertEqual(
      store.remove(codexHome: home),
      .refused(userLines: ["model = \"gpt-6.1-sol\"", "[projects.\"/private/tmp/r\"]", "trust_level = \"trusted\""]))
    XCTAssertEqual(contents(file), Data(text.utf8))
    XCTAssertEqual(store.state(codexHome: home), .ours(userLines: ["model = \"gpt-6.1-sol\"", "[projects.\"/private/tmp/r\"]", "trust_level = \"trusted\""]))
    XCTAssertTrue(launch(store), "the launch keeps using it")
  }

  /// ⟲ Remove deletes only state `ours`: a file that isn't Corc's stays, and "nothing there" is said.
  func testRemoveLeavesEveryOtherState() throws {
    let store = store()
    XCTAssertEqual(store.remove(codexHome: home), .nothingThere)
    XCTAssertEqual(try listing(data), [], "no record for nothing")
    try write("theirs = 1\n", to: file)
    XCTAssertEqual(store.remove(codexHome: home), .notOurs)
    XCTAssertEqual(contents(file), Data("theirs = 1\n".utf8))
  }

  /// ⟲ A record that can't be saved stops Remove: the file stays, or Corc would write it back.
  func testRemoveWithNoRecordChangesNothing() throws {
    XCTAssertTrue(launch(store()))
    var operations = CodexMessageToolsProfileStore.FileOperations()
    operations.writeRecord = { _, _ in false }
    guard case .failed = store(operations).remove(codexHome: home) else { return XCTFail("must fail") }
    XCTAssertEqual(contents(file), stub)
  }

  // MARK: Remove's window (review-cx2 item 1, data loss)

  /// A Codex save, as `/model` makes it: the file read, its lines added, a new file renamed over the name.
  private static func codexSaves(_ line: String, at path: String) {
    let text = (FileManager.default.contents(atPath: path).map { String(decoding: $0, as: UTF8.self) } ?? "")
    let temporary = path + ".codex-save"
    FileManager.default.createFile(atPath: temporary, contents: Data((line + "\n" + text).utf8))
    rename(temporary, path)
  }

  /// ⟲ Mutant "the aside file's bytes aren't read" (the reviewer's M36): a Codex save during the record's own save (its
  /// flush and rename) lands before the file moves. Remove reads the file it moved, puts it back, says what is there, and
  /// the record goes back too. Nothing is lost.
  func testACodexSaveDuringTheRecordsSaveIsKept() throws {
    XCTAssertTrue(launch(store()))
    let path = file
    var operations = CodexMessageToolsProfileStore.FileOperations()
    // Only the first save: the one that says `removed`.
    operations.writeRecord = { bytes, record in
      if String(decoding: bytes, as: UTF8.self).contains("\"removed\"") { Self.codexSaves("model = \"mine\"", at: path) }
      return CodexMessageToolsProfileStore.replaceRecord(bytes, record)
    }
    let store = store(operations)
    XCTAssertEqual(store.remove(codexHome: home), .refused(userLines: ["model = \"mine\""]))
    XCTAssertEqual(contents(path).map { String(decoding: $0, as: UTF8.self) }, "model = \"mine\"\n" + CodexMessageToolsProfile.contents)
    XCTAssertEqual(try listing(home), [CodexMessageToolsProfile.fileName], "no aside file left")
    XCTAssertEqual(store.state(codexHome: home), .ours(userLines: ["model = \"mine\""]))
  }

  /// ⟲ The same for a save right before the move, through the hook, and the record says `written` again.
  func testACodexSaveBeforeTheMoveIsKeptAndTheRecordGoesBack() throws {
    XCTAssertTrue(launch(store()))
    let path = file
    var operations = CodexMessageToolsProfileStore.FileOperations()
    operations.beforeAside = { Self.codexSaves("model = \"mine\"", at: path) }
    let store = store(operations)
    XCTAssertEqual(store.remove(codexHome: home), .refused(userLines: ["model = \"mine\""]))
    let record = String(decoding: try XCTUnwrap(contents(recordFile)), as: UTF8.self)
    XCTAssertTrue(record.contains("\"written\""), record)
    XCTAssertFalse(record.contains("\"removed\""), record)
  }

  /// ⟲ A file replaced by something else before the move: it comes back, and it isn't Corc's. A link comes back as a link.
  func testAFileThatStoppedBeingOursBeforeTheMoveComesBack() throws {
    XCTAssertTrue(launch(store()))
    let path = file
    let target = outside + "/target"
    FileManager.default.createFile(atPath: target, contents: stub)
    var operations = CodexMessageToolsProfileStore.FileOperations()
    operations.beforeAside = {
      unlink(path)
      symlink(target, path)
    }
    XCTAssertEqual(store(operations).remove(codexHome: home), .notOurs)
    XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: path), target)
    XCTAssertEqual(contents(target), stub)
    XCTAssertEqual(try listing(home), [CodexMessageToolsProfile.fileName])
  }

  /// ⟲ A new file while Corc's is aside: Corc's clean one goes, the new one stays untouched, and Corc says so.
  func testANewFileWhileAsideStaysAndCorcSaysSo() throws {
    XCTAssertTrue(launch(store()))
    let path = file
    let theirs = Data("model = \"new\"\n".utf8)
    var operations = CodexMessageToolsProfileStore.FileOperations()
    operations.afterAside = { FileManager.default.createFile(atPath: path, contents: theirs) }
    let store = store(operations)
    XCTAssertEqual(store.remove(codexHome: home), .removedAndNewFileAppeared)
    XCTAssertEqual(contents(path), theirs)
    XCTAssertEqual(try listing(home), [CodexMessageToolsProfile.fileName], "the clean file went")
    XCTAssertEqual(store.state(codexHome: home), .notOurs)
  }

  /// ⟲ Mutant "a plain rename when it puts the file back": lines in the file AND a new file at the name. Neither is touched:
  /// the lines stay aside, Corc says where, and the file names them for Settings. No sweep ever takes them.
  func testLinesAsideAndANewFileBothStay() throws {
    XCTAssertTrue(launch(store()))
    let path = file
    let theirs = Data("model = \"new\"\n".utf8)
    var operations = CodexMessageToolsProfileStore.FileOperations()
    operations.beforeAside = { Self.codexSaves("model = \"mine\"", at: path) }
    operations.afterAside = { FileManager.default.createFile(atPath: path, contents: theirs) }
    let store = store(operations)
    guard case .setAside(let aside, let lines) = store.remove(codexHome: home) else {
      return XCTFail("both files must stay, and Corc must say where")
    }
    XCTAssertEqual(lines, ["model = \"mine\""])
    XCTAssertEqual(contents(path), theirs)
    XCTAssertEqual(contents(aside).map { String(decoding: $0, as: UTF8.self) }, "model = \"mine\"\n" + CodexMessageToolsProfile.contents)
    XCTAssertEqual(store.setAsideFiles(codexHome: home), [aside])
  }

  /// ⟲ Mutants "the first check gone": a plain refusal stops at the first read. The aside read would catch it too, but the
  /// file must not move and the record must not change when nothing has happened.
  func testARefusalNeverMovesTheFileOrTouchesTheRecord() throws {
    XCTAssertTrue(launch(store()))
    let recordBefore = contents(recordFile)
    let moved = Locked(false)
    var operations = CodexMessageToolsProfileStore.FileOperations()
    operations.beforeAside = { moved.set(true) }
    let store = store(operations)
    let lines = "model = \"mine\"\n" + CodexMessageToolsProfile.contents
    try write(lines, to: file)
    XCTAssertEqual(store.remove(codexHome: home), .refused(userLines: ["model = \"mine\""]))
    XCTAssertFalse(moved.value, "a refusal never starts the move")
    XCTAssertEqual(contents(recordFile), recordBefore, "a refusal leaves the record")
    try write("theirs = 1\n", to: file)
    XCTAssertEqual(store.remove(codexHome: home), .notOurs)
    XCTAssertFalse(moved.value, "a file that isn't Corc's never moves")
    XCTAssertEqual(contents(recordFile), recordBefore, "and the record stays")
  }

  /// ⟲ Mutant "any rename failure reads as set aside" (review-cx2-d1 item 2): with a clean file and a folder gone read-only,
  /// no new file took the name and the file held no lines. Remove says what failed and names where the file is.
  func testAPutBackThatFailsSaysWhatHappenedAndWhere() throws {
    XCTAssertTrue(launch(store()))
    let home = home
    var operations = CodexMessageToolsProfileStore.FileOperations()
    operations.afterAside = { chmod(home, 0o500) }
    let store = store(operations)
    let removal = store.remove(codexHome: home)
    chmod(home, 0o700)
    guard case .failed(let why) = removal else { return XCTFail("must fail plainly: \(removal)") }
    let asides = try listing(home).filter { CodexMessageToolsProfileStore.temporaryKind(of: $0) == .aside }
    XCTAssertEqual(asides.count, 1, "the file stays aside, whole")
    XCTAssertTrue(why.contains(home + "/" + (try XCTUnwrap(asides.first))), why)
    XCTAssertTrue(why.contains("Permission denied."), why)
    XCTAssertFalse(why.contains("held lines"), why)
    XCTAssertEqual(contents(home + "/" + (try XCTUnwrap(asides.first))), stub)
  }

  /// ⟲ The move itself fails: a read-only folder. The file stays and the record goes back.
  func testAMoveThatFailsChangesNothing() throws {
    XCTAssertTrue(launch(store()))
    let store = store()
    chmod(home, 0o500)
    defer { chmod(home, 0o700) }
    XCTAssertEqual(store.remove(codexHome: home), .failed("Permission denied."))
    XCTAssertEqual(contents(file), stub)
    XCTAssertEqual(store.state(codexHome: home), .ours(userLines: []))
    let record = String(decoding: try XCTUnwrap(contents(recordFile)), as: UTF8.self)
    XCTAssertTrue(record.contains("\"written\""), record)
  }

  /// ⟲ Gone before the move: nothing to do, and the record already says so.
  func testAFileGoneBeforeTheMoveIsRemoved() throws {
    XCTAssertTrue(launch(store()))
    let path = file
    var operations = CodexMessageToolsProfileStore.FileOperations()
    operations.beforeAside = { unlink(path) }
    let store = store(operations)
    XCTAssertEqual(store.remove(codexHome: home), .removed)
    XCTAssertEqual(store.state(codexHome: home), .removedByUser)
  }

  /// ⟲ Each shape Corc can't prove is Codex's: Remove refuses, and the bytes stay (review-cx2 item 2).
  func testRemoveRefusesEveryShapeItCantProve() throws {
    let store = store()
    let base = CodexMessageToolsProfile.contents
    let shapes: [(String, CodexProfileRemoval)] = [
      (base + "\n[tui] # my note\n", .refused(userLines: ["[tui] # my note"])),
      (base + "\n[tui]\nscreen_reader_detection_done = true # keep me\n", .refused(userLines: ["screen_reader_detection_done = true # keep me"])),
      (base + "\n[tui]\nscreen_reader_detection_done = \"my note\"\n", .refused(userLines: ["screen_reader_detection_done = \"my note\""])),
      (base.replacingOccurrences(of: "[mcp_servers.commandos]", with: "[mcp_servers.commandos] # my note"), .notOurs),
      (base + "\n[tui.model_availability_nux]\nmy_setting = \"value\"\n", .refused(userLines: ["my_setting = \"value\""])),
      (base + "\n[tui.model_availability_nux]\nessay = \"\"\"\nwords\n\"\"\"\n", .refused(userLines: ["essay = \"\"\""])),
      (base + "\n[tui.model_availability_nux]\nx = { token = \"abc\" }\n", .refused(userLines: ["x = { token = \"abc\" }"])),
      (base + "\n[tui.model_availability_nux]\nlist = [\n  \"a\",\n]\n", .refused(userLines: ["list = ["])),
    ]
    for (text, outcome) in shapes {
      try write(text, to: file)
      XCTAssertEqual(store.remove(codexHome: home), outcome, text)
      XCTAssertEqual(contents(file), Data(text.utf8), text)
    }
  }

  // MARK: Leftovers (review-cx2 item 8)

  private func leftover(_ name: String, _ bytes: Data) -> String {
    let path = home + "/" + name
    FileManager.default.createFile(atPath: path, contents: bytes)
    return path
  }

  private func laterStore() -> CodexMessageToolsProfileStore {
    var operations = CodexMessageToolsProfileStore.FileOperations()
    operations.now = { Date().addingTimeInterval(CodexMessageToolsProfileStore.sweepAge + 60) }
    return store(operations)
  }

  /// ⟲ Mutants "the pattern loosened", "a link swept", "any age": a sweep takes only Corc's exact temporary names, regular
  /// files, past their age. Every neighbor stays.
  func testASweepTakesOnlyCorcsOwnOldTemporaryFiles() throws {
    let uuid = UUID().uuidString
    let write = leftover(".corc-message-tools-\(uuid).tmp", Data("partial".utf8))
    let aside = leftover(".corc-message-tools-aside-\(UUID().uuidString).tmp", stub)
    let neighbors = [
      ".corc-message-tools-notauuid.tmp", "corc-message-tools-\(uuid).tmp", ".corc-message-tools-\(uuid).tmpx",
      ".corc-message-tools-\(UUID().uuidString.lowercased()).tmp", ".corc-message-tools-aside-notauuid.tmp", ".other-\(uuid).tmp",
      "config.toml",
    ].map { leftover($0, Data("keep\n".utf8)) }
    let target = outside + "/keep"
    FileManager.default.createFile(atPath: target, contents: stub)
    let link = home + "/.corc-message-tools-\(UUID().uuidString).tmp"
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: target)
    let folder = home + "/.corc-message-tools-\(UUID().uuidString).tmp"
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: false)
    XCTAssertTrue(laterStore().prepareLaunch(Self.toolParts, codexHome: home).passesCodexProfile)
    XCTAssertFalse(FileManager.default.fileExists(atPath: write), "a crash's write file goes")
    XCTAssertFalse(FileManager.default.fileExists(atPath: aside), "a clean aside file goes")
    for path in neighbors { XCTAssertEqual(contents(path), Data("keep\n".utf8), path) }
    XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link), target, "a link stays")
    XCTAssertEqual(contents(target), stub, "nothing followed it")
    XCTAssertTrue(FileManager.default.fileExists(atPath: folder), "a folder stays")
  }

  /// ⟲ Mutant "no sweep at a launch" (review-cx2-d1 item 3): a crash during Remove leaves a clean aside file and reads
  /// `removedByUser`, where no write and no Remove button would come. A launch with the tools sweeps it, by the same rules:
  /// a neighbor stays. A launch without the tools touches nothing (D1).
  func testALaunchSweepsACleanAsideFileAfterACrash() throws {
    XCTAssertTrue(launch(store()))
    XCTAssertEqual(store().remove(codexHome: home), .removed)
    let aside = leftover(".corc-message-tools-aside-\(UUID().uuidString).tmp", stub)
    let neighbor = leftover(".corc-message-tools-aside-notauuid.tmp", Data("keep\n".utf8))
    let store = laterStore()
    XCTAssertEqual(store.state(codexHome: home), .removedByUser)
    var noTools = Self.toolParts
    noTools.messages = false
    XCTAssertFalse(store.prepareLaunch(noTools, codexHome: home).passesCodexProfile)
    XCTAssertTrue(FileManager.default.fileExists(atPath: aside), "no tools: nothing is touched")
    XCTAssertFalse(launch(store))
    XCTAssertFalse(FileManager.default.fileExists(atPath: aside), "the clean aside file went")
    XCTAssertEqual(contents(neighbor), Data("keep\n".utf8))
    XCTAssertFalse(FileManager.default.fileExists(atPath: file), "and the file isn't written back")
  }

  /// ⟲ A file younger than the age stays: another Corc may be writing it.
  func testASweepLeavesAYoungFile() throws {
    let young = leftover(".corc-message-tools-\(UUID().uuidString).tmp", Data("partial".utf8))
    XCTAssertTrue(launch(store()))
    XCTAssertEqual(contents(young), Data("partial".utf8))
  }

  /// ⟲ Mutant "the aside file's lines swept": an aside file holding anything but Corc's bytes is never swept, at any age,
  /// and Settings can name it. Remove sweeps too.
  func testAnAsideFileWithLinesIsNeverSweptAndIsNamed() throws {
    let aside = leftover(".corc-message-tools-aside-\(UUID().uuidString).tmp", Data("model = \"mine\"\n".utf8) + stub)
    let store = laterStore()
    XCTAssertTrue(store.prepareLaunch(Self.toolParts, codexHome: home).passesCodexProfile)
    XCTAssertEqual(store.remove(codexHome: home), .removed)
    XCTAssertTrue(FileManager.default.fileExists(atPath: aside))
    XCTAssertEqual(store.setAsideFiles(codexHome: home), [aside])
    let clean = leftover(".corc-message-tools-aside-\(UUID().uuidString).tmp", stub)
    XCTAssertEqual(store.setAsideFiles(codexHome: home), [aside], "a clean one isn't named")
    XCTAssertEqual(store.remove(codexHome: home), .nothingThere)
    XCTAssertFalse(FileManager.default.fileExists(atPath: clean), "Remove sweeps a clean one")
  }

  /// The exact pattern.
  func testTheTemporaryNames() {
    let uuid = UUID().uuidString
    XCTAssertEqual(CodexMessageToolsProfileStore.temporaryKind(of: ".corc-message-tools-\(uuid).tmp"), .write)
    XCTAssertEqual(CodexMessageToolsProfileStore.temporaryKind(of: ".corc-message-tools-aside-\(uuid).tmp"), .aside)
    for name in ["", ".tmp", ".corc-message-tools-.tmp", "corc-message-tools.config.toml", ".corc-message-tools-aside-.tmp"] {
      XCTAssertNil(CodexMessageToolsProfileStore.temporaryKind(of: name), name)
    }
  }

  // MARK: The launch's gate

  /// ⟲ The gate: only a launch with the tools writes or passes anything, whatever the parts asked. `codexHome` nil (no
  /// account home) writes nothing.
  func testOnlyALaunchWithTheToolsWrites() throws {
    let store = store()
    var parts = Self.toolParts
    parts.codexProfile = true
    parts.writes = false
    let off = store.prepareLaunch(parts, codexHome: home)
    XCTAssertFalse(off.codexProfile)
    XCTAssertFalse(off.passesCodexProfile)
    parts.writes = true
    parts.messages = false
    XCTAssertFalse(store.prepareLaunch(parts, codexHome: home).codexProfile)
    XCTAssertEqual(try listing(home), [])
    XCTAssertEqual(try listing(data), [])
    parts.messages = true
    XCTAssertFalse(store.prepareLaunch(parts, codexHome: nil).codexProfile)
    XCTAssertEqual(try listing(home), [])
  }
}

/// A value a hook can set from any thread.
private final class Locked<Value: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: Value

  init(_ value: Value) {
    stored = value
  }

  var value: Value { lock.withLock { stored } }

  func set(_ value: Value) {
    lock.withLock { stored = value }
  }
}
