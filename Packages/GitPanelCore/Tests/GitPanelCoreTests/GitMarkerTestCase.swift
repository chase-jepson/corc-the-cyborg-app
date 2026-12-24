import CommandOSShell
import Foundation
import XCTest
@testable import GitPanelCore

/// A throwaway repository, a private HOME, and a harmless marker program that writes its own name to `hits`.
class GitMarkerTestCase: XCTestCase {
  var root: URL!
  var repo: URL!
  var marker: String { root.appendingPathComponent("marker.sh").path }
  var hits: URL { root.appendingPathComponent("hits") }
  var environment: [String: String] {
    [
      "PATH": searchPath, "HOME": root.path, "LC_ALL": "C", "HITS": hits.path,
    ]
  }
  /// The git of the shell that runs the tests; `git` and `git-lfs` stand-ins go in front of it.
  var searchPath = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
  var runner: GitCommandRunner { GitCommandRunner(launchEnvironment: ProcessLaunchEnvironment(base: environment)) }

  override func setUpWithError() throws {
    root = URL(fileURLWithPath: "/private/tmp/git-folder-programs-\(UUID().uuidString)", isDirectory: true)
    repo = root.appendingPathComponent("repo", isDirectory: true)
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try "#!/bin/sh\necho \"${0##*/}\" >> '\(hits.path)'\n[ \"$1\" = clean ] && cat\n[ \"$1\" = textconv ] && cat \"$2\"\nexit 0\n"
      .write(toFile: marker, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: marker)
    try "[user]\n\tname = T\n\temail = t@example.com\n[init]\n\tdefaultBranch = main\n"
      .write(to: root.appendingPathComponent(".gitconfig"), atomically: true, encoding: .utf8)
    try makeRepository(at: repo)
  }

  override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

  @discardableResult
  func shell(_ command: String, in folder: URL) throws -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", command]
    process.currentDirectoryURL = folder
    process.environment = environment
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    return process.terminationStatus
  }

  func makeRepository(at folder: URL) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    XCTAssertEqual(try shell("git init -q && echo one > a.txt && echo two > b.txt && git add . && git commit -qm first", in: folder), 0)
  }

  /// Written here, not by a shell: `Process` changes the bytes of an "é" in an argument.
  func write(_ text: String, to path: String) throws {
    try Data(text.utf8).write(to: repo.appendingPathComponent(path))
  }

  var touches = 0

  /// A changed file, and one that only looks changed: git must read its contents to know. Each call sets a new
  /// time, because a plain `git status` before it stored the last one.
  func touch(_ folder: URL) throws {
    touches += 1
    let time = String(format: "20000101%02d%02d", touches / 60, touches % 60)
    XCTAssertEqual(try shell("echo more >> a.txt; touch -t \(time) b.txt", in: folder), 0)
  }

  /// The Git versions that the program settings were checked against (README, "Test it").
  static let checkedGitVersions = ["2.54", "2.55"]
  /// Hooks named in settings came with this version.
  static let firstWithConfiguredHooks = "2.54"

  /// "2.54" for the git on the search path.
  func gitVersion() async throws -> String {
    let words = String(decoding: try await runner.run(GitCommand.version(), in: root).standardOutput, as: UTF8.self).split(separator: " ")
    let numbers = try XCTUnwrap(words.first { $0.first?.isNumber == true }).split(separator: ".").prefix(2)
    return numbers.joined(separator: ".")
  }

  func hasConfiguredHooks() async throws -> Bool {
    try await gitVersion().compare(Self.firstWithConfiguredHooks, options: .numeric) != .orderedAscending
  }

  /// Puts a `git` in front that says it is `version` and lists `settings` too in `git help --config`.
  func pretendGit(_ version: String, listing settings: [String] = []) throws {
    let real = try XCTUnwrap(searchPath.split(separator: ":").map { "\($0)/git" }.first(where: FileManager.default.isExecutableFile))
    let tools = root.appendingPathComponent("git-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
    let script = """
      #!/bin/sh
      case "$*" in
        --version) echo 'git version \(version)'; exit;;
        *"help --config") '\(real)' "$@"; printf '%s\\n' \(settings.map { "'\($0)'" }.joined(separator: " ")); exit;;
      esac
      exec '\(real)' "$@"

      """
    try Data(script.utf8).write(to: tools.appendingPathComponent("git"))
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tools.path + "/git")
    searchPath = tools.path + ":" + searchPath
  }

  func didRun() -> Bool {
    defer { try? FileManager.default.removeItem(at: hits) }
    return FileManager.default.fileExists(atPath: hits.path)
  }
}
