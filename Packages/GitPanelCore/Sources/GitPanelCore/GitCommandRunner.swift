import Foundation
import CommandOSShell

public struct GitProcessResult: Equatable, Sendable {
  public let standardOutput: Data
  public let standardError: String
  public let exitStatus: Int32
  public var succeeded: Bool { exitStatus == 0 }

  public init(standardOutput: Data, standardError: String, exitStatus: Int32) {
    self.standardOutput = standardOutput
    self.standardError = standardError
    self.exitStatus = exitStatus
  }
}

/// A `git` invocation exited non-zero. `errorDescription` surfaces stderr directly — that's the
/// message a git panel should show, not a generic wrapper.
public struct GitProcessFailure: Error, Equatable, Sendable {
  public let arguments: [String]
  public let exitStatus: Int32
  public let standardError: String

  public init(arguments: [String], exitStatus: Int32, standardError: String) {
    self.arguments = arguments
    self.exitStatus = exitStatus
    self.standardError = standardError
  }
}

extension GitProcessFailure: LocalizedError {
  public var errorDescription: String? {
    let trimmed = standardError.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmed.isEmpty { return trimmed }
    let command = (["git"] + arguments).joined(separator: " ")
    return "`\(command)` exited with status \(exitStatus)"
  }
}

public protocol GitCommandRunning: Sendable {
  func run(_ arguments: [String], in directory: URL, standardInput: Data?) async throws -> GitProcessResult
  /// A requirement (with a default below), so a call through `any GitCommandRunning` reaches the
  /// conforming runner's own version.
  func runCancellable(_ arguments: [String], in directory: URL) async throws -> GitProcessResult
  /// `runCancellable` with data piped to git's stdin (e.g. revisions for `--stdin`).
  func runCancellable(_ arguments: [String], in directory: URL, standardInput: Data?) async throws -> GitProcessResult
}

/// Thrown before launching git when an argument list is longer than `GitCommandRunner.maxArgumentCount`.
/// Foundation's `Process` raises an Objective-C exception (which Swift can't catch — the app aborts)
/// for very long argument lists; callers with unbounded input must pass it on stdin instead.
public struct GitTooManyArguments: Error, Equatable, Sendable {
  public let count: Int
}

extension GitCommandRunning {
  public func run(_ arguments: [String], in directory: URL) async throws -> GitProcessResult {
    try await run(arguments, in: directory, standardInput: nil)
  }

  /// Like `run`, but cancelling the calling task stops git — with every process it started — and
  /// throws `CancellationError`. Opt-in: a plain `run` always lets git finish, so a view going away
  /// can never kill a commit or push halfway. Runners that can't stop git just run it.
  public func runCancellable(_ arguments: [String], in directory: URL) async throws -> GitProcessResult {
    try await run(arguments, in: directory, standardInput: nil)
  }

  public func runCancellable(
    _ arguments: [String], in directory: URL, standardInput: Data?
  ) async throws -> GitProcessResult {
    guard let standardInput else { return try await runCancellable(arguments, in: directory) }
    return try await run(arguments, in: directory, standardInput: standardInput)
  }
}

/// Shells to the system `git` via `Process`, off the calling actor (`Task.detached`, so a call from
/// the (@MainActor) UI never blocks it). Builds its child environment from the shared
/// `ProcessLaunchEnvironment` — the user's real PATH/HOME/profile — so credential helpers, SSH, GPG
/// signing, and CLI resolution all work exactly as they do in Chase's terminal.
public struct GitCommandRunner: GitCommandRunning {
  /// Well under the count at which `Process.run()` raised an uncatchable exception (4096+ in the
  /// round-4 review). Longer lists throw `GitTooManyArguments` instead.
  public static let maxArgumentCount = 4000

  private let launchEnvironment: ProcessLaunchEnvironment
  private let environmentOverrides: [String: String]

  /// `environmentOverrides` are layered on top of the launch environment — e.g. `LC_ALL=C` for a
  /// caller that reads git's English messages. The GIT_* strip still applies to the result, so an
  /// override can never reintroduce a GIT_* variable. (The runner then sets its own: `GitFolderPrograms`.)
  public init(launchEnvironment: ProcessLaunchEnvironment, environmentOverrides: [String: String] = [:]) {
    self.launchEnvironment = launchEnvironment
    self.environmentOverrides = environmentOverrides
  }

  public func run(_ arguments: [String], in directory: URL, standardInput: Data?) async throws -> GitProcessResult {
    try await Self.onOwnThread { [self] in
      try Self.runSynchronously(
        arguments, in: directory, environment: childEnvironment, standardInput: standardInput, cancellation: nil)
    }
  }

  public func runCancellable(_ arguments: [String], in directory: URL) async throws -> GitProcessResult {
    try await runCancellable(arguments, in: directory, standardInput: nil)
  }

  public func runCancellable(
    _ arguments: [String], in directory: URL, standardInput: Data?
  ) async throws -> GitProcessResult {
    let cancellation = GitRunCancellation()
    return try await withTaskCancellationHandler {
      try await Self.onOwnThread { [self] in
        try Self.runSynchronously(
          arguments, in: directory, environment: childEnvironment, standardInput: standardInput,
          cancellation: cancellation)
      }
    } onCancel: {
      cancellation.cancel()
    }
  }

  /// Each run blocks one thread for as long as git runs — its own, never a shared pool's: a pool
  /// thread stuck behind a stray process would starve every later run (review M-B). The environment
  /// is read there too: at launch a read waits for the login shell (`ProcessLaunchEnvironment`).
  private static func onOwnThread<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
      Thread.detachNewThread { continuation.resume(with: Result { try body() }) }
    }
  }

  private var childEnvironment: [String: String] {
    Self.strippingGitEnvironment(launchEnvironment.childEnvironment(overriding: environmentOverrides))
  }

  /// Removes every `GIT_*` variable from the child environment. This runner always operates on an
  /// explicit `directory` — an ambient `GIT_DIR` / `GIT_WORK_TREE` / `GIT_INDEX_FILE` (set by, e.g.,
  /// a pre-push or pre-commit hook's own exec environment, which git populates with the INVOKING
  /// repo's paths) overrides git's normal cwd-based discovery and silently redirects every git call
  /// onto a DIFFERENT repository than the one this call was scoped to. That is not hypothetical: it
  /// is exactly how this package's own integration tests, run from inside a pre-push hook, ended up
  /// committing their throwaway fixtures onto the real branch being pushed instead of their isolated
  /// temp repos. `ProcessLaunchEnvironment`'s base is the real login/process environment on purpose
  /// (PATH, HOME, credential helpers) — GIT_* is the one family that must never pass through.
  static func strippingGitEnvironment(_ environment: [String: String]) -> [String: String] {
    environment.filter { !$0.key.hasPrefix("GIT_") }
  }

  /// Runs git so that a command that only reads starts no program the folder's own settings name
  /// (`GitFolderPrograms`).
  private static func runSynchronously(
    _ arguments: [String], in directory: URL, environment: [String: String], standardInput: Data?,
    cancellation: GitRunCancellation?
  ) throws -> GitProcessResult {
    if cancellation?.isCancelled == true { throw CancellationError() }
    let parts = GitFolderPrograms.Parts(arguments)
    var environment = environment
    if parts.isRead { environment.merge(GitFolderPrograms.noLazyFetch) { _, new in new } }
    let overrides = try folderOverrides(
      for: parts, of: arguments, in: directory, environment: environment.merging(GitFolderPrograms.noLazyFetch) { _, new in new },
      cancellation: cancellation)
    environment.merge(GitFolderPrograms.environment(overrides)) { _, new in new }
    if cancellation?.isCancelled == true { throw CancellationError() }
    return try launch(
      arguments, in: directory, environment: environment, standardInput: standardInput, cancellation: cancellation)
  }

  /// `GitFolderPrograms.overrides`, with real git. A failed lookup is reported as a failure of the command itself,
  /// in git's own words.
  private static func folderOverrides(
    for parts: GitFolderPrograms.Parts, of arguments: [String], in directory: URL, environment: [String: String],
    cancellation: GitRunCancellation?
  ) throws -> [GitFolderSettings.Override] {
    do {
      return try GitFolderPrograms.overrides(for: parts, in: directory) { lookup, folder in
        try launch(lookup, in: folder, environment: environment, standardInput: nil, cancellation: cancellation).standardOutput
      }
    } catch let failure as GitProcessFailure {
      throw GitProcessFailure(
        arguments: arguments, exitStatus: failure.exitStatus, standardError: failure.standardError)
    }
  }

  private static func launch(
    _ arguments: [String], in directory: URL, environment: [String: String], standardInput: Data?,
    cancellation: GitRunCancellation?
  ) throws -> GitProcessResult {
    guard arguments.count <= maxArgumentCount else { throw GitTooManyArguments(count: arguments.count) }
    let process = Process()
    // `/usr/bin/env git` (not a hardcoded git path) so resolution follows the SAME PATH the child
    // environment carries — consistent with "shell to the user's real git", not our own guess.
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["git"] + GitFolderPrograms.arguments(arguments)
    process.currentDirectoryURL = directory
    process.environment = environment

    let stdoutPipe = Pipe()
    let stderrPipe = Pipe()
    process.standardOutput = stdoutPipe
    process.standardError = stderrPipe

    let stdinPipe = Pipe()
    process.standardInput = standardInput == nil ? FileHandle.nullDevice : stdinPipe

    // Exit is observed through the termination handler: `waitUntilExit` on a plain thread spins the
    // run loop in ~50 ms slices, which cost every git call that much. Foundation has reaped git by
    // then, so the pid is forgotten right there — a later cancel can't hit a reused pid.
    let exit = GitProcessExit()
    process.terminationHandler = { _ in
      cancellation?.exited()
      exit.signal()
    }
    if cancellation?.isCancelled == true { throw CancellationError() }
    cancellation?.starting()
    try process.run()
    cancellation?.started(process.processIdentifier)

    let collected = try GitOutputCollector.collect(
      stdout: stdoutPipe.fileHandleForReading, stderr: stderrPipe.fileHandleForReading,
      stdin: standardInput.map { (stdinPipe.fileHandleForWriting, $0) }, exit: exit, cancellation: cancellation)
    exit.wait()
    if cancellation?.isCancelled == true { throw CancellationError() }
    let (stdoutData, stderrData) = (collected.stdout, collected.stderr)
    if !collected.readAllOutput {
      throw GitProcessFailure(
        arguments: arguments, exitStatus: process.terminationStatus, standardError: "Corc could not read all of git's output.")
    }
    if !collected.wroteAllInput {
      throw GitProcessFailure(
        arguments: arguments, exitStatus: process.terminationStatus,
        standardError: "git didn't read all of its input. " + (String(data: stderrData, encoding: .utf8) ?? ""))
    }

    let stderrString = String(data: stderrData, encoding: .utf8) ?? ""
    let result = GitProcessResult(standardOutput: stdoutData, standardError: stderrString, exitStatus: process.terminationStatus)
    guard result.succeeded else {
      throw GitProcessFailure(arguments: arguments, exitStatus: result.exitStatus, standardError: stderrString)
    }
    return result
  }
}
