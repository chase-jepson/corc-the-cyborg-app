import Foundation
import OrchestrationCore

/// The environment of an audit CLI (plan §3.4, A4, O4): the login environment, minus everything that
/// ties the child to a host session or a git repository, minus every way to bill or reach a model
/// the usage guard cannot see, plus the account's config home by the default-home rule. The real
/// HOME stays: Claude finds its sign-in through it (a changed HOME reads as signed out).
public enum AuditEnvironment {
  /// A4. With an API key, `claude -p` bills API credit the usage guard cannot see; a base URL or a
  /// cloud switch sends the audit somewhere else. Whole families go: every `ANTHROPIC_` and `OPENAI_`
  /// variable (keys, tokens, base URLs, custom headers, model overrides) and every
  /// `CLAUDE_CODE_USE_` switch (Bedrock, Vertex, Foundry). Codex's key and its access token (which
  /// replaces the file sign-in) go by name.
  public static let removedBillingPrefixes = ["ANTHROPIC_", "OPENAI_", "CLAUDE_CODE_USE_"]
  public static let removedBillingNames: Set<String> = ["CODEX_API_KEY", "CODEX_ACCESS_TOKEN"]
  /// Never inherited: the account's own home is set again below, or left out for the default home.
  public static let accountHomeNames: Set<String> = ["CLAUDE_CONFIG_DIR", "CODEX_HOME"]
  /// O4: Claude's memory off-switch that still holds if `--settings` is ever dropped (PB0 C7b).
  public static let claudeMemoryOff = ["CLAUDE_CODE_DISABLE_AUTO_MEMORY": "1"]
  /// The working-folder variable, set to the copy's launch folder (as an Own-copy launch does).
  public static let workingDirectoryVariable = AgentLaunchResolver.workingDirectoryVariable
  /// PP3 (A4): every audit CLI starts with this set to its run's tag (`RunProcessTree`), and its
  /// descendants inherit it, so after a crash the launch sweep can find one that left the recorded
  /// tree. Never inherited from the base (it is one of `removedPrefixes`, as for every pane): only
  /// the run sets it.
  public static let runTagVariable = AgentLaunchResolver.auditRunTagVariable

  /// Every prefix dropped from the base: the interactive launch's (host-session markers, `GIT_`,
  /// VS Code, Codex companion) plus the billing families.
  public static var removedPrefixes: [String] {
    AgentLaunchResolver.removedEnvironmentPrefixes + removedBillingPrefixes
  }

  /// `configHome`: the account's `CLAUDE_CONFIG_DIR`. `defaultConfigHome`: Claude's own `~/.claude`;
  /// an account whose home is that folder gets NO `CLAUDE_CONFIG_DIR`, or Claude looks up another
  /// sign-in and reads as signed out (same rule as `AgentLaunchResolver`). `runTag`: the run's tag
  /// (`runTagVariable`); nil only for the `--version` check, which is no audit.
  public static func claude(
    base: [String: String], configHome: String, defaultConfigHome: String?, launchDirectory: URL,
    runTag: String? = nil
  ) throws(AuditCommandError) -> [String: String] {
    guard let home = base["HOME"], !home.isEmpty else { throw .homeMissing }
    let isDefaultHome = defaultConfigHome.map { isSameFolder($0, configHome) } ?? false
    let account = isDefaultHome ? [:] : ["CLAUDE_CONFIG_DIR": configHome]
    let added = account
      .merging(claudeMemoryOff) { _, added in added }
      .merging([
        AgentBannerEnvironment.markerVariable: "1",
        workingDirectoryVariable: launchDirectory.path,
      ]) { _, added in added }
      .merging(runTag.map { [runTagVariable: $0] } ?? [:]) { _, added in added }
    return stripped(base).merging(added) { _, added in added }
  }

  /// A10 (PP8 #2): Codex's audit environment — the same wider strip as Claude's, then every other
  /// `CODEX_` variable too (`CODEX_CONNECTORS_TOKEN` and any sign-in or switch Codex reads; review
  /// LOW-3), then the account's `CODEX_HOME` (always set, as a Codex pane's is: Codex has no
  /// default-home rule to keep), the agent marker, PWD (the copy's launch folder) and the run's tag.
  /// No Claude memory switch: Codex's memory is off in its argv (PB0 V8). `runTag`: nil only for the
  /// `--version` check. Claude's environment keeps the shared strip alone.
  public static func codex(
    base: [String: String], codexHome: String, launchDirectory: URL, runTag: String? = nil
  ) throws(AuditCommandError) -> [String: String] {
    guard let home = base["HOME"], !home.isEmpty else { throw .homeMissing }
    let added = [
      codexHomeVariable: codexHome,
      AgentBannerEnvironment.markerVariable: "1",
      workingDirectoryVariable: launchDirectory.path,
    ].merging(runTag.map { [runTagVariable: $0] } ?? [:]) { _, added in added }
    let kept = stripped(base).filter { key, _ in !key.hasPrefix(codexFamilyPrefix) }
    return kept.merging(added) { _, added in added }
  }

  /// Where Codex keeps an account's sign-in, config and stores.
  public static let codexHomeVariable = "CODEX_HOME"
  /// Every variable Codex reads starts with this; a Codex audit inherits none of them.
  public static let codexFamilyPrefix = "CODEX_"

  /// The base without host-session markers, `GIT_*`, billing variables, inherited account homes and
  /// an inherited run tag.
  public static func stripped(_ base: [String: String]) -> [String: String] {
    let prefixes = removedPrefixes
    return base.filter { key, _ in
      !accountHomeNames.contains(key) && !removedBillingNames.contains(key)
        && !prefixes.contains { key.hasPrefix($0) }
    }
  }

  /// Same folder by canonical spelling (trailing slash, `.` and `..` steps) — no filesystem access.
  static func isSameFolder(_ lhs: String, _ rhs: String) -> Bool {
    URL(fileURLWithPath: lhs).standardizedFileURL.path == URL(fileURLWithPath: rhs).standardizedFileURL.path
  }
}
