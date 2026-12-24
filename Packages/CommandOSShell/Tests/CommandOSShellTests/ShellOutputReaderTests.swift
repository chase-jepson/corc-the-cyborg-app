import Darwin
import Foundation
import XCTest

@testable import CommandOSShell

/// The login shell's output reader (`LoginShellRun`).
final class ShellOutputReaderTests: XCTestCase {
  /// The stand-in output's size: more than one pass reads, and fixed. It never follows the bounds — a
  /// file sized from them once grew to 131 GB per test when a mutant raised the cap (review N1).
  private static let fileSize = 3 * 1_024 * 1_024

  /// ⟲ Review L10: one pass reads at most `readsPerDrain` chunks, so output that never runs dry still
  /// lets a run look at its deadline. A file stands in for it: it holds more than one pass reads,
  /// and a read never says "nothing more now". The deadline has passed and the "shell" (this process,
  /// not a child) is still running.
  func testOutputThatNeverRunsDryStillMeetsTheDeadline() throws {
    let perPass = LoginShellRunBounds.readsPerDrain * LoginShellRunBounds.readSize
    XCTAssertLessThan(perPass, Self.fileSize, "one pass reads the whole file, so the file proves nothing")
    let file = try scratchFile(Data(repeating: UInt8(ascii: "x"), count: Self.fileSize))
    defer { try? FileManager.default.removeItem(at: file) }
    let descriptor = open(file.path, O_RDONLY | O_NONBLOCK)
    XCTAssertGreaterThanOrEqual(descriptor, 0)
    defer { close(descriptor) }
    var reader = ShellOutputReader<Never>(descriptor: descriptor, trigger: Data("END".utf8), parse: { _ in nil })

    let state = reader.read(shell: getpid(), until: 0, uptime: { 1 })

    guard case .deadline = state else { return XCTFail("read on past the deadline, to \(state)") }
    XCTAssertEqual(reader.output.count, perPass)
  }

  /// ⟲ A pass that stopped at its cap has not read everything the shell wrote, so a shell that has
  /// exited is not "done" until a pass reads all there is: here the end marker comes after more than
  /// one pass of output, from a shell that exited before the first read.
  func testAnExitedShellsOutputIsReadToTheEndBeforeItCountsAsExited() throws {
    let perPass = LoginShellRunBounds.readsPerDrain * LoginShellRunBounds.readSize
    XCTAssertLessThan(perPass, Self.fileSize, "one pass reads the whole file, so the file proves nothing")
    let file = try scratchFile(Data(repeating: UInt8(ascii: "x"), count: Self.fileSize) + Data("END".utf8))
    defer { try? FileManager.default.removeItem(at: file) }
    let descriptor = open(file.path, O_RDONLY | O_NONBLOCK)
    XCTAssertGreaterThanOrEqual(descriptor, 0)
    defer { close(descriptor) }
    let shell = try exitedChild()
    defer { _ = SpawnedChild.reap(shell) }
    var reader = ShellOutputReader<Int>(descriptor: descriptor, trigger: Data("END".utf8), parse: { $0.count })

    let state = reader.read(shell: shell, until: 1_000, uptime: { 0 })

    guard case .complete(let count) = state else { return XCTFail("stopped before the end, at \(state)") }
    XCTAssertEqual(count, Self.fileSize + 3)
  }

  /// A temporary file holding `data`.
  private func scratchFile(_ data: Data) throws -> URL {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("commandos-reader-\(UUID().uuidString)")
    try data.write(to: file)
    return file
  }

  /// A child that has exited and is not reaped yet (`/usr/bin/true`).
  private func exitedChild() throws -> pid_t {
    var pid: pid_t = 0
    let argv: [UnsafeMutablePointer<CChar>?] = [strdup("/usr/bin/true"), nil]
    defer { argv.forEach { free($0) } }
    XCTAssertEqual(posix_spawn(&pid, "/usr/bin/true", nil, nil, argv, nil), 0)
    for _ in 0..<200 where !SpawnedChild.hasExited(pid) { usleep(10_000) }
    return try XCTUnwrap(SpawnedChild.hasExited(pid) ? pid : nil, "the child did not exit within 2 s")
  }
}
