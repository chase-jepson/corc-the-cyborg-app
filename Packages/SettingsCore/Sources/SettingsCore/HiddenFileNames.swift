import Foundation

/// Exact names only. Paths and the special directory names cannot be hidden through this setting.
public enum HiddenFileNames {
  public static func normalized(_ names: [String]) -> [String] {
    Array(Set(names.compactMap { raw -> String? in
      let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !name.isEmpty, name != ".", name != "..",
        !name.contains("/"), !name.contains(":") && !name.contains("\0")
      else { return nil }
      return name
    })).sorted()
  }
}
