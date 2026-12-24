/// The `UserDefaults` keys SettingsCore owns: everything under `commandos.settings.`. Reset clears
/// only these (A5), and the usage keys (`commandos.usage.*`) stay with `UsageStore` (A4).
public enum SettingsKeyspace {
  public static let prefix = "commandos.settings."

  /// True for a key under the prefix with a name after it.
  public static func owns(_ key: String) -> Bool {
    key.hasPrefix(prefix) && key.count > prefix.count
  }
}
