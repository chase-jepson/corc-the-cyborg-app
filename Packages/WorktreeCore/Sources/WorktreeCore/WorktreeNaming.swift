import Foundation

/// A new worktree's branch (`cos/<leaf>`) and its folder under `<repo>.worktrees/` (`<leaf>`).
/// One leaf names both, so a clash on either one moves both to the next suffix together.
public struct WorktreeName: Equatable, Sendable {
  public let folderName: String
  public var branch: String { WorktreeNaming.branchPrefix + folderName }

  public init(folderName: String) {
    self.folderName = folderName
  }
}

public enum WorktreeNaming {
  public static let branchPrefix = "cos/"
  /// Leaves starting with this name playbook runs' copies (`playbook-<id>`, PlaybookRunner's
  /// `PlaybookCopyName`); only a request for one may get such a leaf (review P3).
  public static let playbookLeafPrefix = "playbook-"
  public static let maxSlugLength = 40
  static let randomLength = 4
  private static let firstClashSuffix = 2
  private static let fallbackProvider = "agent"
  private static let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789")

  /// `[a-z0-9-]` only, no leading/trailing/double `-`, at most `maxSlugLength` characters. Every
  /// other character (space, `.`, `/`, emoji, …) becomes a `-` separator, so the result is always a
  /// valid ref component and folder name (no `..`, no `.lock`, no leading `-`). Nil — never an
  /// empty string — when nothing usable is left.
  public static func slug(_ text: String) -> String? {
    let folded = text.folding(options: [.diacriticInsensitive, .widthInsensitive, .caseInsensitive], locale: nil)
    let mapped = folded.lowercased().map { allowed.contains($0) ? $0 : "-" }
    let words = String(mapped).split(separator: "-", omittingEmptySubsequences: true)
    let joined = words.joined(separator: "-")
    let capped = String(joined.prefix(maxSlugLength)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    return capped.isEmpty ? nil : capped
  }

  /// `cos/<task slug>`, or `cos/<provider>-<MMDD>-<random>` when there is no usable task name.
  /// A leaf for which `isTaken` is true moves to `-2`, `-3`, …. The caller's `isTaken` must check
  /// BOTH the branch `cos/<leaf>` and the folder `<leaf>`, case-insensitively. Unless
  /// `allowsPlaybookName`, a leaf in the playbook copies' namespace gets the provider in front
  /// (`playbook-x` → `claude-playbook-x`): a clash suffix could never move it out.
  public static func branchName(
    taskName: String?, provider: String, date: Date, random: String,
    calendar: Calendar = .current, allowsPlaybookName: Bool = false, isTaken: (String) -> Bool
  ) -> WorktreeName {
    let leaf = taskName.flatMap(slug) ?? generatedLeaf(provider: provider, date: date, random: random, calendar: calendar)
    let base = allowsPlaybookName ? leaf : outsidePlaybookNames(leaf, provider: provider)
    var candidate = base
    var suffix = firstClashSuffix
    while isTaken(candidate) {
      candidate = "\(base)-\(suffix)"
      suffix += 1
    }
    return WorktreeName(folderName: candidate)
  }

  public static func randomSuffix() -> String {
    String((0..<randomLength).map { _ in allowed.randomElement()! })
  }

  /// `leaf`, or — when it is a playbook copy's name — `<provider>-<leaf>` (`agent-<leaf>` if the
  /// provider's own name would start it), capped like a slug.
  private static func outsidePlaybookNames(_ leaf: String, provider: String) -> String {
    guard leaf.hasPrefix(playbookLeafPrefix) else { return leaf }
    let owner = slug(provider).flatMap { ($0 + "-").hasPrefix(playbookLeafPrefix) ? nil : $0 } ?? fallbackProvider
    let joined = String((owner + "-" + leaf).prefix(maxSlugLength))
    return joined.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
  }

  private static func generatedLeaf(provider: String, date: Date, random: String, calendar: Calendar) -> String {
    let components = calendar.dateComponents([.month, .day], from: date)
    let monthDay = String(format: "%02d%02d", components.month ?? 0, components.day ?? 0)
    let safeRandom = String(random.lowercased().filter(allowed.contains).prefix(randomLength))
    let leaf = [slug(provider) ?? fallbackProvider, monthDay, safeRandom].filter { !$0.isEmpty }
    return leaf.joined(separator: "-")
  }
}
