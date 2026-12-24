import Foundation

/// Which terminal links a ⌘-click may open (#72 slice 1). Only `http` and `https` web links open, in the
/// default browser. Every other scheme and every bare file path is refused; file paths are a later slice.
public enum TerminalLinkPolicy {
  /// The longest link accepted, in characters.
  public static let maxLength = 2048

  /// The URL to open for `raw`, or nil when the policy refuses it.
  public static func webURL(for raw: String) -> URL? {
    guard !raw.isEmpty, raw.count <= maxLength else { return nil }
    let isClean = raw.unicodeScalars.allSatisfy { !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.controlCharacters.contains($0) }
    guard isClean, let url = URL(string: raw), let scheme = url.scheme?.lowercased() else { return nil }
    guard scheme == "http" || scheme == "https" else { return nil }
    guard let host = url.host, !host.isEmpty else { return nil }
    return url
  }
}
