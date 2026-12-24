import CommandOSShell
import Foundation
import SessionAllocation

/// How to read one account's usage: build its probe command, then read the answer. The command is
/// built at probe time, not once, so a config folder deleted later is still never probed (A4).
public struct UsageAccountProbe: Sendable {
  public let subscription: Subscription
  let makeCommand: @Sendable () throws(UsageFailure) -> ProbeCommand
  let parse: @Sendable (_ stdout: Data, _ observedAt: Date) -> ProbeOutcome

  public init(
    subscription: Subscription,
    makeCommand: @escaping @Sendable () throws(UsageFailure) -> ProbeCommand,
    parse: @escaping @Sendable (_ stdout: Data, _ observedAt: Date) -> ProbeOutcome
  ) {
    self.subscription = subscription
    self.makeCommand = makeCommand
    self.parse = parse
  }

  /// The probe for one account the toolchain reports, by its provider (S2.1, S2.2). `configHome` is
  /// the account's `CLAUDE_CONFIG_DIR` / `CODEX_HOME` folder. `removingPrefixes` are the app's
  /// agent-launch strip rules (`AgentLaunchResolver`), applied on top of UsageCore's own (A2).
  /// `baseEnvironment` is read each time the command is built, never here: the app builds its probes
  /// at launch, while its login environment may still be resolving.
  public static func make(
    subscription: Subscription, executablePath: String, configHome: String, claudeDefaultConfigDir: String?,
    baseEnvironment: @autoclosure @escaping @Sendable () -> [String: String], removingPrefixes: [String],
    workingDirectory: URL, timeout: TimeInterval = ProbeCommand.defaultTimeout,
    directoryExists: @escaping @Sendable (String) -> Bool = ProbeFileSystem.directoryExists
  ) -> UsageAccountProbe {
    let base: @Sendable () -> [String: String] = {
      baseEnvironment().filter { key, _ in !removingPrefixes.contains { key.hasPrefix($0) } }
    }
    switch subscription.provider {
    case .claude:
      return .claude(
        subscription: subscription, executablePath: executablePath, configDir: configHome,
        defaultConfigDir: claudeDefaultConfigDir, baseEnvironment: base(), workingDirectory: workingDirectory,
        timeout: timeout, directoryExists: directoryExists)
    case .codex:
      return .codex(
        subscription: subscription, executablePath: executablePath, codexHome: configHome,
        baseEnvironment: base(), workingDirectory: workingDirectory, timeout: timeout,
        directoryExists: directoryExists)
    }
  }

  /// A Claude account: `get_usage` over the CLI's control protocol (A1, A2, A4). `baseEnvironment` is
  /// read each time the command is built.
  public static func claude(
    subscription: Subscription, executablePath: String, configDir: String, defaultConfigDir: String?,
    baseEnvironment: @autoclosure @escaping @Sendable () -> [String: String], workingDirectory: URL,
    timeout: TimeInterval = ProbeCommand.defaultTimeout,
    directoryExists: @escaping @Sendable (String) -> Bool = ProbeFileSystem.directoryExists
  ) -> UsageAccountProbe {
    UsageAccountProbe(
      subscription: subscription,
      makeCommand: { () throws(UsageFailure) in
        try ClaudeUsageProbeCommand.make(
          executablePath: executablePath, configDir: configDir, defaultConfigDir: defaultConfigDir,
          baseEnvironment: baseEnvironment(), workingDirectory: workingDirectory, timeout: timeout,
          directoryExists: directoryExists)
      },
      parse: { stdout, observedAt in ClaudeUsageParser.parse(stdout: stdout, observedAt: observedAt) })
  }

  /// A Codex account: a fresh `app-server --stdio` per poll (A6). `baseEnvironment` is read each time
  /// the command is built.
  public static func codex(
    subscription: Subscription, executablePath: String, codexHome: String,
    baseEnvironment: @autoclosure @escaping @Sendable () -> [String: String], workingDirectory: URL,
    timeout: TimeInterval = ProbeCommand.defaultTimeout,
    directoryExists: @escaping @Sendable (String) -> Bool = ProbeFileSystem.directoryExists
  ) -> UsageAccountProbe {
    UsageAccountProbe(
      subscription: subscription,
      makeCommand: { () throws(UsageFailure) in
        try CodexUsageProbeCommand.make(
          executablePath: executablePath, codexHome: codexHome, baseEnvironment: baseEnvironment(),
          workingDirectory: workingDirectory, timeout: timeout, directoryExists: directoryExists)
      },
      parse: { stdout, observedAt in CodexUsageParser.parse(stdout: stdout, observedAt: observedAt) })
  }

  /// Runs one probe and reads its answer. A command that cannot be built is never run. It is built on
  /// a thread of its own: building it reads the login environment, which at launch waits for the
  /// login shell, and that wait must never hold one of the shared pool's threads.
  func probe(using runner: any ProbeRunning, now: @Sendable () -> Date) async -> ProbeOutcome {
    let command: ProbeCommand
    do {
      command = try await OwnThread.run(makeCommand)
    } catch {
      return .failure(error)
    }
    return interpret(await runner.run(command), observedAt: now())
  }

  /// A process that never started or never answered is a failure, whatever it printed.
  func interpret(_ result: ProbeRunResult, observedAt: Date) -> ProbeOutcome {
    if result.launchFailed { return .failure(.launchFailed) }
    if result.timedOut { return .failure(.timedOut) }
    return parse(result.stdout, observedAt)
  }
}
