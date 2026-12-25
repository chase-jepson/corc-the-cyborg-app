import CommandOSShell
import Darwin
import Foundation

/// Whether the account's Codex trusts a folder, read only — never written — from the config layers Codex
/// 0.161.0 merges for it (C0b delta 9, review-cx4 trust-layers). A Codex in a folder its config does not
/// trust stops at the trust dialog, where Enter trusts the folder AND saves that to the owner's config
/// (C0b-6); a hidden successor's dialog nobody would ever see. On a worktree, that Enter saves the
/// repository's root (C0b2 R7).
///
/// The layers, lowest first (`configLayers`; rust-v0.161.0 `codex-rs/config/src/loader/mod.rs:271-286`, `:294-324`,
/// `:341-359`, `layer_io.rs:221-226`): the system's `/etc/codex/config.toml`, the account's
/// `<CODEX_HOME>/config.toml`, then the legacy `/etc/codex/managed_config.toml` over both. Codex merges them
/// table by table, a later layer's value over an earlier one's (`codex-rs/config/src/merge.rs:56-60`), and
/// reads its project root markers (`loader/mod.rs:361-372`) and every trust entry (`:374-381`,
/// `:1260-1299`) from the merge. A layer that isn't there is an empty one. NOT read: `-c` (Corc passes none for
/// trust), cloud bundles, project layers; and managed preferences — a forced `config_toml_base64` of
/// `com.openai.codex` merges over all of them (`loader/project_discovery.rs:32-36`), so while one is forced every folder
/// counts as untrusted.
///
/// Corc's own file is a layer too, between the account's config and the managed one, for a launch that will pass `-p`
/// (`usesProfile`; `CodexMessageToolsProfile`; 0.164.0 `config/src/loader/mod.rs:292-338`). Under `-p`, Codex saves the
/// trust answer there, not in `config.toml` (CX1, measured), so a folder trusted in a Corc pane is trusted only there. A
/// launch with no `-p` doesn't load it, so then it is not read: an entry there would trust nothing for that launch.
///
/// Codex records trust as a table per folder: `[projects."<absolute path>"]` with
/// `trust_level = "trusted"`. Codex 0.161.0 reads those tables twice (rust-v0.161.0 source, lane-cx3 (e)):
/// - its trust dialog (`codex-rs/tui/src/config_update.rs:264-366`, shown by
///   `codex-rs/tui/src/onboarding/directory_trust.rs:80-103`; the order of
///   `codex-rs/config/src/loader/mod.rs:1045-1087`) takes the first table WITH a level among the
///   folder's own (its real path, then its own spelling), its project root's (the nearest folder at or
///   above it holding `.git`, `loader/mod.rs:1502-1538`, or another of the config's
///   `project_root_markers`), then its main repository root's (`codex-rs/git-utils/src/trust.rs:71-224`).
///   "trusted" shows no dialog; any other level shows it, and so does none in a git repository;
/// - its run's approval and sandbox defaults (`codex-rs/config/src/config_toml.rs:907-921`,
///   `codex-rs/config/src/project_trust.rs:74-97`, `codex-rs/core/src/config/mod.rs:3468-3473` and
///   `:3745-3753`) take the first table, level or not, among the folder's own, then its main root's.
/// So Corc, on real paths (symlinks resolved: `/tmp` is `/private/tmp`) compared byte for byte as
/// Codex compares them (an NFC name is not its NFD twin, review-cxw S6), trusts a folder only when both
/// would say "trusted":
/// - the folder's own table decides alone: "trusted" trusts it whatever its root says; another level, or
///   none, refuses it;
/// - with none, its main root's table must say "trusted", and every table with a level for a folder above
///   it, through its checkout's top — where Codex finds its project root; to "/" when the config names its
///   own `project_root_markers` — must too. That is more than the one folder Codex reads (fail closed). An
///   entry for the folder as given, if that is not its real path, never trusts it but can refuse it.
/// Lines inside a multi-line string, array or inline table are never entries. Anything this reader can't
/// read for sure — no folder, a layer that is there but can't be read, unreadable bytes, a `projects` entry
/// in another layout, a key with an escape it does not decode, a table written twice in one layer, two
/// levels in one table, a root git can't name, a forced managed-preferences config — counts as untrusted:
/// the launch is refused with a reason, never sent into a dialog (fail closed).
public enum CodexProjectTrust {
  /// What a refused Codex successor or Rotate To says.
  public static let notTrustedReason = "Open this folder once in Codex first."
  /// The same for a folder in no git repository, where opening it in Codex can't help: Codex 0.161.0
  /// never asks to trust such a folder, so it never saves an entry (C0b2 R7). Corc still refuses it:
  /// its Codex launches set no approval or sandbox mode, so an untrusted folder would change how a hidden
  /// successor runs.
  public static let notARepositoryReason =
    "Codex can't take over in this folder: it isn't in a git repository, so Codex never asks to trust it. "
    + "Use a git repository Codex trusts, or list this folder as trusted in Codex's config.toml."
  /// How long the git lookup of a folder's repository root may take.
  public static let gitTimeout: TimeInterval = 5

  /// What git says about a folder's repository (`repositoryLookup(of:)`).
  public enum RepositoryLookup: Sendable, Equatable {
    /// The main repository root, where Codex 0.161.0 looks up the trust of a worktree or a subfolder, and
    /// the folder's checkout's top (a linked worktree's own), at or below which Codex finds its project root.
    case root(String, top: String)
    /// git ran and said the folder is in no repository.
    case notARepository
    /// Anything else: git failed or took too long, or named no root this reader can be sure of.
    case unknown
  }

  /// The config files whose trust entries and root markers Codex merges, lowest first (see the type).
  struct ConfigLayers: Sendable, Equatable {
    var system: String
    var managed: String
    /// The launch passes `-p` for Corc's file: it is a layer.
    var usesProfile: Bool

    init(
      system: String = CodexThreadUnloadDelay.systemConfig, managed: String = CodexThreadUnloadDelay.managedConfig,
      usesProfile: Bool = false
    ) {
      self.system = system
      self.managed = managed
      self.usesProfile = usesProfile
    }

    /// The files for the Codex whose home is `codexHome`: the system's, the account's, Corc's file under `-p`, then the
    /// managed one over all of them.
    func files(codexHome: String) -> [String] {
      let profile = usesProfile ? [CodexMessageToolsProfile.path(codexHome: codexHome)] : []
      return [system, CodexThreadUnloadDelay.config(codexHome: codexHome)] + profile + [managed]
    }
  }

  /// Why a Codex successor can't start unseen in `folder` for the Codex whose home is `codexHome`; nil
  /// when Codex trusts it. `usesProfile`: whether that launch will pass `-p` for Corc's file (no default: every caller
  /// says). git runs on a thread of its own (`OwnThread`): the caller's never waits on it.
  public static func refusal(folder: String, codexHome: String, usesProfile: Bool) async -> String? {
    await OwnThread.run {
      refusal(
        folder: folder, codexHome: codexHome, layers: ConfigLayers(usesProfile: usesProfile), read: readFile,
        lookup: { repositoryLookup(of: $0) }, isForcedConfig: CodexThreadUnloadDelay.isForcedConfig)
    }
  }

  /// `refusal(folder:codexHome:)` with its reads given: `read` returns a file's bytes, nil when it can't be
  /// read (a file that isn't there is an empty layer); `lookup` is git's word on a real path's repository;
  /// `isForcedConfig` says managed preferences force a config.
  static func refusal(
    folder: String, codexHome: String, layers: ConfigLayers = ConfigLayers(), read: (String) -> Data?,
    lookup: (String) -> RepositoryLookup, isForcedConfig: () -> Bool
  ) -> String? {
    guard let real = realPath(folder) else { return notTrustedReason }
    let found = lookup(real)
    let files = layers.files(codexHome: codexHome)
    if !isForcedConfig(), let trust = mergedTrust(files: files, read: read),
      trusts(real, given: folder, repository: found, trust: trust)
    {
      return nil
    }
    return found == .notARepository ? notARepositoryReason : notTrustedReason
  }

  /// Whether `folder` is trusted by the Codex whose home is `codexHome`. Runs git and reads managed
  /// preferences: call it off the main thread.
  static func isTrusted(
    folder: String, codexHome: String, layers: ConfigLayers = ConfigLayers(), read: (String) -> Data? = readFile,
    lookup: (String) -> RepositoryLookup = { repositoryLookup(of: $0) },
    isForcedConfig: () -> Bool = CodexThreadUnloadDelay.isForcedConfig
  ) -> Bool {
    refusal(
      folder: folder, codexHome: codexHome, layers: layers, read: read, lookup: lookup, isForcedConfig: isForcedConfig)
      == nil
  }

  /// The layers' project tables merged as Codex merges them: a table any layer writes is there, and its
  /// level is the last layer's that sets one; `namesRootMarkers` when any layer names them (fail closed:
  /// more folders are checked). nil when a layer can't be read for sure: there but unreadable, not
  /// UTF-8, or not readable by `projectTrust(inConfig:)`.
  static func mergedTrust(files: [String], read: (String) -> Data?) -> ProjectTrust? {
    var merged = ProjectTrust()
    for file in files {
      guard let data = read(file) else {
        guard CodexThreadUnloadDelay.isMissing(file) else { return nil }
        continue
      }
      guard let text = String(data: data, encoding: .utf8), let layer = projectTrust(inConfig: text) else { return nil }
      merged.namesRootMarkers = merged.namesRootMarkers || layer.namesRootMarkers
      for entry in layer.entries {
        if let index = merged.entries.firstIndex(where: { $0.path.utf8.elementsEqual(entry.path.utf8) }) {
          merged.entries[index].level = entry.level ?? merged.entries[index].level
        } else {
          merged.entries.append(entry)
        }
      }
    }
    return merged
  }

  /// The type's rule, on the merged entries.
  private static func trusts(_ real: String, given: String, repository: RepositoryLookup, trust: ProjectTrust) -> Bool {
    let levels = { (path: String) in trust.entries.filter { $0.path.utf8.elementsEqual(path.utf8) }.map(\.level) }
    // Both of Codex's reads take the folder's own table first, by its real path.
    let own = levels(real)
    if !own.isEmpty { return own == ["trusted"] }
    guard case .root(let root, let top) = repository else { return false }
    // Codex's own spelling of the folder comes next: here it never trusts, but it can refuse.
    var spelled = given
    while spelled.count > 1, spelled.hasSuffix("/") { spelled.removeLast() }
    if !spelled.utf8.elementsEqual(real.utf8), levels(spelled).contains(where: { $0 != "trusted" }) { return false }
    // Where the dialog may find the project root; a table there with no level is skipped, as Codex skips it.
    let between = ancestors(of: real, through: trust.namesRootMarkers ? "/" : top)
    if between.contains(where: { levels($0).contains { $0.map { $0 != "trusted" } ?? false } }) { return false }
    return levels(root) == ["trusted"]
  }

  /// The folders above `path`, nearest first, through `last` — to "/" when `last` is not above it.
  static func ancestors(of path: String, through last: String) -> [String] {
    var folders: [String] = []
    var folder = path
    while !folder.utf8.elementsEqual(last.utf8), folder != "/" {
      folder = (folder as NSString).deletingLastPathComponent
      folders.append(folder)
    }
    return folders
  }

  /// The main repository root of `folder` (a real path), or nil (`repositoryLookup(of:)`).
  public static func mainRepositoryRoot(of folder: String, git: String = "/usr/bin/git") -> String? {
    if case .root(let root, _) = repositoryLookup(of: folder, git: git) { return root }
    return nil
  }

  /// git's word on `folder`'s repository (a real path), as Codex 0.161.0 finds the root it trusts: the
  /// folder that holds git's common directory (`git rev-parse --path-format=absolute --git-dir
  /// --git-common-dir --show-toplevel`) — the main checkout for a linked worktree, the top for a
  /// subfolder. `unknown` when git fails or takes over `gitTimeout`, when the common directory is not a
  /// `.git` folder (a separate git dir, a bare repository, a submodule), and when it is one but outside a
  /// plain repository's own top (a separate git dir that happens to be named `.git`): then only the folder's
  /// own entry counts (fail closed). `notARepository` only for git's own "not a git repository" (exit 128),
  /// and not when git stopped at a filesystem boundary.
  /// git gets no inherited environment, so an ambient `GIT_DIR` can't point it at another repository.
  /// Blocks; run it off the main thread.
  public static func repositoryLookup(of folder: String, git: String = "/usr/bin/git") -> RepositoryLookup {
    let spec = BoundedProcessSpec(
      executableURL: URL(fileURLWithPath: git),
      arguments: ["-c", "core.fsmonitor=false", "rev-parse", "--path-format=absolute", "--git-dir", "--git-common-dir", "--show-toplevel"],
      environment: ["PATH": "/usr/bin:/bin", "GIT_OPTIONAL_LOCKS": "0", "GIT_NO_LAZY_FETCH": "1", "GIT_ALLOW_PROTOCOL": "none"],
      workingDirectory: URL(fileURLWithPath: folder, isDirectory: true), standardInput: Data(), inputEnd: .afterInput,
      timeout: gitTimeout, killGrace: 0.5, stdoutLimit: 16 * 1024, stderrLimit: 4 * 1024)
    let result = BoundedProcess().runBlocking(spec, control: BoundedProcessControl(), hooks: BoundedProcessHooks())
    guard !result.wasStopped, let termination = result.termination else { return .unknown }
    guard termination == .exited(0) else {
      // git stops at a filesystem boundary ("or any parent up to mount point"): a repository may sit above
      // it, so that is no "not a repository".
      let said = String(decoding: result.stderr, as: UTF8.self)
      let isNone = said.contains("not a git repository") && !said.contains("mount point")
      return termination == .exited(128) && isNone ? .notARepository : .unknown
    }
    let lines = String(decoding: result.stdout, as: UTF8.self).split(separator: "\n").map(String.init)
    guard lines.count == 3, lines.allSatisfy({ $0.hasPrefix("/") }),
      let gitDir = realPath(lines[0]), let common = realPath(lines[1]), let top = realPath(lines[2]),
      common.hasSuffix("/.git")
    else { return .unknown }
    let root = String(common.dropLast("/.git".count))
    guard !root.isEmpty else { return .unknown }
    // Not a linked worktree: the folder that holds `.git` must be the repository's own top.
    if gitDir == common, root != top { return .unknown }
    return .root(root, top: top)
  }

  /// What a config says of project trust (`projectTrust(inConfig:)`).
  struct ProjectTrust {
    /// Every `[projects."<path>"]` table, in file order, with its `trust_level`; nil when it sets none.
    var entries: [(path: String, level: String?)] = []
    /// The config names its own `project_root_markers`.
    var namesRootMarkers = false
  }

  /// The config's project tables. nil when it can't be read for sure: a `projects` entry in any other
  /// layout (a top-level dotted key or inline table, `[projects]`, a deeper or arrayed table), a header or
  /// a key it can't read in the top level or a project table, a table written twice, or a `trust_level`
  /// that is not one string (Codex itself refuses such a config).
  static func projectTrust(inConfig text: String) -> ProjectTrust? {
    guard let lines = TrustTOML.topLevelLines(text) else { return nil }
    var trust = ProjectTrust()
    var isTopTable = true
    var current: Int?
    for raw in lines {
      let line = TrustTOML.trimmed(raw)
      if TrustTOML.isEnd(line) { continue }
      if line.first == "[" {
        guard let header = tableHeader(line) else { return nil }
        isTopTable = false
        current = nil
        guard header.path.first == "projects" else { continue }
        guard !header.isArray, header.path.count == 2,
          !trust.entries.contains(where: { $0.path.utf8.elementsEqual(header.path[1].utf8) })
        else { return nil }
        trust.entries.append((header.path[1], nil))
        current = trust.entries.count - 1
        continue
      }
      guard isTopTable || current != nil else { continue }
      guard let keys = TrustTOML.keyPath(line) else { return nil }
      if isTopTable {
        if keys.path.first == "projects" { return nil }
        if keys.path == ["project_root_markers"] { trust.namesRootMarkers = true }
        continue
      }
      guard let index = current, keys.path.first == "trust_level" else { continue }
      guard keys.path.count == 1, trust.entries[index].level == nil, let level = trustLevel(inLine: line) else { return nil }
      trust.entries[index].level = level
    }
    return trust
  }

  /// A `[table]` or `[[table]]` header's key path; nil when it can't be read.
  static func tableHeader(_ line: TrustTOML.Scalars) -> (path: [String], isArray: Bool)? {
    let isArray = line.dropFirst().first == "["
    guard let keys = TrustTOML.keyPath(line.dropFirst(isArray ? 2 : 1)) else { return nil }
    var rest = keys.rest
    for _ in 0..<(isArray ? 2 : 1) {
      guard rest.first == "]" else { return nil }
      rest = rest.dropFirst()
    }
    return TrustTOML.isEnd(rest) ? (keys.path, isArray) : nil
  }

  /// The value of a `trust_level = "<level>"` line; nil for any other line.
  static func trustLevel(inLine line: TrustTOML.Scalars) -> String? {
    guard let keys = TrustTOML.keyPath(line), keys.path == ["trust_level"] else { return nil }
    var rest = keys.rest.drop { $0 == " " || $0 == "\t" }
    guard rest.first == "=" else { return nil }
    rest = rest.dropFirst().drop { $0 == " " || $0 == "\t" }
    guard let value = TrustTOML.string(rest), TrustTOML.isEnd(value.rest) else { return nil }
    return value.text
  }

  static func realPath(_ folder: String) -> String? {
    guard let resolved = realpath(folder, nil) else { return nil }
    defer { free(resolved) }
    return String(cString: resolved)
  }

  public static func readFile(_ path: String) -> Data? {
    FileManager.default.contents(atPath: path)
  }
}
