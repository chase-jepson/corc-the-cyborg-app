import Foundation
import PlaybookCore

/// What Claude's `system/init` event must show before the first turn (plan A2, C5, O3).
public struct ClaudeInitExpectation: Equatable, Sendable {
  /// The model asked for: a family alias (`haiku`, `fable`, `opus[1m]`) or a full `claude-…` id.
  public let model: String
  /// The only tools the CLI may load.
  public let tools: Set<String>
  public let pinnedMinorVersions: [AuditCLIMinorVersion]
  /// The copy's launch folder as `realpath` spells it: the root `--restricted` confines the file
  /// tools to. Claude reports its working folder that way whatever spelling it was started with.
  public let workingDirectory: String
  /// Any CLI version passes, as long as the init names one that reads as `x.y.z` (a missing or odd
  /// field still fails closed). False for an audit, whose minors are pinned. True only through
  /// `anyVersion`: Corc's answers (step 6 K1) follow Chase's any-version ruling (2026-10-23).
  public let acceptsAnyVersion: Bool

  public init(
    model: String, tools: Set<String>, pinnedMinorVersions: [AuditCLIMinorVersion], workingDirectory: String
  ) {
    self.init(
      model: model, tools: tools, pinnedMinorVersions: pinnedMinorVersions, workingDirectory: workingDirectory,
      acceptsAnyVersion: false)
  }

  private init(
    model: String, tools: Set<String>, pinnedMinorVersions: [AuditCLIMinorVersion], workingDirectory: String,
    acceptsAnyVersion: Bool
  ) {
    self.model = model
    self.tools = tools
    self.pinnedMinorVersions = pinnedMinorVersions
    self.workingDirectory = workingDirectory
    self.acceptsAnyVersion = acceptsAnyVersion
  }

  /// Every other field as `init` checks it, with no version pin.
  public static func anyVersion(model: String, tools: Set<String>, workingDirectory: String) -> ClaudeInitExpectation {
    ClaudeInitExpectation(
      model: model, tools: tools, pinnedMinorVersions: [], workingDirectory: workingDirectory, acceptsAnyVersion: true)
  }
}

/// One way an init event broke the attestation. Each carries what Claude reported (`missing` when
/// the field was absent or not the expected shape — a changed contract fails closed).
public enum ClaudeInitMismatch: Equatable, Sendable, CustomStringConvertible {
  /// Tools outside the allowed set.
  case tools([String])
  /// MCP servers present (their names).
  case mcpServers([String])
  /// Plugins that are not CLI built-ins (their names).
  case plugins([String])
  case permissionMode(String)
  /// Anything but `none` means an API key is in play, billed outside the usage guard (A4).
  case apiKeySource(String)
  /// A name Claude does not know comes back as it was asked (live, QA pass 4: `qa-no-such-model`).
  case model(requested: String, reported: String)
  /// A version outside the pinned minors.
  case version(String)
  /// Another working folder than the copy: `--restricted` would confine the tools there instead.
  case workingDirectory(String)

  public static let missing = "missing"

  public var description: String {
    switch self {
    case .tools(let names): "tools \(names.joined(separator: ", "))"
    case .mcpServers(let names): "MCP servers \(names.joined(separator: ", "))"
    case .plugins(let names): "plugins \(names.joined(separator: ", "))"
    case .permissionMode(let mode): "permission mode \(mode)"
    case .apiKeySource(let source): "API key source \(source)"
    case .model(let requested, let reported) where reported.lowercased() == requested.lowercased():
      "model \(reported), a name it did not recognize"
    case .model(let requested, let reported): "model \(reported) (asked for \(requested))"
    case .version(let version): "CLI version \(version)"
    case .workingDirectory(let folder): "working folder \(folder)"
    }
  }
}

/// The init check (A2 as amended by O3). Pass = tools ⊆ the allowed set, no MCP servers, only
/// built-in plugins (`path` "builtin" and `source` ending "@builtin" — 2.1.286 keeps two under
/// `--restricted`), permission mode `dontAsk`, API key source `none`, the requested model, a
/// pinned CLI version, and the copy as working folder. Anything else — including a missing field — is a mismatch, and the run kills
/// the CLI before its first turn.
public enum ClaudeInitAttestation {
  public static let requiredPermissionMode = "dontAsk"
  public static let requiredAPIKeySource = "none"
  static let builtinPluginPath = "builtin"
  static let builtinPluginSourceSuffix = "@builtin"

  /// Every mismatch in `event` (a decoded `system/init` object); empty = pass.
  public static func check(_ event: [String: Any], against expectation: ClaudeInitExpectation) -> [ClaudeInitMismatch] {
    [
      toolsMismatch(event["tools"], allowed: expectation.tools),
      mcpServersMismatch(event["mcp_servers"]),
      pluginsMismatch(event["plugins"]),
      stringMismatch(event["permissionMode"], equals: requiredPermissionMode, ClaudeInitMismatch.permissionMode),
      stringMismatch(event["apiKeySource"], equals: requiredAPIKeySource, ClaudeInitMismatch.apiKeySource),
      modelMismatch(event["model"], requested: expectation.model),
      versionMismatch(
        event["claude_code_version"], pinned: expectation.pinnedMinorVersions,
        acceptsAny: expectation.acceptsAnyVersion),
      stringMismatch(event["cwd"], equals: expectation.workingDirectory, ClaudeInitMismatch.workingDirectory),
    ].compactMap { $0 }
  }

  /// Claude's naming rule (`ClaudeModelName`, shared with the Playbooks window's R19 warning). A name
  /// without `claude-` is a family alias: it matches that family's full id (`fable` →
  /// `claude-fable-5-1`, `haiku` → `claude-haiku-4-5-20251001`). A full `claude-…` id must come back
  /// exactly (live: `claude-haiku-4-5` is reported as itself). Either way an optional `[…]` suffix
  /// (`opus[1m]` → `claude-opus-5-5[1m]`) must be the same on both sides — asking for none and
  /// getting one is a mismatch too. Case never counts.
  public static func modelMatches(requested: String, reported: String) -> Bool {
    let asked = ClaudeModelName.parts(requested)
    let got = ClaudeModelName.parts(reported)
    guard asked.suffix == got.suffix else { return false }
    if asked.base.hasPrefix("claude-") { return got.base == asked.base }
    return ClaudeModelName.isFullID(got.base, of: asked.base)
  }

  private static func toolsMismatch(_ value: Any?, allowed: Set<String>) -> ClaudeInitMismatch? {
    guard let tools = value as? [String] else { return .tools([ClaudeInitMismatch.missing]) }
    let extra = tools.filter { !allowed.contains($0) }
    return extra.isEmpty ? nil : .tools(extra)
  }

  private static func mcpServersMismatch(_ value: Any?) -> ClaudeInitMismatch? {
    guard let servers = value as? [Any] else { return .mcpServers([ClaudeInitMismatch.missing]) }
    guard !servers.isEmpty else { return nil }
    return .mcpServers(servers.map { ($0 as? [String: Any])?["name"] as? String ?? "unnamed" })
  }

  private static func pluginsMismatch(_ value: Any?) -> ClaudeInitMismatch? {
    guard let plugins = value as? [Any] else { return .plugins([ClaudeInitMismatch.missing]) }
    let foreign = plugins.compactMap { entry -> String? in
      let plugin = entry as? [String: Any]
      let isBuiltin = plugin?["path"] as? String == builtinPluginPath
        && (plugin?["source"] as? String)?.hasSuffix(builtinPluginSourceSuffix) == true
      return isBuiltin ? nil : (plugin?["name"] as? String ?? "unnamed")
    }
    return foreign.isEmpty ? nil : .plugins(foreign)
  }

  private static func stringMismatch(
    _ value: Any?, equals required: String, _ mismatch: (String) -> ClaudeInitMismatch
  ) -> ClaudeInitMismatch? {
    guard let text = value as? String else { return mismatch(ClaudeInitMismatch.missing) }
    return text == required ? nil : mismatch(text)
  }

  private static func modelMismatch(_ value: Any?, requested: String) -> ClaudeInitMismatch? {
    guard let reported = value as? String else {
      return .model(requested: requested, reported: ClaudeInitMismatch.missing)
    }
    return modelMatches(requested: requested, reported: reported) ? nil : .model(requested: requested, reported: reported)
  }

  /// `acceptsAny`: any version that reads as `x.y.z` passes; one that does not is still a mismatch.
  private static func versionMismatch(
    _ value: Any?, pinned: [AuditCLIMinorVersion], acceptsAny: Bool
  ) -> ClaudeInitMismatch? {
    guard let text = value as? String else { return .version(ClaudeInitMismatch.missing) }
    guard let version = AuditCLIVersion(reported: text), acceptsAny || pinned.contains(version.minorVersion) else {
      return .version(text)
    }
    return nil
  }
}
