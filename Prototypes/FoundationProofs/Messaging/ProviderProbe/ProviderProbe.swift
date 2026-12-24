import CryptoKit
import Foundation
import ProofHarness

public enum ProviderProbeError: Error, Equatable, Sendable {
  /// The child environment did not point the provider's config-home variable at a validated scratch
  /// home — the probe REFUSES to run rather than risk touching a daily-driver home (5b mutation 5).
  case isolationRefused
  case cliUnavailable
  case executableHashUnavailable
  case emptyVersion
}

/// The raw, provider-neutral result of a probe invocation. `version` is ALWAYS parsed from the live
/// invocation's output — never hardcoded — so it is hash-bound to the executable that produced it
/// (5b mutation 1).
public struct ProbeInvocation: Sendable, Equatable {
  /// The recorded CLI ARTIFACT path — the file whose SHA-256 is `executableSHA256`. For Codex this is
  /// `codex.js` while the executing binary is `node`; the artifact, not the launcher, is the
  /// version-bound identity.
  public let executablePath: String
  public let executableSHA256: String
  public let version: String
  public let standardOutput: String

  public init(executablePath: String, executableSHA256: String, version: String, standardOutput: String) {
    self.executablePath = executablePath
    self.executableSHA256 = executableSHA256
    self.version = version
    self.standardOutput = standardOutput
  }
}

/// The minimal result a probe needs from a CLI invocation: an exit status and captured stdout. The
/// real runner adapts `RedactedProcessRunner`; a fake runner supplies these directly so offline
/// mutation tests never spawn a real CLI.
public struct ProbeRunResult: Sendable, Equatable {
  public let terminationStatus: Int32
  public let standardOutput: String

  public init(terminationStatus: Int32, standardOutput: String) {
    self.terminationStatus = terminationStatus
    self.standardOutput = standardOutput
  }
}

/// Shared probe machinery: from-scratch child-env isolation, absolute hash-bound executable, and a
/// runtime-derived version. The process runner is INJECTED so the offline mutation tests exercise
/// every guard against a fake transport — a probe never spawns a real CLI under test unless the test
/// explicitly supplies the real runner.
public struct ProviderProbe: Sendable {
  public typealias Runner = @Sendable (RedactedProcessRequest) throws -> ProbeRunResult

  public let provider: String
  /// The provider config-home environment variable — `CLAUDE_CONFIG_DIR` or `CODEX_HOME`.
  public let configHomeVariable: String
  public let executablePath: String
  /// The CLI artifact whose SHA-256 is recorded and hash-bound to the version. For Claude this is the
  /// executable itself; for Codex it is `codex.js` (the executable is `node`).
  public let hashArtifactPath: String
  public let scratchHome: String
  public let guardValidator: AccountMatrixGuard
  public let runner: Runner

  public init(
    provider: String,
    configHomeVariable: String,
    executablePath: String,
    hashArtifactPath: String? = nil,
    scratchHome: String,
    guardValidator: AccountMatrixGuard,
    runner: @escaping Runner
  ) {
    self.provider = provider
    self.configHomeVariable = configHomeVariable
    self.executablePath = executablePath
    self.hashArtifactPath = hashArtifactPath ?? executablePath
    self.scratchHome = scratchHome
    self.guardValidator = guardValidator
    self.runner = runner
  }

  /// Builds the from-scratch child environment for a probe invocation: ONLY the config-home var
  /// (pointed at the scratch home), a minimal `PATH`, `HOME` at the scratch home, and the documented
  /// auto-update-disable flags. Nothing is inherited from the test process.
  public func childEnvironment(extra: [String: String] = [:]) -> [String: String] {
    var environment: [String: String] = [
      configHomeVariable: scratchHome,
      "HOME": scratchHome,
      "PATH": "/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin",
      "DISABLE_AUTOUPDATER": "1",
      "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
    ]
    for (key, value) in extra {
      environment[key] = value
    }
    return environment
  }

  /// Refuses unless the child environment points the config-home variable at a scratch home that the
  /// AccountMatrixGuard accepts (not a daily-driver home, not inside the repo, under the proof-home
  /// root). 5b mutation 5 deletes this guard — the isolation-refusal test then sees a spawn where a
  /// refusal was required.
  public func validateIsolation(environment: [String: String]) throws {
    guard let home = environment[configHomeVariable], !home.isEmpty else {
      throw ProviderProbeError.isolationRefused
    }
    do {
      try guardValidator.validate(accountHomePath: home)
    } catch {
      throw ProviderProbeError.isolationRefused
    }
  }

  /// Runs the provider CLI with the given arguments under a validated, isolated child environment and
  /// returns a runtime-derived invocation record. Never spawns until isolation validates.
  public func invoke(arguments: [String], versionArguments: [String]) throws -> ProbeInvocation {
    let environment = childEnvironment()
    try validateIsolation(environment: environment)

    let executableSHA256 = try Self.sha256OfFile(at: hashArtifactPath)

    let versionResult = try runner(
      RedactedProcessRequest(
        executable: executablePath,
        arguments: versionArguments,
        environment: environment,
        workingDirectory: nil,
        timeout: 30
      )
    )
    guard versionResult.terminationStatus == 0 else {
      throw ProviderProbeError.cliUnavailable
    }
    // MUTATION POINT (5b-1): the version is parsed from the LIVE invocation, never hardcoded.
    let version = versionResult.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !version.isEmpty else {
      throw ProviderProbeError.emptyVersion
    }

    var standardOutput = versionResult.standardOutput
    if arguments != versionArguments {
      let result = try runner(
        RedactedProcessRequest(
          executable: executablePath,
          arguments: arguments,
          environment: environment,
          workingDirectory: nil,
          timeout: 30
        )
      )
      standardOutput = result.standardOutput
    }

    return ProbeInvocation(
      executablePath: hashArtifactPath,
      executableSHA256: executableSHA256,
      version: version,
      standardOutput: standardOutput
    )
  }

  static func sha256OfFile(at path: String) throws -> String {
    guard let data = FileManager.default.contents(atPath: path) else {
      throw ProviderProbeError.executableHashUnavailable
    }
    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }
}
