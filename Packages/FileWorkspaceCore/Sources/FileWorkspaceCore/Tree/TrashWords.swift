import Foundation

/// The words of the tree's "Move to Trash" flow. Kept here so tests pin them.
public enum TrashWords {
  public static let menuItem = "Move to Trash"
  public static let confirmButton = "Move to Trash"
  public static let permanentButton = "Delete Permanently"

  public static func confirmTitle(name: String) -> String {
    "Move “\(name)” to the Trash?"
  }

  public static func confirmMessage(isLink: Bool) -> String {
    isLink
      ? "Only the link goes to the Trash, not what it points to. You can put it back from the Trash."
      : "You can put it back from the Trash."
  }

  /// Shown when the Trash cannot take the item. Offers a permanent delete as a separate step.
  public static func permanentTitle(name: String) -> String {
    "“\(name)” can't be moved to the Trash"
  }

  public static func permanentMessage(reason: String, isLink: Bool) -> String {
    let consequence = isLink
      ? "Delete the link permanently? Only the link is deleted, not what it points to. This cannot be undone."
      : "Delete it permanently instead? This cannot be undone."
    return reasonAddsNothing(reason) ? consequence : "\(reason)\n\n\(consequence)"
  }

  /// True when the system's reason only repeats the title ("… couldn’t be moved to the trash.") or is
  /// empty. Such a reason is dropped; one that names a cause ("The volume has no Trash.") is kept.
  public static func reasonAddsNothing(_ reason: String) -> Bool {
    let plain = reason.lowercased().replacingOccurrences(of: "’", with: "'")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return plain.isEmpty || plain.contains("moved to the trash")
  }

  /// Whether `url` itself is a link (`lstat`): a link to a file counts as a link too, never as what it
  /// points to. The tree lists a link to a file as a file, so its row kind cannot tell.
  public static func isLink(at url: URL) -> Bool {
    var info = stat()
    return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFLNK
  }
}
