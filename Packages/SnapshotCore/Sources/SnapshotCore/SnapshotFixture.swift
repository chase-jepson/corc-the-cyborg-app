import Foundation

/// A small, fixed git project for snapshots, made fresh each run: a Swift package with three commits
/// on `main`, the branch `feature/usage-bar` checked out with one more, one modified file and one
/// untracked file — so the Git panel, the file tree and the editor all have something real to show.
/// Commit dates and author are fixed, so the history (hashes included) is the same every run.
public enum SnapshotFixture {
  public static let branch = "feature/usage-bar"
  public static let modifiedFile = "Sources/Demo/Model.swift"
  public static let untrackedFile = "Sources/Demo/UsageBar.swift"
  /// Each git command's limit; a fixture that takes longer is broken, not slow.
  public static let gitTimeout: TimeInterval = 20

  /// Creates `parent/name` (it must not exist yet) and returns it. `environment` is the base for the
  /// git commands; every inherited `GIT_*` variable is dropped first, then git's global and system
  /// config are shut out, so neither an ambient `GIT_DIR` nor the user's settings can reach the fixture.
  @discardableResult
  public static func createProject(
    named name: String, in parent: URL, environment: [String: String], fileManager: FileManager = .default
  ) throws -> URL {
    let project = parent.appendingPathComponent(name, isDirectory: true)
    guard !fileManager.fileExists(atPath: project.path) else {
      throw SnapshotFixtureError("\(project.path) already exists")
    }
    try fileManager.createDirectory(at: project, withIntermediateDirectories: true)
    let git = GitRunner(directory: project, environment: gitEnvironment(from: environment))

    try git.run(["init", "--quiet", "--initial-branch=main"])
    try write(Template.initialFiles(projectName: name), in: project)
    try git.commit("Initial commit", date: "2026-09-01T09:00:00Z")
    try write([Template.modelPath: Template.model], in: project)
    try git.commit("Add the usage model", date: "2026-09-02T10:30:00Z")
    try write(["Tests/DemoTests/ModelTests.swift": Template.modelTests], in: project)
    try git.commit("Test the usage model", date: "2026-09-03T14:15:00Z")
    try git.run(["checkout", "--quiet", "-b", branch])
    try write(["Sources/Demo/App.swift": Template.appWithUsage], in: project)
    try git.commit("Print usage at launch", date: "2026-09-04T16:45:00Z")
    // Left uncommitted: one tracked file changed, one new file git does not know yet.
    try write([modifiedFile: Template.modelEdited, untrackedFile: Template.usageBar], in: project)
    return project
  }

  /// `base` without any `GIT_*` variable, plus fixed identity and dates' defaults and no global or
  /// system config.
  static func gitEnvironment(from base: [String: String]) -> [String: String] {
    var environment = base.filter { !$0.key.hasPrefix("GIT_") }
    environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
    environment["GIT_CONFIG_NOSYSTEM"] = "1"
    environment["GIT_AUTHOR_NAME"] = "Snapshot Fixture"
    environment["GIT_AUTHOR_EMAIL"] = "fixture@example.invalid"
    environment["GIT_COMMITTER_NAME"] = "Snapshot Fixture"
    environment["GIT_COMMITTER_EMAIL"] = "fixture@example.invalid"
    return environment
  }

  private static func write(_ files: [String: String], in project: URL) throws {
    for (path, contents) in files {
      let url = project.appendingPathComponent(path, isDirectory: false)
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(contents.utf8).write(to: url)
    }
  }
}

public struct SnapshotFixtureError: Error, Equatable, CustomStringConvertible {
  public let description: String

  public init(_ description: String) {
    self.description = description
  }
}

/// Runs `/usr/bin/git` in one folder with a fixed environment, each command bounded by
/// `SnapshotFixture.gitTimeout`.
private struct GitRunner {
  let directory: URL
  let environment: [String: String]

  func commit(_ message: String, date: String) throws {
    try run(["add", "--all"])
    try run(["commit", "--quiet", "--no-verify", "-m", message], extraEnvironment: [
      "GIT_AUTHOR_DATE": date, "GIT_COMMITTER_DATE": date,
    ])
  }

  func run(_ arguments: [String], extraEnvironment: [String: String] = [:]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = ["-c", "core.fsmonitor=false"] + arguments
    process.currentDirectoryURL = directory
    process.environment = environment.merging(extraEnvironment) { _, extra in extra }
    let errors = Pipe()
    process.standardError = errors
    process.standardOutput = FileHandle.nullDevice
    process.standardInput = FileHandle.nullDevice
    let finished = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in finished.signal() }
    try process.run()
    if finished.wait(timeout: .now() + SnapshotFixture.gitTimeout) == .timedOut {
      process.terminate()
      throw SnapshotFixtureError("git \(arguments.joined(separator: " ")) took longer than \(SnapshotFixture.gitTimeout) s")
    }
    guard process.terminationStatus == 0 else {
      let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
      throw SnapshotFixtureError(
        "git \(arguments.joined(separator: " ")) failed (\(process.terminationStatus)): \(message)")
    }
  }
}

/// The fixture's file contents. Plain Swift, so the editor shows real syntax colors.
private enum Template {
  static let modelPath = "Sources/Demo/Model.swift"

  static func initialFiles(projectName: String) -> [String: String] {
    [
      "README.md": """
        # \(projectName)

        A small Swift package that Corc snapshots open as a fixture project.

        - `swift build` builds the `Demo` tool.
        - `swift test` runs the model tests.

        """,
      "Package.swift": """
        // swift-tools-version: 6.0
        import PackageDescription

        let package = Package(
          name: "Demo",
          platforms: [.macOS(.v14)],
          targets: [
            .executableTarget(name: "Demo"),
            .testTarget(name: "DemoTests", dependencies: ["Demo"]),
          ]
        )

        """,
      "Sources/Demo/App.swift": """
        import Foundation

        @main
        struct DemoApp {
          static func main() {
            print("Demo is running")
          }
        }

        """,
      ".gitignore": """
        .build/
        .swiftpm/

        """,
    ]
  }

  static let model = """
    import Foundation

    /// How much of a plan's window an account has used.
    struct Usage: Equatable {
      let used: Int
      let limit: Int

      var fraction: Double {
        limit == 0 ? 0 : Double(used) / Double(limit)
      }
    }

    """

  static let modelEdited = """
    import Foundation

    /// How much of a plan's window an account has used.
    struct Usage: Equatable {
      let used: Int
      let limit: Int

      var fraction: Double {
        limit == 0 ? 0 : min(Double(used) / Double(limit), 1)
      }

      /// Shown in the status bar: "58% left".
      var remainingText: String {
        "\\(Int(((1 - fraction) * 100).rounded()))% left"
      }
    }

    """

  static let modelTests = """
    import XCTest
    @testable import Demo

    final class ModelTests: XCTestCase {
      func testFractionIsUsedOverLimit() {
        XCTAssertEqual(Usage(used: 42, limit: 100).fraction, 0.42)
      }

      func testAnEmptyLimitIsZero() {
        XCTAssertEqual(Usage(used: 3, limit: 0).fraction, 0)
      }
    }

    """

  static let appWithUsage = """
    import Foundation

    @main
    struct DemoApp {
      static func main() {
        let usage = Usage(used: 42, limit: 100)
        print("Demo is running — \\(Int(usage.fraction * 100))% used")
      }
    }

    """

  static let usageBar = """
    import SwiftUI

    /// A thin bar under the window: one account's usage.
    struct UsageBar: View {
      let usage: Usage

      var body: some View {
        HStack(spacing: 8) {
          ProgressView(value: usage.fraction)
            .frame(width: 120)
          Text(usage.remainingText)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
      }
    }

    """
}
