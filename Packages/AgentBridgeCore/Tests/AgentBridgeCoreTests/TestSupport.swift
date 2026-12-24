import AgentStateCore
import Darwin
import Foundation
import XCTest

@testable import AgentBridgeCore

/// A folder of its own under /private/tmp (fixtures use /private/tmp only), short enough that a socket
/// path inside it binds. Removed by `remove()` in tearDown.
final class Scratch {
  let url: URL

  init() throws {
    let name = "s5-" + UUID().uuidString.prefix(8).lowercased()
    url = URL(fileURLWithPath: "/private/tmp/" + name, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
  }

  var path: String { url.path }

  func folder(_ name: String) throws -> URL {
    let folder = url.appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }

  func file(_ name: String) -> URL { url.appendingPathComponent(name, isDirectory: false) }

  func remove() {
    try? FileManager.default.removeItem(at: url)
  }
}

/// Fixed fake ids (the publication scan blocks real-looking ones).
enum TestAgents {
  static let a = AgentRef(agentID: AgentID("00000000-0000-4000-8000-0000000000a1")!, generation: Generation(rawValue: 1)!)
  static let b = AgentRef(agentID: AgentID("00000000-0000-4000-8000-0000000000b2")!, generation: Generation(rawValue: 1)!)
  static let aNext = AgentRef(agentID: a.agentID, generation: Generation(rawValue: 2)!)
  /// An agent whose folder nobody made.
  static let c = AgentRef(agentID: AgentID("00000000-0000-4000-8000-0000000000c3")!, generation: Generation(rawValue: 1)!)
}

/// A data folder with agent A's folder made, as the app leaves it before a launch.
func makeDataRoot(in scratch: Scratch, name: String = "data", agents: [AgentRef] = [TestAgents.a]) throws -> AgentDataLayout {
  let layout = try AgentDataLayout(dataFolder: try scratch.folder(name))
  for agent in agents { try layout.makeAgentFolders(agent.agentID) }
  return layout
}

/// A fixture file's bytes from Tests/…/Fixtures.
func fixture(_ path: String) throws -> Data {
  let url = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures/" + path, withExtension: nil), path)
  return try Data(contentsOf: url)
}

/// The `stdin` object of each line of `claude/hook-stdin.jsonl`, by hook name.
func hookStdinFixtures() throws -> [(hook: String, stdin: Data)] {
  try fixture("claude/hook-stdin.jsonl").split(separator: 0x0A).map { line in
    let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line)) as? [String: Any])
    let stdin = try JSONSerialization.data(withJSONObject: try XCTUnwrap(object["stdin"]), options: [.sortedKeys])
    return (try XCTUnwrap(object["_hook"] as? String), stdin)
  }
}

/// The built `bridge-probe` beside the test bundle (`swift test` builds it: the test target depends on
/// it). `bridge-probe agent …` is `commandos-agent` with a stand-in line builder.
var probeURL: URL {
  Bundle(for: Scratch.self).bundleURL.deletingLastPathComponent().appendingPathComponent("bridge-probe")
}

/// What a finished child left: its output, how it ended, and how long it took.
struct Finished {
  let stdout: Data
  let stderr: Data
  let status: Int32
  let reason: Process.TerminationReason
  let seconds: TimeInterval

  var exitedZero: Bool { reason == .exit && status == 0 }
}

/// A spawned child with a hard deadline. Every child is killed in `ChildProcesses.killAll()` (tearDown)
/// if it is still there.
final class Child {
  static let defaultLimit: TimeInterval = 10

  let process = Process()
  let stdinPipe = Pipe()
  private let stdoutPipe = Pipe()
  private let stderrPipe = Pipe()
  private let collected = Collected()
  private var started = Date()
  /// False when the test reads stdout itself (`ProbeLines`).
  private let collectsOutput: Bool

  init(
    _ executable: URL, _ arguments: [String], environment: [String: String]? = nil, directory: URL? = nil,
    collectsOutput: Bool = true
  ) {
    self.collectsOutput = collectsOutput
    process.executableURL = executable
    process.arguments = arguments
    process.standardInput = stdinPipe
    process.standardOutput = stdoutPipe
    process.standardError = stderrPipe
    if let environment { process.environment = environment }
    if let directory { process.currentDirectoryURL = directory }
  }

  var pid: Int32 { process.processIdentifier }

  func start() throws {
    let collected = collected
    for (pipe, isOut) in [(stdoutPipe, true), (stderrPipe, false)] where collectsOutput {
      let reader = pipe.fileHandleForReading
      collected.begin()
      Thread.detachNewThread {
        let data = reader.readDataToEndOfFile()
        collected.finish(data, isOut: isOut)
      }
    }
    started = Date()
    try process.run()
    ChildProcesses.track(self)
  }

  func write(_ data: Data) {
    try? stdinPipe.fileHandleForWriting.write(contentsOf: data)
  }

  func closeStdin() {
    try? stdinPipe.fileHandleForWriting.close()
  }

  /// Waits for the child to end and its output to close; nil if it did not end within `limit` (it is
  /// then killed).
  func wait(limit: TimeInterval = Child.defaultLimit) -> Finished? {
    let deadline = Date().addingTimeInterval(limit)
    while process.isRunning, Date() < deadline { usleep(2_000) }
    guard !process.isRunning else {
      kill9()
      return nil
    }
    let seconds = Date().timeIntervalSince(started)
    guard collected.wait(until: deadline.addingTimeInterval(2)) else { return nil }
    return Finished(
      stdout: collected.stdout, stderr: collected.stderr, status: process.terminationStatus,
      reason: process.terminationReason, seconds: seconds)
  }

  func kill9() {
    guard process.isRunning else { return }
    kill(process.processIdentifier, SIGKILL)
    process.waitUntilExit()
  }

  /// Runs to the end with `stdin` written and closed.
  static func run(
    _ executable: URL, _ arguments: [String], stdin: Data = Data(), environment: [String: String]? = nil,
    directory: URL? = nil, limit: TimeInterval = defaultLimit
  ) throws -> Finished? {
    let child = Child(executable, arguments, environment: environment, directory: directory)
    try child.start()
    let writer = child.stdinPipe.fileHandleForWriting
    Thread.detachNewThread {
      try? writer.write(contentsOf: stdin)
      try? writer.close()
    }
    return child.wait(limit: limit)
  }
}

/// Output collected by reader threads.
private final class Collected: @unchecked Sendable {
  private let lock = NSCondition()
  private var pending = 0
  private(set) var stdout = Data()
  private(set) var stderr = Data()

  func begin() { lock.withLock { pending += 1 } }

  func finish(_ data: Data, isOut: Bool) {
    lock.withLock {
      if isOut { stdout = data } else { stderr = data }
      pending -= 1
      lock.broadcast()
    }
  }

  func wait(until deadline: Date) -> Bool {
    lock.withLock {
      while pending > 0 {
        if !lock.wait(until: deadline) { return pending == 0 }
      }
      return true
    }
  }
}

/// Every child a test started, for the leftovers check in tearDown.
enum ChildProcesses {
  private static let lock = NSLock()
  nonisolated(unsafe) private static var children: [Child] = []

  static func track(_ child: Child) { lock.withLock { children.append(child) } }

  /// Kills every child still running; returns how many there were.
  @discardableResult
  static func killAll() -> Int {
    let all = lock.withLock {
      let all = children
      children = []
      return all
    }
    let running = all.filter(\.process.isRunning)
    running.forEach { $0.kill9() }
    return running.count
  }
}

/// How many threads `pid` runs (0 when it can't be read).
func threadCount(of pid: Int32) -> Int32 {
  var info = proc_taskinfo()
  let size = Int32(MemoryLayout<proc_taskinfo>.size)
  guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size else { return 0 }
  return info.pti_threadnum
}

/// The lines of a file, newline excluded.
func lines(of url: URL) -> [String] {
  guard let data = try? Data(contentsOf: url) else { return [] }
  return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
}

func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }
