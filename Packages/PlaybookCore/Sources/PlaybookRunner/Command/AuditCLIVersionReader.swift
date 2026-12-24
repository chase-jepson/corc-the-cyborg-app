import CommandOSShell
import Foundation

/// Reads what the installed CLI says its version is (`<cli> --version`), bounded, so the run can
/// check the pin before anything spends (plan §3.3 step 3). The init attestation checks the version
/// again inside the run, so an update between the two cannot slip through.
public enum AuditCLIVersionReader {
  public static let timeout: TimeInterval = 15

  /// `environment`: the audit environment (never the app's own). `workingDirectory`: a neutral
  /// folder, never a project. Returns the first stdout line on a clean exit.
  public static func read(
    executableURL: URL, environment: [String: String], workingDirectory: URL,
    timeout: TimeInterval = AuditCLIVersionReader.timeout
  ) async -> Result<String, AuditCommandError> {
    let spec = BoundedProcessSpec(
      executableURL: executableURL, arguments: ["--version"], environment: environment,
      workingDirectory: workingDirectory, standardInput: Data(), inputEnd: .afterInput, timeout: timeout,
      killGrace: 0.5, stdoutLimit: 4_096, stderrLimit: 4_096)
    let result = await BoundedProcess().run(spec)
    let firstLine = String(decoding: result.stdout, as: UTF8.self)
      .split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
    guard result.termination == .exited(0), result.stop == nil, !firstLine.isEmpty else {
      let why = result.launchFailed ? "it did not start" : result.stop != nil ? "no answer in time" : "no version line"
      return .failure(.unreadableVersion(why))
    }
    return .success(firstLine)
  }
}
