import Foundation

/// Claude Code's managed settings on macOS — the policy, which beats every other settings source — as
/// Claude 2.1.295 reads them (its binary, V1h delta 5), read-only:
///
/// - MDM: `/Library/Managed Preferences/<user>/com.anthropic.claudecode.plist`, then
///   `/Library/Managed Preferences/com.anthropic.claudecode.plist`; the first that holds settings is the
///   MDM source. Claude converts a plist with `plutil -convert json`: one holding a date or data value
///   can't be converted, so it is skipped, as Claude skips it.
/// - Files: `managed-settings.json`, then every `*.json` in `managed-settings.d/` (none whose name starts
///   with ".") in name order, each merged over the ones before it — objects key by key, anything else
///   replaced.
/// - Which of the two is the policy (Claude's default, `managedSourcesBehavior` "first-wins"): the one
///   with policy content, MDM on a tie (review-cl1b LOW-7). A source holding only keys that steer the
///   sources (`managedSourcesBehavior`, `wslInheritsWindowsSettings`) is no source; one whose values are
///   only empty objects ranks below one with any other value.
///
/// Simplified, on managed Macs only (none of these can be read or matched cheaply here):
/// - Remote managed settings, from Anthropic's servers, rank above both. When they set a status line or
///   turn hooks off, Claude follows them and Corc can't tell.
/// - Claude also ranks a source whose values all failed its checks (it applies fail-closed substitutes
///   for them) below one with values it can apply. Corc doesn't check values: on a tie MDM wins.
/// - `managedSourcesBehavior` "merge" deep-merges every source with Claude's own per-key rules; a policy
///   helper or the SDK's `--managed-settings` can supply a tier too. Corc reads none of that.
public enum ClaudeManagedSettings {
  public static let folder = "/Library/Application Support/ClaudeCode"
  public static let settingsPath = folder + "/managed-settings.json"
  public static let dropInFolder = folder + "/managed-settings.d"
  public static let preferencesDomain = "com.anthropic.claudecode"
  /// Keys that steer how the managed sources compose: alone, they make no source.
  static let steeringKeys: Set<String> = ["managedSourcesBehavior", "wslInheritsWindowsSettings"]

  /// The MDM plists, in the order Claude reads them: the user's own first.
  public static func preferencesPaths(user: String?) -> [String] {
    let device = "/Library/Managed Preferences/\(preferencesDomain).plist"
    guard let user, !user.isEmpty, !user.contains("/") else { return [device] }
    return ["/Library/Managed Preferences/\(user)/\(preferencesDomain).plist", device]
  }

  /// The policy's settings; nil when no source holds any. `read`: a file's bytes, nil when it is missing
  /// or can't be read. `list`: a folder's entry names, nil when it is missing or can't be listed.
  public static func policy(
    read: (String) -> Data?, list: (String) -> [String]? = listFolder, user: String? = NSUserName()
  ) -> [String: Any]? {
    var mdm: [String: Any]?
    for path in preferencesPaths(user: user) {
      if let data = read(path), let settings = plistSettings(data), !settings.isEmpty {
        mdm = settings
        break
      }
    }
    let dropIns = (list(dropInFolder) ?? []).filter { $0.hasSuffix(".json") && !$0.hasPrefix(".") }
      .sorted { $0.utf16.lexicographicallyPrecedes($1.utf16) }
    var files: [String: Any] = [:]
    for path in [settingsPath] + dropIns.map({ "\(dropInFolder)/\($0)" }) {
      if let data = read(path), let settings = jsonSettings(data) { files = deepMerge(files, settings) }
    }
    let mdmRank = rank(mdm)
    let filesRank = rank(files)
    if mdmRank >= 0, mdmRank >= filesRank { return mdm }
    return filesRank >= 0 ? files : nil
  }

  /// A source's rank in Claude's pick: -1 when it is no source (missing, or only steering keys), 0 when
  /// its other values are all empty objects, 1 when it holds policy content.
  static func rank(_ settings: [String: Any]?) -> Int {
    let content = (settings ?? [:]).filter { !steeringKeys.contains($0.key) }
    if content.isEmpty { return -1 }
    return content.values.allSatisfy(isEmptyObjectTree) ? 0 : 1
  }

  /// An object whose values are all such objects: no value at all, however deep.
  private static func isEmptyObjectTree(_ value: Any) -> Bool {
    guard let object = value as? [String: Any] else { return false }
    return object.values.allSatisfy(isEmptyObjectTree)
  }

  public static func listFolder(_ path: String) -> [String]? {
    try? FileManager.default.contentsOfDirectory(atPath: path)
  }

  /// A settings file's top-level object.
  static func jsonSettings(_ data: Data) -> [String: Any]? {
    (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
  }

  /// A plist's top-level dictionary — nil for one `plutil` can't turn into JSON.
  static func plistSettings(_ data: Data) -> [String: Any]? {
    guard let settings = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
      isJSONShaped(settings)
    else { return nil }
    return settings
  }

  private static func isJSONShaped(_ value: Any) -> Bool {
    switch value {
    case is Date, is Data: false
    case let dictionary as [String: Any]: dictionary.values.allSatisfy(isJSONShaped)
    case let array as [Any]: array.allSatisfy(isJSONShaped)
    default: true
    }
  }

  /// `over` merged onto `base`: objects key by key, anything else replaced.
  static func deepMerge(_ base: [String: Any], _ over: [String: Any]) -> [String: Any] {
    base.merging(over) { old, new in
      guard let old = old as? [String: Any], let new = new as? [String: Any] else { return new }
      return deepMerge(old, new)
    }
  }

  /// A JSON or plist boolean; nil for anything else (`1` is no boolean to Claude's schema).
  static func boolean(_ value: Any?) -> Bool? {
    guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
    return number.boolValue
  }
}
