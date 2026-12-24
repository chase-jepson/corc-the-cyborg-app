import Foundation

/// What a resolver answered: the base environment, and why it is not the login shell's when it is not.
public struct UserEnvironmentResolution: Sendable, Equatable {
  public let environment: [String: String]
  /// nil when `environment` is the login shell's.
  public let fallback: LoginShellFallback?
  /// Where the one second try at the login shell stands (`ProcessLaunchEnvironment` sets it).
  public let secondTry: LoginShellSecondTry

  public init(
    environment: [String: String], fallback: LoginShellFallback? = nil, secondTry: LoginShellSecondTry = .none
  ) {
    self.environment = environment
    self.fallback = fallback
    self.secondTry = secondTry
  }

  /// The note Settings ▸ Agents shows; nil when the login shell's environment is in use.
  public var settingsNote: String? {
    guard let fallback else { return nil }
    switch secondTry {
    case .none: return fallback.settingsNote
    case .running: return fallback.secondTryRunningNote
    case .failed: return fallback.secondTryFailedNote
    }
  }
}

/// The one second try at the login shell after the first did not answer in time (owner ruling R4,
/// 2026-10-02).
public enum LoginShellSecondTry: Sendable, Equatable {
  /// None runs: the login shell answered, or its fallback is not one a second try can fix.
  case none
  /// It runs in the background (or starts as soon as the first try's shell is reaped). This answer's
  /// basic environment is in use until it answers.
  case running
  /// It fell back too. This answer stays for the rest of the run.
  case failed
}

/// Why agents, shells and git get the app's own environment instead of the login shell's.
public enum LoginShellFallback: Error, Sendable, Equatable {
  /// The shell could not be started (`posix_spawn`'s error number).
  case couldNotStart(errorCode: Int32)
  /// The shell had not printed its environment when this many seconds had passed; everything still
  /// running in its process group was killed.
  case timedOut(after: TimeInterval)
  /// The shell ended without printing its environment: an exit status (0 too), or a signal.
  case endedWithoutEnvironment(BoundedProcessTermination)

  /// The one log line for this fallback. Names only — the shell's file name and the reason — never a
  /// path or a variable's value.
  public func logMessage(shell: String) -> String {
    let name = URL(fileURLWithPath: shell).lastPathComponent
    return "Login shell \(name): \(reason). Agents, shells and git use the app's own environment."
  }

  /// Only a shell that was too slow gets a second try: one that could not start, or ended without
  /// its environment, would fail the same way again (owner ruling R4 covers the slow shell).
  public var isWorthASecondTry: Bool {
    if case .timedOut = self { return true }
    return false
  }

  /// The note Settings ▸ Agents shows while this fallback is in use, with no second try.
  public var settingsNote: String {
    "Your login shell \(reason), so agents, shells and git use Corc's basic environment. \(Self.advice)"
  }

  /// The note while the second try runs: what happens if it works, to the sessions already open, and
  /// what to do if it never ends (a first shell that cannot be reaped holds the second try back).
  var secondTryRunningNote: String {
    "Your login shell \(reason), so agents, shells and git use Corc's basic environment for now. "
      + "Corc is trying once more in the background. If that works, new agents, shells and git get "
      + "your full environment. Sessions already open keep the basic one. If this note stays, check your "
      + "shell startup files, then restart Corc."
  }

  /// The note once the second try fell back too, with its own reason.
  var secondTryFailedNote: String {
    "Your login shell \(reason) on a second try, so agents, shells and git use Corc's basic "
      + "environment. \(Self.advice)"
  }

  private static let advice =
    "PATH and your profile's exports may be missing. Check your shell startup files, then restart Corc."

  private var reason: String {
    switch self {
    case .couldNotStart(let code):
      "could not start (error \(code))"
    case .timedOut(let seconds):
      "did not report its environment within \(Self.seconds(seconds))"
    case .endedWithoutEnvironment(.exited(0)):
      "ended without reporting its environment"
    case .endedWithoutEnvironment(.exited(let status)):
      "exited with status \(status) before reporting its environment"
    case .endedWithoutEnvironment(.signaled(let signal)):
      "was ended by signal \(signal) before reporting its environment"
    }
  }

  /// "10 seconds", "1.5 seconds", "1 second".
  private static func seconds(_ value: TimeInterval) -> String {
    let number = value.rounded() == value ? String(Int(value)) : String(value)
    return value == 1 ? "1 second" : "\(number) seconds"
  }
}
