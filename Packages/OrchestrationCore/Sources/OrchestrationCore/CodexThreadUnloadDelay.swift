import Darwin
import Foundation

/// How long a Codex thread's rollout stays open once the thread is idle and nobody watches it (the thread
/// a `/new` left, say): Codex 0.161.0 unloads such a thread, and closes its file, `thread_unload_delay_secs`
/// later — 60 s when no layer sets it, at once for 0 (`codex-rs/config/src/config_toml.rs:345-348`,
/// `codex-rs/core/src/config/mod.rs:3921-3922`). Codex reads it when its process starts: a change needs a
/// restart. (Its server in the pane's process keeps the config it started with:
/// `codex-rs/app-server/src/request_processors/thread_processor.rs:1091`, `:1222`; `/cd` changes no folder
/// of the process.)
///
/// Read from a config file (`readFile`) with `CodexProjectTrust`'s parser (`TrustTOML`): a top-level
/// `thread_unload_delay_secs = <whole seconds>`. `CodexRolloutFinder` reads the account's
/// `<CODEX_HOME>/config.toml`, Corc's own file there (`CodexMessageToolsProfile`; it is a layer under `-p`, and the
/// user's lines can name this key or `project_root_markers`, CX1), the system's `/etc/codex/config.toml`, its legacy
/// `/etc/codex/managed_config.toml` and a project's `.codex/config.toml` layers
/// (`projectSeconds(folder:configs:)`), and takes the shortest: a value a later layer overrides still counts
/// (fail closed). NOT read, so any of them can set a shorter delay this reader never sees: `-c` and other run-time
/// flags, and cloud bundles. Managed preferences (MDM: the
/// forced `config_toml_base64` of `com.openai.codex`, `codex-rs` `macos.rs:27-28`) can set a whole config this
/// reader can't see: when that key is forced (`isForcedConfig`), the delay is unknown (see
/// `CodexRolloutFinder.unloadDelaySeconds`). Corc's own Codex
/// launch passes no `--cd` and no `-c` for this key or `project_root_markers`
/// (`AgentLaunchResolver`, `AutomationLaunchArguments.codexArguments`). Anything it can't read for sure —
/// unreadable bytes, a value that is not plain whole seconds, the key twice or as a table, a top-level key it
/// can't decode — is nil: the caller counts that as short (fail closed).
enum CodexThreadUnloadDelay {
  static let key = "thread_unload_delay_secs"
  /// The key that replaces Codex's project-root marker (`.git`).
  static let rootMarkersKey = "project_root_markers"
  /// Codex's own value when no layer sets one.
  static let defaultSeconds: UInt64 = 60
  /// Codex's system layer on macOS.
  static let systemConfig = "/etc/codex/config.toml"
  /// Codex's legacy managed config: its top layer, over every other (`codex-rs/config/src/loader/mod.rs:435-454`,
  /// `loader/layer_io.rs:22`); its `project_root_markers` count when Codex finds the project root
  /// (`loader/mod.rs:362-366`).
  static let managedConfig = "/etc/codex/managed_config.toml"

  /// Codex's managed-preference domain, and the key that can carry a whole forced config (base64 TOML).
  static let managedPreferenceDomain = "com.openai.codex"
  static let managedPreferenceKey = "config_toml_base64"

  /// Whether MDM forces `config_toml_base64` for `com.openai.codex`. Reads CFPreferences: call it off the
  /// main thread (the finder's looks run on the signals queue). It synchronizes first, as Codex does
  /// (`application.rs`), so a profile that arrives while Corc runs is seen.
  static func isForcedConfig() -> Bool {
    CFPreferencesAppSynchronize(managedPreferenceDomain as CFString)
    return CFPreferencesAppValueIsForced(managedPreferenceKey as CFString, managedPreferenceDomain as CFString)
  }

  /// What one config file says of the two keys this reader follows, from one read of its bytes.
  struct Reading: Equatable {
    /// `seconds(configAt:)`'s answer.
    let seconds: UInt64?
    /// `namesRootMarkers(inConfig:)`'s answer for the file; nil when this reader can't say.
    let namesRootMarkers: Bool?
  }

  /// `<codexHome>/config.toml`.
  static func config(codexHome: String) -> String {
    URL(fileURLWithPath: codexHome, isDirectory: true).appendingPathComponent("config.toml").path
  }

  /// `<codexHome>`'s two config files a Corc launch can load: the account's, and Corc's own under `-p`. Read whether or
  /// not this launch loads the second: a value there can only make the answer safer.
  static func accountConfigs(codexHome: String) -> [String] {
    [config(codexHome: codexHome), CodexMessageToolsProfile.path(codexHome: codexHome)]
  }

  /// The delay `<codexHome>/config.toml` sets (`seconds(configAt:)`).
  static func seconds(codexHome: String, read: (String) -> Data? = readFile) -> UInt64? {
    seconds(configAt: config(codexHome: codexHome), read: read)
  }

  /// The delay the config file at `path` sets; Codex's default when there is no such file or it sets none.
  /// nil when this reader can't say. Reads the disk: call it off the main thread.
  static func seconds(configAt path: String, read: (String) -> Data? = readFile) -> UInt64? {
    reading(configAt: path, read: read).seconds
  }

  /// Both answers for the config file at `path`, from ONE read. A file that isn't there is an empty config.
  /// Reads the disk: call it off the main thread.
  static func reading(configAt path: String, read: (String) -> Data? = readFile) -> Reading {
    guard let data = read(path) else {
      return isMissing(path)
        ? Reading(seconds: defaultSeconds, namesRootMarkers: false) : Reading(seconds: nil, namesRootMarkers: nil)
    }
    guard let text = String(data: data, encoding: .utf8) else { return Reading(seconds: nil, namesRootMarkers: nil) }
    return Reading(seconds: seconds(inConfig: text), namesRootMarkers: namesRootMarkers(inConfig: text))
  }

  /// The delay a config's text sets (see the type); `defaultSeconds` when it sets none.
  static func seconds(inConfig text: String) -> UInt64? {
    guard let keys = topLevelKeys(text) else { return nil }
    var found: UInt64?
    for (path, rest) in keys where path.first == key {
      guard path.count == 1, found == nil, let value = wholeSeconds(rest) else { return nil }
      found = value
    }
    return found ?? defaultSeconds
  }

  /// The shortest delay the project layers of a Codex that started in `folder` (a real path, as the kernel
  /// gives a process's folder) set: the `.codex/config.toml` of each folder `projectFolders` names, trusted
  /// or not — Codex loads an untrusted folder's layer turned off (`codex-rs/config/src/loader/mod.rs:1691`),
  /// this reader counts it (fail closed). `namesRootMarkers`: whether the account's, the system's or the
  /// managed config names `project_root_markers`, which can move the project root. Codex's default when no
  /// layer sets one; nil when this reader can't say: `folder` is not a folder there, the walk was cut short
  /// (`projectFolders`), or a layer can't be read for sure. `layerSkip`: a Debug test-home run never reads a real
  /// Codex home's config as a layer (`CodexLayerSkip`). Reads the disk: call it off the main thread.
  static func projectSeconds(
    folder: String, namesRootMarkers: Bool, read: (String) -> Data? = readFile,
    holdsMarker: (String) -> Bool = holdsGitMarker, layerSkip: CodexLayerSkip = .none
  ) -> UInt64? {
    var info = stat()
    guard stat(folder, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
    guard let layers = projectFolders(from: folder, namesRootMarkers: namesRootMarkers, holdsMarker: holdsMarker) else {
      return nil
    }
    var shortest = defaultSeconds
    for layer in layers where !layerSkip.skips(folder: layer) {
      let path = URL(fileURLWithPath: layer, isDirectory: true).appendingPathComponent(".codex/config.toml").path
      guard let seconds = seconds(configAt: path, read: read) else { return nil }
      shortest = min(shortest, seconds)
    }
    return shortest
  }

  /// `projectSeconds(folder:namesRootMarkers:)` with the markers answer taken from the `configs` files
  /// (one read each; unreadable counts as naming them).
  static func projectSeconds(
    folder: String, configs: [String], read: (String) -> Data? = readFile,
    holdsMarker: (String) -> Bool = holdsGitMarker, layerSkip: CodexLayerSkip = .none
  ) -> UInt64? {
    let names = configs.contains { reading(configAt: $0, read: read).namesRootMarkers ?? true }
    return projectSeconds(
      folder: folder, namesRootMarkers: names, read: read, holdsMarker: holdsMarker, layerSkip: layerSkip)
  }

  /// The folders whose `.codex/config.toml` Codex 0.161.0 loads for a process that started in `folder`,
  /// nearest first: `folder` and each one above it through its project root, the nearest that holds a
  /// `.git` (`holdsMarker`); `folder` alone when none does (`codex-rs/config/src/loader/mod.rs:1502-1538`,
  /// `:1604-1700`). A linked worktree's `.git` is a file there, so its own top ends the walk: Codex takes
  /// only `hooks` from its main checkout (`:1790-1806`). To "/" when a config names its own
  /// `project_root_markers` — more than Codex reads (fail closed). nil when the walk stops (after
  /// `ClaudeMCPServerCheck.folders`' 256 folders) before "/" or the project root: a root past the cut may
  /// hold a layer (fail closed, review-cx7 LOW-2).
  static func projectFolders(
    from folder: String, namesRootMarkers: Bool, holdsMarker: (String) -> Bool = holdsGitMarker
  ) -> [String]? {
    let folders = ClaudeMCPServerCheck.folders(from: folder)
    let reachesTop = folders.last == "/"
    if namesRootMarkers { return reachesTop ? folders : nil }
    if let root = folders.firstIndex(where: holdsMarker) { return Array(folders[...root]) }
    return reachesTop ? Array(folders.prefix(1)) : nil
  }

  /// Whether `folder` holds a `.git` that Codex 0.161.0 takes for a project root: anything there, through a
  /// link — a linked worktree's file too — but a folder only with a `HEAD` in it. One it can't look at is
  /// none, as for Codex: the walk goes on up.
  static func holdsGitMarker(_ folder: String) -> Bool {
    let git = URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent(".git").path
    var info = stat()
    guard stat(git, &info) == 0 else { return false }
    guard info.st_mode & S_IFMT == S_IFDIR else { return true }
    return stat(git + "/HEAD", &info) == 0
  }

  /// Whether a config's text names `project_root_markers` at its top level; nil when this reader can't
  /// follow it.
  static func namesRootMarkers(inConfig text: String) -> Bool? {
    guard let keys = topLevelKeys(text) else { return nil }
    return keys.contains { $0.path.first == rootMarkersKey }
  }

  /// A config file's bytes, read as Codex reads one, through a link: a regular file only, at most
  /// `CodexMCPServerCheck.maximumConfigBytes` — the finder reads every layer at every look, so a larger one
  /// is nil (fail closed), never read through; nil for anything else.
  static func readFile(_ path: String) -> Data? {
    ClaudeStatusLineResolver.readSettingsFile(path, maximumBytes: CodexMCPServerCheck.maximumConfigBytes)
  }

  /// Nothing is at `path`: Codex reads a config that isn't there as an empty one. Any other failure — a
  /// folder on the way it may not look in, say — is not "missing" (fail closed).
  static func isMissing(_ path: String) -> Bool {
    var info = stat()
    return stat(path, &info) != 0 && (errno == ENOENT || errno == ENOTDIR)
  }

  /// The top-level table's keys, each with the rest of its line; nil when this reader can't follow the
  /// config or read one of them.
  private static func topLevelKeys(_ text: String) -> [(path: [String], rest: TrustTOML.Scalars)]? {
    guard let lines = TrustTOML.topLevelLines(text) else { return nil }
    var keys: [(path: [String], rest: TrustTOML.Scalars)] = []
    for raw in lines {
      let line = TrustTOML.trimmed(raw)
      if TrustTOML.isEnd(line) { continue }
      // The first table header ends the top-level table: no key below it is a top-level one.
      if line.first == "[" { break }
      guard let keyPath = TrustTOML.keyPath(line) else { return nil }
      keys.append(keyPath)
    }
    return keys
  }

  /// `= <integer>` and nothing after it but a comment: TOML's decimal form only (digits, one `_` between
  /// two, an optional `+`, no leading zero). nil for anything else, a number past `UInt64` included.
  private static func wholeSeconds(_ text: TrustTOML.Scalars) -> UInt64? {
    var rest = text.drop { $0 == " " || $0 == "\t" }
    guard rest.first == "=" else { return nil }
    rest = rest.dropFirst().drop { $0 == " " || $0 == "\t" }
    if rest.first == "+" { rest = rest.dropFirst() }
    let isPart = { (scalar: Unicode.Scalar) in ("0"..."9").contains(scalar) || scalar == "_" }
    let number = rest.prefix(while: isPart)
    guard TrustTOML.isEnd(rest.dropFirst(number.count)), let first = number.first, first != "_", number.last != "_",
      !(first == "0" && number.count > 1)
    else { return nil }
    let digits = String(String.UnicodeScalarView(number))
    guard !digits.contains("__") else { return nil }
    return UInt64(digits.replacingOccurrences(of: "_", with: ""))
  }
}
