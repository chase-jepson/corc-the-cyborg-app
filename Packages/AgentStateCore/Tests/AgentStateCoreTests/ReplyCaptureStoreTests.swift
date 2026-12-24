import Darwin
import Foundation
import XCTest

@testable import AgentStateCore

/// The kept replies (`agents/<id>/replies/`, MUST-2): private modes, one read, hard bounds, and nothing but the
/// reply the helper wrote is ever handed to the app.
final class ReplyCaptureStoreTests: XCTestCase {
  private var scratch: Scratch!
  private var layout: AgentDataLayout!
  private let agent = AgentID()
  private let first = Generation.first
  private let token = "0123456789abcdef0123456789abcdef"

  override func setUpWithError() throws {
    scratch = try Scratch()
    layout = try AgentDataLayout(dataFolder: scratch.folder("data"))
    try layout.makeAgentFolders(agent)
  }

  override func tearDown() {
    scratch?.remove()
    super.tearDown()
  }

  private var store: ReplyCaptureStore { ReplyCaptureStore(layout: layout, agent: agent) }
  private var folder: URL { layout.repliesFolder(agent) }

  private func names() -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
  }

  private func file(_ token: String, generation: Generation = .first) -> URL {
    folder.appendingPathComponent(ReplyCaptureStore.fileName(generation, token), isDirectory: false)
  }

  /// The n-th test token: 32 lowercase hex digits.
  private func token(_ number: Int) -> String {
    String(format: "%032llx", UInt64(number))
  }

  private func age(_ url: URL, seconds: TimeInterval, now: Date = Date()) throws {
    try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-seconds)], ofItemAtPath: url.path)
  }

  // MARK: Keep and take

  /// ⟲ A kept reply is one 0600 file in the agent's 0700 folder, named by its generation and token, with no
  /// temporary file left; the app takes it once, whole, and the file is gone.
  func testAKeptReplyIsAPrivateFileTakenOnce() throws {
    let reply = bytes(String(repeating: "handoff line\n", count: 200))

    XCTAssertEqual(store.keep(reply, generation: first, token: token), token)

    XCTAssertEqual(names(), ["1-\(token).reply"])
    XCTAssertEqual(permissions(of: file(token)), 0o600)
    XCTAssertEqual(permissions(of: folder), 0o700)
    XCTAssertEqual(store.take(token, generation: first), reply)
    XCTAssertEqual(names(), [], "a taken reply is removed")
    XCTAssertNil(store.take(token, generation: first), "it is read once")
  }

  /// ⟲ The mode is 0600 whatever the process umask says.
  func testTheFileModeIgnoresTheUmask() throws {
    let before = umask(0o277)
    defer { umask(before) }

    XCTAssertEqual(store.keep(bytes("reply"), generation: first, token: token), token)

    XCTAssertEqual(permissions(of: file(token)), 0o600)
  }

  /// ⟲ A reply over the cap is not kept, and leaves nothing behind; one of exactly the cap is.
  func testAReplyOverTheCapIsNotKept() throws {
    let tooBig = Data(repeating: 0x61, count: ReplyCaptureStore.maximumBytes + 1)

    XCTAssertNil(store.keep(tooBig, generation: first, token: token))
    XCTAssertEqual(names(), [])
    XCTAssertNil(store.keep(Data(), generation: first, token: token), "no reply, no file")

    let largest = Data(repeating: 0x61, count: ReplyCaptureStore.maximumBytes)
    XCTAssertEqual(store.keep(largest, generation: first, token: token), token)
    XCTAssertEqual(store.take(token, generation: first), largest)
  }

  /// ⟲ A second reply never takes a kept one's name: the first stays as it was, and no temporary file is left.
  func testAKeptReplyIsNeverReplaced() throws {
    XCTAssertEqual(store.keep(bytes("the first"), generation: first, token: token), token)

    XCTAssertNil(store.keep(bytes("the second"), generation: first, token: token))

    XCTAssertEqual(names(), ["1-\(token).reply"])
    XCTAssertEqual(store.take(token, generation: first), bytes("the first"))
  }

  /// ⟲ A token is 32 lowercase hex digits and nothing else: it is part of a file name.
  func testOnlyATokenNamesAFile() throws {
    let made = ReplyCaptureStore.makeToken()
    XCTAssertTrue(ReplyCaptureStore.isToken(made), made)
    XCTAssertNotEqual(made, ReplyCaptureStore.makeToken())
    for bad in ["", "0123", token.uppercased(), token + "0", "../outside", String(token.dropLast(3)) + "/.."] {
      XCTAssertFalse(ReplyCaptureStore.isToken(bad), bad)
      XCTAssertNil(store.keep(bytes("reply"), generation: first, token: bad), bad)
      XCTAssertNil(store.take(bad, generation: first), bad)
    }
    XCTAssertEqual(names(), [])
  }

  // MARK: The folder

  /// ⟲ The helper writes only into the folder the app made: with none, with a link in its place, or with one
  /// open to other users, nothing is kept.
  func testNothingIsKeptOutsideTheAppsOwnFolder() throws {
    try FileManager.default.removeItem(at: folder)
    XCTAssertNil(store.keep(bytes("reply"), generation: first, token: token), "no folder")

    // A private folder of this user's, so only its being a link stands in the way.
    let elsewhere = scratch.folder("elsewhere")
    try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
    XCTAssertEqual(chmod(elsewhere.path, 0o700), 0)
    try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: elsewhere)
    XCTAssertNil(store.keep(bytes("reply"), generation: first, token: token), "a link")
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path), [])

    try FileManager.default.removeItem(at: folder)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    XCTAssertEqual(chmod(folder.path, 0o755), 0)
    XCTAssertNil(store.keep(bytes("reply"), generation: first, token: token), "a folder others can read")
    XCTAssertEqual(names(), [])
  }

  /// ⟲ A folder with hundreds of entries is not as CommandOS left it (it holds 8 kept replies at most): the helper
  /// keeps nothing there, and never spends its 200 ms listing it.
  func testAFolderThatIsNotAsCommandOSLeftItKeepsNothing() throws {
    for number in 0...ReplyCaptureStore.entryLimit {
      XCTAssertTrue(FileManager.default.createFile(atPath: folder.appendingPathComponent("stray-\(number)").path, contents: nil))
    }

    XCTAssertNil(store.keep(bytes("reply"), generation: first, token: token))

    XCTAssertFalse(names().contains { $0.hasSuffix(".reply") || $0.hasPrefix(".tmp-") })
  }

  // MARK: What is not the kept reply

  /// ⟲ The app is handed the helper's own file or nothing: a missing file, one it can't read, one whose mode was
  /// widened, a link, an empty file and one over the cap are all refused — and removed, so nothing is left to
  /// read later.
  func testATakeRefusesWhatIsNotTheKeptReply() throws {
    XCTAssertNil(store.take(token, generation: first), "missing")

    XCTAssertEqual(store.keep(bytes("reply"), generation: first, token: token), token)
    XCTAssertEqual(chmod(file(token).path, 0o000), 0)
    XCTAssertNil(store.take(token, generation: first), "unreadable")
    XCTAssertEqual(names(), [])

    XCTAssertEqual(store.keep(bytes("reply"), generation: first, token: token), token)
    XCTAssertEqual(chmod(file(token).path, 0o644), 0)
    XCTAssertNil(store.take(token, generation: first), "widened")
    XCTAssertEqual(names(), [])

    let secret = scratch.file("secret.txt")
    try bytes("another file's text").write(to: secret)
    XCTAssertEqual(chmod(secret.path, 0o600), 0)
    try FileManager.default.createSymbolicLink(at: file(token), withDestinationURL: secret)
    XCTAssertNil(store.take(token, generation: first), "a link")
    XCTAssertEqual(names(), [], "the link is removed")
    XCTAssertEqual(try Data(contentsOf: secret), bytes("another file's text"), "its target is left alone")

    FileManager.default.createFile(atPath: file(token).path, contents: Data(), attributes: [.posixPermissions: 0o600])
    XCTAssertNil(store.take(token, generation: first), "empty")

    let tooBig = Data(repeating: 0x61, count: ReplyCaptureStore.maximumBytes + 1)
    FileManager.default.createFile(atPath: file(token).path, contents: tooBig, attributes: [.posixPermissions: 0o600])
    XCTAssertNil(store.take(token, generation: first), "over the cap")
    XCTAssertEqual(names(), [])
  }

  /// ⟲ A reply is read under its own generation only.
  func testAReplyIsTakenUnderItsOwnGeneration() throws {
    let second = try first.next()
    XCTAssertEqual(store.keep(bytes("generation 2's"), generation: second, token: token), token)

    XCTAssertNil(store.take(token, generation: first))
    XCTAssertEqual(store.take(token, generation: second), bytes("generation 2's"))
  }

  // MARK: Bounds and cleanup

  /// ⟲ A folder never holds more than `maximumFiles` kept replies: the helper removes the oldest before it
  /// writes — a half-written one counts — and never a file that is not a kept reply.
  func testTheFolderNeverHoldsMoreThanItsLimit() throws {
    let foreign = folder.appendingPathComponent("notes.txt")
    try bytes("not ours").write(to: foreign)
    let halfWritten = folder.appendingPathComponent(".tmp-" + token(99))
    try bytes("half").write(to: halfWritten)
    try age(halfWritten, seconds: 5_000)
    let now = Date()
    for number in 0..<12 {
      XCTAssertEqual(store.keep(bytes("reply \(number)"), generation: first, token: token(number)), token(number))
      try age(file(token(number)), seconds: TimeInterval(1_000 - number), now: now)
    }

    let kept = names().filter { $0 != "notes.txt" }
    XCTAssertEqual(kept.count, ReplyCaptureStore.maximumFiles)
    XCTAssertEqual(kept, (4..<12).map { "1-\(token($0)).reply" }, "the newest stay")
    XCTAssertTrue(FileManager.default.fileExists(atPath: foreign.path))
  }

  /// ⟲ A pane that is gone leaves nothing of its generation; another generation's replies stay.
  func testAGenerationsLeftoversGoWithItsPane() throws {
    let second = try first.next()
    XCTAssertNotNil(store.keep(bytes("a"), generation: first, token: token(1)))
    XCTAssertNotNil(store.keep(bytes("b"), generation: first, token: token(2)))
    XCTAssertNotNil(store.keep(bytes("c"), generation: second, token: token(3)))
    let foreign = folder.appendingPathComponent("1-notes.txt")
    try bytes("not ours").write(to: foreign)

    store.removeAll(of: first)

    XCTAssertEqual(names(), ["1-notes.txt", "2-\(token(3)).reply"])
  }

  /// ⟲ At launch every agent's old leftovers go — a half-written one too — and a fresh reply (another
  /// CommandOS may be about to take it) and any other file stay.
  func testTheLaunchSweepRemovesOnlyOldLeftovers() throws {
    let other = AgentID()
    try layout.makeAgentFolders(other)
    let otherStore = ReplyCaptureStore(layout: layout, agent: other)
    let now = Date()
    XCTAssertNotNil(store.keep(bytes("old"), generation: first, token: token(1)))
    try age(file(token(1)), seconds: ReplyCaptureStore.leftoverSeconds + 60, now: now)
    XCTAssertNotNil(store.keep(bytes("fresh"), generation: first, token: token(2)))
    let halfWritten = folder.appendingPathComponent(".tmp-" + token(3))
    try bytes("half").write(to: halfWritten)
    try age(halfWritten, seconds: ReplyCaptureStore.leftoverSeconds + 60, now: now)
    let foreign = folder.appendingPathComponent("notes.txt")
    try bytes("not ours").write(to: foreign)
    try age(foreign, seconds: ReplyCaptureStore.leftoverSeconds + 60, now: now)
    XCTAssertNotNil(otherStore.keep(bytes("old"), generation: first, token: token(4)))
    try age(layout.repliesFolder(other).appendingPathComponent("1-\(token(4)).reply"), seconds: 3_600, now: now)

    ReplyCaptureStore.removeLeftovers(in: layout, now: now)

    XCTAssertEqual(names(), ["1-\(token(2)).reply", "notes.txt"])
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: layout.repliesFolder(other).path), [])
  }
}
