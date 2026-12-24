import Foundation
import XCTest
@testable import AgentSignalsCore

/// lane-prec: the Debug PTY tap (`PtyTap`): off unless the launch flag names it, its records numbered in
/// the order they were made and kept in memory until the file is named, its paste-rule looks told by the
/// runner — and nothing the runner decides changes with it.
final class PtyTapTests: XCTestCase {
  private var folders: [URL] = []

  override func tearDown() {
    for folder in folders { try? FileManager.default.removeItem(at: folder) }
    folders = []
    super.tearDown()
  }

  private func scratch() -> URL {
    let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("pty-tap-\(UUID().uuidString)")
    folders.append(folder)
    return folder
  }

  /// ⟲ The flag turns it on; nothing else does. Its folder is `debug/pty-tap` under the data folder, and its
  /// file is named for the agent and generation, with nothing a path could take.
  func testTheFlagTheFolderAndTheName() {
    XCTAssertFalse(PtyTap.isOn([]))
    XCTAssertFalse(PtyTap.isOn(["--commandos-data-folder", "/private/tmp/x", "--commandos-rotation-percent", "10"]))
    XCTAssertTrue(PtyTap.isOn(["--commandos-data-folder", "/private/tmp/x", "--commandos-debug-pty-tap"]))
    XCTAssertTrue(PtyTap.isOn(["--commandos-debug-pty-tap", "-ApplePersistenceIgnoreState", "YES"]))
    XCTAssertTrue(PtyTap.isOn(["-ApplePersistenceIgnoreState", "YES", "--commandos-debug-pty-tap", "--commandos-data-folder", "/x"]))
    XCTAssertEqual(
      PtyTap.folder(in: URL(fileURLWithPath: "/private/tmp/data")).path, "/private/tmp/data/debug/pty-tap")
    XCTAssertEqual(PtyTap.fileName(agent: "claude·personal/../x", generation: "2"), "claude_personal_.._x-2.tap")
  }

  /// ⟲ Records made before the file is named are kept and written first, then the later ones, numbered in
  /// the order they were made; bytes go as base64 and read back whole.
  func testRecordsBeforeTheFileAreKeptAndNumberedInOrder() throws {
    let tap = PtyTap()
    var out = PtyTapRecord.now("out").with(bytes: Data([0x1B, 0x5B, 0x32, 0x6D, 0xE2, 0x9D, 0xAF, 0x00]))
    out.seq = 7
    tap.record(out)
    tap.record(.now("fed"))
    let file = scratch().appendingPathComponent("agent-1.tap")
    try tap.open(at: file)
    try tap.open(at: scratch().appendingPathComponent("other.tap"))
    tap.record(.now("size"))
    tap.flush()
    let read = try PtyTap.read(file)
    XCTAssertEqual(read.map(\.t), ["out", "fed", "size"])
    XCTAssertEqual(read.map(\.n), [0, 1, 2])
    XCTAssertEqual(read[0].bytes, Data([0x1B, 0x5B, 0x32, 0x6D, 0xE2, 0x9D, 0xAF, 0x00]))
    XCTAssertEqual(read[0].seq, 7)
    XCTAssertFalse(FileManager.default.fileExists(atPath: folders[1].appendingPathComponent("other.tap").path))
  }

  /// ⟲ `openLater` and `closeLater` never wait for the tap's queue (the main thread calls them while the
  /// queue may be writing), and keep their order with the records around them.
  func testOpenLaterAndCloseLaterReturnAtOnceAndKeepOrder() throws {
    let tap = PtyTap()
    let release = DispatchSemaphore(value: 0)
    tap.queue.async { release.wait() }  // the queue is busy
    let file = scratch().appendingPathComponent("agent-1.tap")
    let returned = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
      tap.record(.now("meta"))
      tap.openLater(at: file)
      tap.record(.now("size"))
      tap.closeLater()
      tap.record(.now("late"))
      returned.signal()
    }
    let waited = returned.wait(timeout: .now() + 2)
    release.signal()
    XCTAssertEqual(waited, .success, "a call waited for the busy queue")
    guard waited == .success else { return }
    tap.flush()
    XCTAssertEqual(try PtyTap.read(file).map(\.t), ["meta", "size"], "the file holds what came before the close")
  }

  /// ⟲ The runner tells the tap of every look of the paste rule and of the hold; with the tap or without,
  /// it decides the same and writes the same bytes. Without one, nothing is made.
  func testTheRunnerTellsTheTapOfEachLookAndChangesNothing() async throws {
    let screens = [
      try ClaudePasteEchoFixture.screen("w58x40-before"), try ClaudePasteEchoFixture.screen("w58x40-line"),
      try ClaudePasteEchoFixture.screen("w58x40-whole").changing(cursorRow: 31, cursorColumn: 10),
    ]
    let plain = try await ScreenedFakePane.ready(screens: screens, wholeAfterTheBody: 0, fedBefore: 100, fedPerWrite: 50)
    let untapped = await plain.run(try ClaudePasteEchoFixture.write())
    let tapped = try await ScreenedFakePane.ready(screens: screens, wholeAfterTheBody: 0, fedBefore: 100, fedPerWrite: 50)
    let tap = PtyTap()
    let outcome = await tapped.run(try ClaudePasteEchoFixture.write(), lookTap: tap)
    XCTAssertEqual(outcome, untapped)
    let plainWrites = await plain.inner.writes
    let tappedWrites = await tapped.inner.writes
    XCTAssertEqual(tappedWrites, plainWrites)
    guard case .uncertain(_, enterSent: false, let recorded) = outcome, let look = recorded else {
      return XCTFail("\(outcome)")
    }
    let file = scratch().appendingPathComponent("agent-1.tap")
    try tap.open(at: file)
    tap.flush()
    let records = try PtyTap.read(file)
    let waits = records.filter { $0.t == "look" && $0.phase == "wait" }
    XCTAssertEqual(waits.filter { $0.part == "line" }.count, look.lineWait?.looks)
    XCTAssertEqual(waits.filter { $0.part == "whole" }.count, look.looks)
    XCTAssertEqual(waits.last?.reading, "notShown")
    XCTAssertEqual(waits.last?.unseen, "caretInsideText")
    XCTAssertEqual(waits.last?.framesFed, 12)
    XCTAssertEqual(waits.last?.cols, 58)
    let after = try XCTUnwrap(records.first { $0.t == "look" && $0.phase == "afterHold" })
    XCTAssertEqual(after.unseen, "caretInsideText")
    let hold = try XCTUnwrap(records.last)
    XCTAssertEqual(hold.t, "hold")
    XCTAssertEqual(hold.code, "screenLineMissing")
    XCTAssertEqual(hold.part, "whole")
    XCTAssertEqual(records.map(\.n), (0..<UInt64(records.count)).map { $0 })
  }
}
