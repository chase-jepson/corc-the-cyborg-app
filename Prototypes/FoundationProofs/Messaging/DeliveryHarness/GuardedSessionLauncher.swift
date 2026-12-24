import CryptoKit
import Foundation

public enum GuardedLaunchError: Error, Equatable, Sendable {
  case isolationRefused
  case executableUnreadable
  case executableHashMismatch
}

/// A guarded live session the launcher produced. `identity` is captured at spawn for later
/// identity-validated kills (Task 4 model). `@unchecked Sendable`: `PTYSession` is itself
/// `@unchecked Sendable` and the handle is immutable after construction.
public struct LaunchedSession: @unchecked Sendable {
  public let session: PTYSession
  public let identity: ProcessIdentity?

  public init(session: PTYSession, identity: ProcessIdentity?) {
    self.session = session
    self.identity = identity
  }
}

/// Launches a live provider session under a proof home through the SAME guard the 5b probes use:
/// from-scratch child environment, guard-validated proof home, absolute hash-bound executable
/// (5b mutation 5 covers both the probe and the adapter-launch layers). The GUARD layer
/// (`validateGuards`, `childEnvironment`, `makeConfiguration`) is proven OFFLINE; the actual PTY spawn
/// (`launch`) runs ONLY in a designated live leg.
///
/// This is the O-11 seam: it compiles the Task-4 `PTYSession` + `ProcessIdentity` sources into the
/// Messaging target by DIRECT SOURCE REFERENCE (project.yml). Compile-in XOR framework dependency —
/// the Messaging target NEVER links `TerminalPrototype`, so there is no duplicate type identity.
public struct GuardedSessionLauncher: Sendable {
  public let provider: String
  public let executablePath: String
  public let expectedExecutableSHA256: String
  public let configHomeVariable: String
  public let proofHome: String
  /// The REAL user home. Isolation is via the config-home variable (`CLAUDE_CONFIG_DIR`/`CODEX_HOME`),
  /// NOT via HOME. Claude subscription auth lives in a per-config-dir KEYCHAIN entry that is
  /// HOME-sensitive at read time: overriding `HOME` to the proof home makes `claude auth status` report
  /// logged-out even with the correct `CLAUDE_CONFIG_DIR`. So a live Claude session MUST keep the real
  /// HOME. Codex auth is a file under `CODEX_HOME` (HOME-insensitive), so real HOME is safe there too.
  public let realHome: String
  public let guardValidator: AccountMatrixGuard

  public init(
    provider: String, executablePath: String, expectedExecutableSHA256: String,
    configHomeVariable: String, proofHome: String, realHome: String, guardValidator: AccountMatrixGuard
  ) {
    self.provider = provider
    self.executablePath = executablePath
    self.expectedExecutableSHA256 = expectedExecutableSHA256
    self.configHomeVariable = configHomeVariable
    self.proofHome = proofHome
    self.realHome = realHome
    self.guardValidator = guardValidator
  }

  /// The child environment for a LIVE session: the config-home variable at the proof home (isolation),
  /// the REAL HOME (so Claude's per-config-dir Keychain auth resolves — see `realHome`), a minimal PATH,
  /// and auto-update off. For cross-session-messaging legs the `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC`
  /// flag MUST NOT be set — the probe env sets it (correct for version/help), but setting it on a live
  /// leg turns cross-session messaging OFF and the ClaudeCrossSessionAdapter would find no messaging
  /// surface (provider-contracts.md #3).
  public func childEnvironment(
    crossSessionMessaging: Bool, extraEnvironment: [String: String] = [:]
  ) -> [String: String] {
    var environment: [String: String] = [
      configHomeVariable: proofHome,
      "HOME": realHome,
      "PATH": "/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin",
      "DISABLE_AUTOUPDATER": "1",
    ]
    // The Claude subscription credential (Keychain) lookup needs USER: under the minimal child env
    // WITHOUT it, `claude auth status` reads loggedIn:false and a launched session comes up logged-out
    // (executable-probed; auth-status delta recorded in the messaging evidence report). Read it
    // DYNAMICALLY from the parent process (portable; keeps the literal username out of source). Set
    // before the extraEnvironment merge so it is never overridden. Additive, like realHome/HOME.
    if let user = ProcessInfo.processInfo.environment["USER"], !user.isEmpty {
      environment["USER"] = user
    }
    if !crossSessionMessaging {
      environment["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"] = "1"
    }
    // Additive live wiring (e.g. COMMANDOS_HOOK_DROP so the seeded boundary hook can append signals).
    // Extras NEVER override the guard-critical keys above (config-home isolation + real HOME).
    for (key, value) in extraEnvironment where environment[key] == nil {
      environment[key] = value
    }
    return environment
  }

  /// Validate proof-home isolation AND hash-bind the executable BEFORE any spawn. A launcher that
  /// cannot prove its home isolation or whose executable hash does not match REFUSES to run.
  public func validateGuards() throws {
    do {
      try guardValidator.validate(accountHomePath: proofHome)
    } catch {
      throw GuardedLaunchError.isolationRefused
    }
    guard let data = FileManager.default.contents(atPath: executablePath) else {
      throw GuardedLaunchError.executableUnreadable
    }
    let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    guard hash == expectedExecutableSHA256 else {
      throw GuardedLaunchError.executableHashMismatch
    }
  }

  /// Build the PTY configuration for a live launch. Does NOT spawn — offline-testable. `workingDirectory`
  /// (additive) runs the session inside its seeded proof workspace; `extraEnvironment` adds live-wiring
  /// vars (e.g. the hook-drop path) without touching the guard-critical isolation vars.
  public func makeConfiguration(
    arguments: [String], crossSessionMessaging: Bool,
    extraEnvironment: [String: String] = [:], workingDirectory: String? = nil
  ) -> PTYSession.Configuration {
    PTYSession.Configuration(
      harnessPath: executablePath,
      arguments: arguments,
      environment: childEnvironment(
        crossSessionMessaging: crossSessionMessaging, extraEnvironment: extraEnvironment),
      workingDirectory: workingDirectory)
  }

  /// Launch the guarded live session (LIVE ONLY — spawns via `PTYSession.start()`). Validates the
  /// guards + hash first, then captures the spawn identity for later identity-validated kills.
  public func launch(
    arguments: [String], crossSessionMessaging: Bool,
    extraEnvironment: [String: String] = [:], workingDirectory: String? = nil
  ) throws -> LaunchedSession {
    try validateGuards()
    let session = PTYSession(
      configuration: makeConfiguration(
        arguments: arguments, crossSessionMessaging: crossSessionMessaging,
        extraEnvironment: extraEnvironment, workingDirectory: workingDirectory))
    try session.start()
    return LaunchedSession(session: session, identity: ProcessIdentity.capture(pid: session.childPID))
  }
}
