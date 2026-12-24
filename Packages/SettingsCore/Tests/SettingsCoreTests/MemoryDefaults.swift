import Foundation

/// Settings kept in memory for one test: no defaults suite, so nothing reaches cfprefsd or a plist.
/// `SettingsStore` reads and writes only through these three calls, and asks the process's launch
/// arguments and registered defaults whether they hold the Codex write flag.
final class MemoryDefaults: UserDefaults, @unchecked Sendable {
  private var values: [String: Any] = [:]

  override func object(forKey defaultName: String) -> Any? {
    values[defaultName]
  }

  override func set(_ value: Any?, forKey defaultName: String) {
    values[defaultName] = value
  }

  override func removeObject(forKey defaultName: String) {
    values[defaultName] = nil
  }
}
