import XCTest
import os

@testable import FileWorkspaceCore

/// Records every read pass; `gate` (when set) holds the first pass until released, so batches can
/// arrive while it runs.
private final class RecordingReader: @unchecked Sendable {
  private let lock = NSLock()
  private var recordedPasses: [[URL]] = []
  let gate = DispatchSemaphore(value: 0)
  var holdsFirstPass = false
  var onPass: (@Sendable (Int) -> Void)?

  var passes: [[URL]] { lock.withLock { recordedPasses } }

  func read(_ urls: [URL], _ known: [URL: DiskStamp]) async -> DiskReadResult {
    let count = lock.withLock {
      recordedPasses.append(urls)
      return recordedPasses.count
    }
    onPass?(count)
    if holdsFirstPass, count == 1 {
      // A hard deadline, far past every expectation's 5 s.
      await withCheckedContinuation { continuation in
        DispatchQueue.global().async {
          _ = self.gate.wait(timeout: .now() + 30)
          continuation.resume()
        }
      }
    }
    return DiskReadResult(stamps: [:], bytes: [:])
  }
}

@MainActor
final class DiskFollowerTests: XCTestCase {
  private var tempDir: URL!

  override func setUp() async throws {
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("DiskFollowerTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
  }

  override func tearDown() async throws {
    try? FileManager.default.removeItem(at: tempDir)
  }

  private func file(_ name: String, _ text: String) throws -> URL {
    let url = tempDir.appendingPathComponent(name)
    try Data(text.utf8).write(to: url)
    return url
  }

  // MARK: - DiskReader

  func testAFileWhoseStampIsUnchangedIsNotRead() throws {
    let url = try file("a.md", "a\n")
    let first = DiskReader.read([url], known: [:])

    let second = DiskReader.read([url], known: first.stamps)

    XCTAssertEqual(first.bytes[url], Array("a\n".utf8))
    XCTAssertNil(second.bytes[url], "same size and modification date: not read again")
    XCTAssertEqual(second.stamps[url], first.stamps[url])
  }

  func testAFileWhoseStampChangedIsRead() throws {
    let url = try file("a.md", "a\n")
    let first = DiskReader.read([url], known: [:])
    try Data("a changed\n".utf8).write(to: url)

    let second = DiskReader.read([url], known: first.stamps)

    XCTAssertEqual(second.bytes[url], Array("a changed\n".utf8))
  }

  func testAFileThatIsGoneGetsNeitherStampNorBytes() throws {
    let url = tempDir.appendingPathComponent("gone.md")

    let result = DiskReader.read([url], known: [:])

    XCTAssertNil(result.stamps[url])
    XCTAssertNil(result.bytes[url])
  }

  // MARK: - Coalescing

  /// A pass is running when two more batches arrive. They are merged into one following pass — a burst
  /// of events costs two reads, not three.
  func testBatchesArrivingDuringAPassAreMergedIntoOneMorePass() async throws {
    let a = try file("a.md", "a\n")
    let b = try file("b.md", "b\n")
    let c = try file("c.md", "c\n")
    let firstPassRunning = expectation(description: "first pass reading")
    let secondPassDone = expectation(description: "second pass read")
    let reader = RecordingReader()
    reader.holdsFirstPass = true
    reader.onPass = { count in
      if count == 1 { firstPassRunning.fulfill() }
      if count == 2 { secondPassDone.fulfill() }
    }
    let follower = DiskFollower(
      candidates: { $0.map { FollowCandidate(url: $0, baseRevision: "") } }, apply: { _ in },
      read: { await reader.read($0, $1) })

    follower.changed([a])
    await fulfillment(of: [firstPassRunning], timeout: 5)
    follower.changed([b])
    follower.changed([c])
    // Let anything those batches enqueued on the main actor run while the first pass still reads.
    await Task.yield()
    XCTAssertEqual(reader.passes.count, 1, "no second pass starts while the first is reading")
    reader.gate.signal()
    await fulfillment(of: [secondPassDone], timeout: 5)

    XCTAssertEqual(reader.passes, [[a], [b, c]])
  }

  /// Only the clean tabs a batch touches are read at all.
  func testABatchTouchingNoOpenCleanTabReadsNothing() async throws {
    let applied = expectation(description: "the touched tab's pass applied")
    let reader = RecordingReader()
    let open = try file("open.md", "x\n")
    let follower = DiskFollower(
      candidates: { paths in
        paths.filter { $0 == open }.map { FollowCandidate(url: $0, baseRevision: "") }
      },
      apply: { _ in applied.fulfill() },
      read: { await reader.read($0, $1) })

    follower.changed([tempDir.appendingPathComponent(".git/index")])
    follower.changed([open])
    await fulfillment(of: [applied], timeout: 5)

    XCTAssertEqual(reader.passes, [[open]])
  }

  func testAFileOverTheFollowLimitIsNotRead() throws {
    let url = tempDir.appendingPathComponent("huge.log")
    try Data(count: DiskReader.maxFollowedBytes + 1).write(to: url)

    let result = DiskReader.read([url], known: [:])

    XCTAssertNotNil(result.stamps[url])
    XCTAssertNil(result.bytes[url], "left to the conflict banner at save")
  }

  // MARK: - Races with the user

  /// A pass that holds its first read until released, then reads for real.
  private func gatedFirstRead(
    readTaken: XCTestExpectation, gate: DispatchSemaphore
  ) -> DiskFollower.Reader {
    let passes = OSAllocatedUnfairLock(initialState: 0)
    return { urls, known in
      let result = DiskReader.read(urls, known: known)
      guard passes.withLock({ $0 += 1; return $0 }) == 1 else { return result }
      readTaken.fulfill()
      await withCheckedContinuation { continuation in
        DispatchQueue.global().async {
          _ = gate.wait(timeout: .now() + 30)  // a hard deadline, well past every expectation
          continuation.resume()
        }
      }
      return result
    }
  }

  /// The review's P2: the read is taken, then the user types and saves before it comes back. The
  /// bytes read predate that save; applying them would revert the tab to them.
  func testAReadTakenBeforeTheUsersSaveNeverRevertsTheTab() async throws {
    let url = try file("a.md", "B0\n")
    var tabs = EditorTabs().opening(try EditorBuffer.open(url: url))
    let readTaken = expectation(description: "read taken")
    let applied = expectation(description: "applied")
    let gate = DispatchSemaphore(value: 0)
    let follower = DiskFollower(
      candidates: { tabs.followCandidates(touchedBy: $0) },
      apply: { reads in
        tabs = tabs.followingDisk(reads: reads)
        applied.fulfill()
      },
      read: gatedFirstRead(readTaken: readTaken, gate: gate))

    follower.changed([url])
    await fulfillment(of: [readTaken], timeout: 5)
    tabs = tabs.applyingEdit(from: url, text: "B0\nk\n")
    guard case .saved(let saved) = try EditorBufferSaver().save(try XCTUnwrap(tabs.active)) else {
      return XCTFail("save")
    }
    tabs = tabs.replacing(saved)
    gate.signal()
    await fulfillment(of: [applied], timeout: 5)

    let shown = String(decoding: try XCTUnwrap(tabs.active).snapshot.source, as: UTF8.self)
    XCTAssertEqual(shown, "B0\nk\n")
  }

  /// A tab turned dirty while its file was read: the change isn't applied, and its stamp is forgotten.
  /// Once the tab is clean again, the next batch for the file reads it again and the tab follows —
  /// with the stamp kept, the unchanged size and date would skip the read and the tab would stay stale.
  func testATabThatTurnedDirtyDuringTheReadFollowsOnceItIsCleanAgain() async throws {
    let url = try file("a.md", "B0\n")
    var tabs = EditorTabs().opening(try EditorBuffer.open(url: url))
    try Data("AGENT\n".utf8).write(to: url)
    let readTaken = expectation(description: "first read taken")
    let firstApplied = expectation(description: "first pass applied")
    let secondApplied = expectation(description: "second pass applied")
    var passes = 0
    let gate = DispatchSemaphore(value: 0)
    let follower = DiskFollower(
      candidates: { tabs.followCandidates(touchedBy: $0) },
      apply: { reads in
        tabs = tabs.followingDisk(reads: reads)
        passes += 1
        (passes == 1 ? firstApplied : secondApplied).fulfill()
      },
      read: gatedFirstRead(readTaken: readTaken, gate: gate))

    follower.changed([url])
    await fulfillment(of: [readTaken], timeout: 5)
    tabs = tabs.applyingEdit(from: url, text: "typed B0\n")
    gate.signal()
    await fulfillment(of: [firstApplied], timeout: 5)
    XCTAssertEqual(
      String(decoding: try XCTUnwrap(tabs.active).snapshot.source, as: UTF8.self), "typed B0\n",
      "the typing survives")

    tabs = tabs.applyingEdit(from: url, text: "B0\n")
    XCTAssertFalse(tabs.isDirty(url), "precondition: clean again")
    follower.changed([url])
    await fulfillment(of: [secondApplied], timeout: 5)

    XCTAssertEqual(String(decoding: try XCTUnwrap(tabs.active).snapshot.source, as: UTF8.self), "AGENT\n")
  }
}
