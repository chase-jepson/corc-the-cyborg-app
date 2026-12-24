import Foundation
import SessionAllocation

/// How to check one account's sign-in (provider parity PP5, Q6): build its command, run it, read the
/// answer. The command is built at check time, not once, so a folder deleted or never set up later is
/// still never checked. Anything unclear — skipped, failed to start, stopped, a signal, an unreadable
/// reply — is `unknown`, never "signed out".
public struct SignInProbe: Sendable {
  public let subscription: Subscription
  let makeCommand: @Sendable () throws(SignInSkip) -> SignInCommand
  let parse: @Sendable (_ exitCode: Int32, _ stdout: Data, _ stderr: Data) -> SignInSignal

  public init(
    subscription: Subscription, makeCommand: @escaping @Sendable () throws(SignInSkip) -> SignInCommand,
    parse: @escaping @Sendable (_ exitCode: Int32, _ stdout: Data, _ stderr: Data) -> SignInSignal
  ) {
    self.subscription = subscription
    self.makeCommand = makeCommand
    self.parse = parse
  }

  /// The check for one account the toolchain reports, by its provider. The environment follows the
  /// usage probe's rules (`UsageAccountProbe.make`): the caller's `removingPrefixes` (the app's
  /// agent-launch strip), then `ProbeEnvironment`'s — host-session and git variables, other accounts'
  /// folders, and every `BillingEnvironment` name (PP2a). `baseEnvironment` is read each time the
  /// command is built, never here: the app builds its checks at launch, while its login environment may
  /// still be resolving.
  public static func make(
    subscription: Subscription, executablePath: String, configHome: String, claudeDefaultConfigDir: String?,
    baseEnvironment: @autoclosure @escaping @Sendable () -> [String: String], removingPrefixes: [String],
    workingDirectory: URL, timeout: TimeInterval = SignInCommand.defaultTimeout,
    directoryExists: @escaping @Sendable (String) -> Bool = ProbeFileSystem.directoryExists,
    fileExists: @escaping @Sendable (String) -> Bool = ProbeFileSystem.fileExists,
    codexCredentialStore: @escaping @Sendable (String) -> CodexCredentialStore = {
      CodexCredentialStore.read(codexHome: $0)
    }
  ) -> SignInProbe {
    let base: @Sendable () -> [String: String] = {
      baseEnvironment().filter { key, _ in !removingPrefixes.contains { key.hasPrefix($0) } }
    }
    switch subscription.provider {
    case .claude:
      return SignInProbe(
        subscription: subscription,
        makeCommand: { () throws(SignInSkip) in
          try ClaudeSignInCommand.make(
            executablePath: executablePath, configDir: configHome, defaultConfigDir: claudeDefaultConfigDir,
            baseEnvironment: base(), workingDirectory: workingDirectory, timeout: timeout,
            directoryExists: directoryExists, fileExists: fileExists)
        },
        parse: { exitCode, stdout, _ in ClaudeSignInParser.signal(exitCode: exitCode, stdout: stdout) })
    case .codex:
      return SignInProbe(
        subscription: subscription,
        makeCommand: { () throws(SignInSkip) in
          try CodexSignInCommand.make(
            executablePath: executablePath, codexHome: configHome, baseEnvironment: base(),
            workingDirectory: workingDirectory, timeout: timeout, directoryExists: directoryExists,
            credentialStore: codexCredentialStore)
        },
        parse: { exitCode, stdout, stderr in
          CodexSignInParser.signal(exitCode: exitCode, stdout: stdout, stderr: stderr)
        })
    }
  }

  /// Runs one check and reads its answer. A command that cannot be built is never run.
  func check(using runner: any SignInRunning) async -> SignInSignal {
    guard case .success(let command) = await Self.build(makeCommand) else { return .unknown }
    return interpret(await runner.run(command))
  }

  /// A process that never started, was stopped or died by a signal says nothing, whatever it printed.
  func interpret(_ result: SignInRunResult) -> SignInSignal {
    guard let exitCode = result.exitCode else { return .unknown }
    return parse(exitCode, result.stdout, result.stderr)
  }

  /// Building reads the login environment, which waits for the login shell at launch
  /// (`ProcessLaunchEnvironment`): on a thread of its own, never the main actor's or Swift's shared pool.
  private static func build(
    _ makeCommand: @escaping @Sendable () throws(SignInSkip) -> SignInCommand
  ) async -> Result<SignInCommand, SignInSkip> {
    await withCheckedContinuation { continuation in
      Thread.detachNewThread {
        continuation.resume(returning: Result { () throws(SignInSkip) in try makeCommand() })
      }
    }
  }
}
