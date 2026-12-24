/// How Claude names its models: one rule for the Playbooks window's "Not a known model" (R19) and the
/// runner's init check (`ClaudeInitAttestation.modelMatches`). Case never counts: Claude reports
/// lowercase (live: `opus[1M]` → `claude-opus-5-5[1m]`, `Sonnet` → `claude-sonnet-5-5`).
///
/// - A family alias: `haiku`, `sonnet`, `opus`, `fable`.
/// - A full id: `claude-<family>-<digit>…` (`claude-opus-5-5`, `claude-haiku-4-5-20251001`). The digit
///   right after the family keeps a future family that starts with an existing one
///   (`claude-opus-mini-1`) from counting as it.
/// - Either may carry a `[…]` suffix: `opus[1m]`, `claude-opus-5-5[1m]`.
public enum ClaudeModelName {
  /// The families Corc knows.
  public static let families = ["haiku", "sonnet", "opus", "fable"]

  /// `name` lowercased and split: `opus[1m]` → (`opus`, `[1m]`); a name with no trailing `[…]` has no
  /// suffix.
  public static func parts(_ name: String) -> (base: Substring, suffix: Substring?) {
    let lowered = name.lowercased()
    guard lowered.hasSuffix("]"), let open = lowered.lastIndex(of: "[") else { return (lowered[...], nil) }
    return (lowered[..<open], lowered[open...])
  }

  /// Whether `base` (lowercase, no suffix) is a full id of `family`: `claude-<family>-<digit>…`.
  public static func isFullID(_ base: Substring, of family: Substring) -> Bool {
    let prefix = "claude-\(family)-"
    guard base.hasPrefix(prefix) else { return false }
    return base.dropFirst(prefix.count).first.map { ("0"..."9").contains($0) } ?? false
  }

  /// A known family's alias or full id, with or without a suffix, in any case.
  public static func isKnown(_ name: String) -> Bool {
    let base = parts(name).base
    return families.contains { family in base == family[...] || isFullID(base, of: family[...]) }
  }

  /// Whether `a` and `b` are one name as written, in any case: `Opus[1M]` is `opus[1m]`, but `opus` is
  /// not `claude-opus-5-5`.
  public static func isSameName(_ a: String, _ b: String) -> Bool {
    parts(a) == parts(b)
  }
}
