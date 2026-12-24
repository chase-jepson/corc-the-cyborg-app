import CommandOSShell
import Darwin
import Foundation
import XCTest

@testable import PlaybookRunner

/// A throwaway folder under /private/tmp for one test, plus helpers that run git and shells with
/// every `GIT_*` variable stripped (an ambient GIT_DIR from a hook would redirect them onto a real
/// repository). Removed in `remove()`.
struct PB2bScratch {
  let root: URL

  init() throws {
    let path = "/private/tmp/commandos-test-pb2b-\(UUID().uuidString.prefix(8).lowercased())"
    root = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  }

  func remove() {
    try? FileManager.default.removeItem(at: root)
  }

  func url(_ relative: String) -> URL { root.appendingPathComponent(relative) }

  /// A repository with one commit holding `README.md` and the given files.
  func makeRepo(_ name: String = "repo", files: [String: String] = [:]) throws -> URL {
    let repo = url(name)
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try Self.shell("git init -q -b main && git config user.email t@example.com && git config user.name T", in: repo)
    try write("hello\n", to: repo.appendingPathComponent("README.md"))
    for (path, text) in files { try write(text, to: repo.appendingPathComponent(path)) }
    try Self.shell("git add -A && git commit -q -m base", in: repo)
    return repo
  }

  func write(_ text: String, to url: URL, executable: Bool = false) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
    if executable { chmod(url.path, 0o755) }
  }

  static var environment: [String: String] {
    ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
  }

  @discardableResult
  static func shell(_ command: String, in directory: URL) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", command]
    process.currentDirectoryURL = directory
    process.environment = environment
    let output = Pipe()
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
      throw NSError(domain: "shell", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: command])
    }
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Exit status of a shell command (no throw).
  static func status(_ command: String, in directory: URL) -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", command]
    process.currentDirectoryURL = directory
    process.environment = environment
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return -1 }
    process.waitUntilExit()
    return process.terminationStatus
  }

  /// Whether `pid` still runs (not gone, not a zombie).
  static func isRunning(_ pid: Int32) -> Bool {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 1, &info, size) == size else { return false }
    return info.pbi_status != 5
  }

  /// Waits (bounded) until `pid` no longer runs.
  static func waitUntilGone(_ pid: Int32, seconds: TimeInterval = 5) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
      if !isRunning(pid) { return true }
      usleep(20_000)
    }
    return !isRunning(pid)
  }

  /// Test hygiene, once a fake CLI's run has ended: SIGKILLs what is left of the CLI's own process
  /// group, then waits (bounded) until no member runs. The run's SIGKILL reaches the group, but a child
  /// the CLI forks while it lands can miss it, and then runs on, reparented, until it ends itself: 30 s
  /// for a fake's `sleep 30` after its kill line (seen 2026-10-03, in a parallel gate and in repeat
  /// runs). The run reaped the CLI, and a group id is not handed out again while its group has a
  /// member, so a member found is the fake's. Only for a CLI that led its own group, never the test
  /// runner's group, and never once its pid names another process. True when none is left, and when
  /// there is no group it may end. `members` and `killGroup` are for its guard tests only.
  static func endGroup(
    of cli: ProcessStartIdentity?, seconds: TimeInterval = 5,
    members: (Int32, ProcessStartIdentity) -> [Int32] = RunProcessReaper.members(ofGroup:startedSince:),
    killGroup: (Int32) -> Void = { killpg($0, SIGKILL) }
  ) -> Bool {
    guard let cli, cli.pid > 1, cli.processGroupID == cli.pid, cli.processGroupID != getpgrp(),
      ProcessStartIdentity.read(pid: cli.pid).map(cli.isSameProcess) ?? true
    else { return true }
    let deadline = Date().addingTimeInterval(seconds)
    while !members(cli.pid, cli).isEmpty {
      guard Date() < deadline else { return false }
      killGroup(cli.pid)
      usleep(10_000)
    }
    return true
  }
}
