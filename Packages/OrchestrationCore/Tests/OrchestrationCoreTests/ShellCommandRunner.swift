import Foundation
import XCTest

/// Runs a hook or status-line command string the way Claude does — `/bin/sh -c <command>` — and reads
/// back the words the shell made of it. Every run is time-bounded and leaves no process behind.
enum ShellCommandRunner {
  static let timeout: TimeInterval = 10

  struct Failure: Error, CustomStringConvertible {
    let description: String
  }

  /// The words `sh` reads from `command`, the first (the helper's path) dropped. Only for commands
  /// whose every word is quoted, as CommandOS builds them: `set --` never runs anything.
  static func arguments(of command: String) throws -> [String] {
    Array(try output(of: ["-c", #"set -- \#(command); for word in "$@"; do printf '%s\0' "$word"; done"#]).dropFirst())
  }

  /// Runs `command` with `/bin/sh -c`; the program it starts is an argument printer
  /// (`makeArgumentPrinter`). Returns its `$0` and its arguments.
  static func run(_ command: String) throws -> [String] {
    try output(of: ["-c", command])
  }

  /// A fresh folder named `name` inside a fresh folder of the temporary folder; remove its parent after.
  static func makeFolder(named name: String) throws -> URL {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("i1a-\(UUID().uuidString)", isDirectory: true)
      .appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }

  /// `commandos-agent` in `folder`: a script that prints `$0` and each argument, NUL-terminated.
  static func makeArgumentPrinter(in folder: URL) throws -> URL {
    let script = folder.appendingPathComponent("commandos-agent")
    let body = """
      #!/bin/sh
      printf '%s\\0' "$0"
      for word in "$@"; do printf '%s\\0' "$word"; done

      """
    try Data(body.utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    return script
  }

  private static func output(of shellArguments: [String]) throws -> [String] {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = shellArguments
    process.environment = ["PATH": "/usr/bin:/bin", "HOME": "/private/tmp/no-home", "LC_ALL": "C"]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    process.standardInput = FileHandle.nullDevice
    let finished = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in finished.signal() }
    try process.run()
    // The output is a few hundred bytes, far below a pipe's buffer: the child never blocks on it.
    guard finished.wait(timeout: .now() + timeout) == .success else {
      process.terminate()
      throw Failure(description: "/bin/sh did not finish in \(timeout) s")
    }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    guard process.terminationStatus == 0 else {
      throw Failure(description: "/bin/sh exited \(process.terminationStatus)")
    }
    var words = String(decoding: data, as: UTF8.self).components(separatedBy: "\u{0}")
    if words.last == "" { words.removeLast() }
    return words
  }
}
