import Darwin
import Foundation
import XCTest

@testable import OrchestrationCore

/// review-f2 N3: a transcript is read a line at a time through one bounded buffer, never whole.
final class FileLineReaderTests: XCTestCase {
  private var folder: URL!

  override func setUpWithError() throws {
    folder = URL(fileURLWithPath: "/private/tmp/commandos-lines-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: folder)
  }

  private func file(_ text: String) throws -> String {
    let url = folder.appendingPathComponent("\(UUID().uuidString).jsonl")
    try Data(text.utf8).write(to: url)
    return url.path
  }

  private func lines(
    _ path: String, maximumBytes: Int = 1 << 20, maximumLineBytes: Int = 1 << 20, chunk: Int,
    stopAfter: Int = .max
  ) -> (FileLineReader.Outcome, [String]) {
    var seen: [String] = []
    let outcome = FileLineReader.forEachLine(
      inFileAt: path, maximumBytes: maximumBytes, maximumLineBytes: maximumLineBytes, chunkBytes: chunk
    ) { line in
      seen.append(String(decoding: line, as: UTF8.self))
      return seen.count < stopAfter
    }
    return (outcome, seen)
  }

  /// ⟲ Every chunk size hands on the same lines, in order: one that two reads split is joined; empty
  /// lines are skipped; a last line with no newline still counts.
  func testEveryChunkSizeHandsOnTheSameLines() throws {
    let path = try file("first line\n\nsecond, a little longer\nthird\nlast with no newline")
    let expected = ["first line", "second, a little longer", "third", "last with no newline"]
    for chunk in 1...70 {
      let (outcome, seen) = lines(path, chunk: chunk)
      XCTAssertEqual(outcome, .finished, "chunk \(chunk)")
      XCTAssertEqual(seen, expected, "chunk \(chunk)")
    }
  }

  /// `eachLine` returning false stops the read.
  func testTheReaderStopsWhenAsked() throws {
    let path = try file("a\nb\nc\n")
    let (outcome, seen) = lines(path, chunk: 1, stopAfter: 2)
    XCTAssertEqual(outcome, .stopped)
    XCTAssertEqual(seen, ["a", "b"])
  }

  /// ⟲ The buffer stays bounded: a line longer than allowed (even with no newline) is unreadable, never
  /// grown into memory; so is a file over its cap.
  func testALineOrAFileOverItsCapIsUnreadable() throws {
    let long = String(repeating: "x", count: 100)
    XCTAssertEqual(lines(try file("ok\n\(long)\nok\n"), maximumLineBytes: 99, chunk: 16).0, .unreadable)
    XCTAssertEqual(lines(try file("ok\n\(long)"), maximumLineBytes: 99, chunk: 16).0, .unreadable)
    XCTAssertEqual(lines(try file("ok\n\(long)\n"), maximumLineBytes: 100, chunk: 16).0, .finished)
    XCTAssertEqual(lines(try file("ok\n\(long)\n"), maximumBytes: 50, chunk: 16).0, .unreadable)
  }

  /// ⟲ (review-cx S2) A file that grows past its cap WHILE it is read is unreadable too: the cap holds for
  /// the bytes read, not only for the size at open (a transcript Claude appends to as it is searched).
  func testAFileThatGrowsPastItsCapWhileReadIsUnreadable() throws {
    let path = try file("first\nsecond\nthird\n")
    let grower = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
    defer { try? grower.close() }
    var seen: [String] = []
    let outcome = FileLineReader.forEachLine(inFileAt: path, maximumBytes: 64, maximumLineBytes: 1 << 20, chunkBytes: 4) {
      line in
      seen.append(String(decoding: line, as: UTF8.self))
      if seen.count == 1 {
        grower.seekToEndOfFile()
        grower.write(Data((String(repeating: "more\n", count: 20)).utf8))
      }
      return true
    }
    XCTAssertEqual(outcome, .unreadable, "read \(seen.count) lines past the cap")
    XCTAssertEqual(lines(path, maximumBytes: 1 << 20, chunk: 4).0, .finished, "the grown file reads whole under a larger cap")
  }

  /// A missing file, a folder and a FIFO are unreadable; the FIFO never blocks the read.
  func testWhatIsNotARegularFileIsUnreadable() throws {
    XCTAssertEqual(lines(folder.appendingPathComponent("missing").path, chunk: 64).0, .unreadable)
    XCTAssertEqual(lines(folder.path, chunk: 64).0, .unreadable)
    let fifo = folder.appendingPathComponent("fifo").path
    XCTAssertEqual(mkfifo(fifo, 0o600), 0)
    XCTAssertEqual(lines(fifo, chunk: 64).0, .unreadable)
  }
}
