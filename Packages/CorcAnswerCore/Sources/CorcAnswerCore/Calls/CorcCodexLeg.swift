import CommandOSShell
import Foundation
@_spi(CorcAnswer) import PlaybookRunner

/// The Codex leg (plan §4.5, MUST-1, SHOULD-H; item 5): read the exact version, find Corc's own list
/// for it (none: no `codex exec`, the local lookup answers), check the sign-in locally (`codex login
/// status`, about 30 ms: a signed-out `exec` sends unauthenticated requests for up to 45 s, P0 X16),
/// then one call through PlaybookRunner's seam (`CorcCodexFence`): the audit's full fence, Corc's
/// stricter kills, and the reply from the report file or the last `agent_message`.
enum CorcCodexLeg {
  static func run(
    _ account: CorcAccount, input: String, work: CorcWorkFolder.Prepared, places: CorcPlaces,
    limits: CorcCallLimits, control: BoundedProcessControl, process: BoundedProcess, lists: [CorcCodexToolList],
    listFolders: [URL], fence: CorcCodexFenceAccess
  ) async -> CorcLegOutcome {
    guard account.executablePath.hasPrefix("/"),
      let stripped = try? AuditEnvironment.codex(
        base: places.baseEnvironment, codexHome: account.configHome, launchDirectory: work.work)
    else { return .failed }
    // The seam sets the same ceiling on `exec` (`CorcCodexFence`): the work folder's parent.
    let environment = stripped.merging([CorcWorkFolder.gitCeilingVariable: work.gitCeiling]) { _, ceiling in ceiling }
    let check = { (arguments: [String]) in
      await process.run(
        BoundedProcessSpec(
          executableURL: URL(fileURLWithPath: account.executablePath), arguments: arguments,
          environment: environment, workingDirectory: work.work, standardInput: Data(), inputEnd: .afterInput,
          timeout: limits.checkTimeLimit, killGrace: limits.killGrace, stdoutLimit: 4_096, stderrLimit: 4_096),
        control: control)
    }
    let version = await check(["--version"])
    guard version.termination == .exited(0), version.stop == nil, let line = firstLine(version.stdout) else {
      return .failed
    }
    guard let list = CorcCodexToolList.list(forVersionLine: line, in: lists) else { return .lookup(.codexNotChecked) }
    guard let catalog = list.catalog(searching: listFolders) else { return .failed }
    let signIn = await check(["login", "status"])
    // P0 X18: signed out, `login status` exits 1 ("Not logged in").
    guard signIn.stop == nil, case .exited(let code) = signIn.termination else { return .failed }
    guard code == 0 else { return .signedOut }
    guard (try? CorcWorkFolder.clearReport(work)) != nil else { return .failed }
    let request = CorcCodexRequest(
      executablePath: account.executablePath, codexHome: account.configHome, reportedVersion: line, catalog: catalog,
      workFolder: work.work, reportFile: work.reportFile, prompt: Data(input.utf8), timeLimit: limits.codexTimeLimit,
      killGrace: limits.killGrace, outputLimit: limits.outputLimit, baseEnvironment: places.baseEnvironment)
    guard case .success(let outcome) = await fence.run(request, control) else { return .failed }
    guard outcome.violation == nil, outcome.stop == nil, outcome.termination == .exited(0),
      let reply = outcome.reply, !reply.isError, let report = reply.report
    else { return .failed }
    return .reply(report)
  }

  /// The first line a check printed, trimmed; nil when it printed none.
  static func firstLine(_ stdout: Data) -> String? {
    String(decoding: stdout, as: UTF8.self).split(whereSeparator: \.isNewline).first
      .map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
  }
}

/// The seam as the Codex leg uses it: whether the gate is open, and one call. `live` is the only one the
/// App can get: tests build theirs past the gate (a testable import), against fake CLIs.
struct CorcCodexFenceAccess: Sendable {
  let isOpen: @Sendable () -> Bool
  let run: @Sendable (CorcCodexRequest, BoundedProcessControl) async -> Result<CorcCodexOutcome, AuditCommandError>

  static let live = CorcCodexFenceAccess(
    isOpen: { CorcCodexFence.isOpen },
    run: { request, control in
      do throws(AuditCommandError) {
        let command = try CorcCodexFence.make(request)
        return .success(await CorcCodexFence.run(command, control: control))
      } catch {
        return .failure(error)
      }
    })
}
