import Darwin
import Foundation

/// The status-line helper never runs itself as the user's command (plan §3.3 #2, S5 #7, I29): a
/// resolved command that is a `commandos-agent statusline` would chain forever. The app drops such a
/// command when it resolves it (I1a); the helper refuses it too.
public enum StatusLineSelfChain {
  public static let helperName = "commandos-agent"

  /// True when some word of `command` names the helper — by file name, or as the same file as
  /// `ownExecutablePath` — and the next word is `statusline`.
  public static func isHelperStatusLine(_ command: String, ownExecutablePath: String?) -> Bool {
    let words = ShellWords.split(command)
    let ownFile = ownExecutablePath.flatMap(fileID)
    for index in words.indices.dropLast() where words[index + 1] == HelperSubcommand.statusline.rawValue {
      let word = words[index]
      if (word as NSString).lastPathComponent == helperName { return true }
      if let ownFile, fileID(word) == ownFile { return true }
    }
    return false
  }

  private static func fileID(_ path: String) -> [UInt64]? {
    var info = stat()
    guard stat(path, &info) == 0 else { return nil }
    return [UInt64(UInt32(bitPattern: info.st_dev)), info.st_ino]
  }
}

/// A best-effort split of a shell command into words, the way `sh` reads quotes and backslashes; the
/// operators `; & | ( )` and line breaks end a word. Enough to find a command word, not a parser. It
/// walks Unicode scalars, as `sh` walks bytes: a quote followed by a combining mark is still a quote.
enum ShellWords {
  static func split(_ command: String) -> [String] {
    var words: [String] = []
    var word = String.UnicodeScalarView()
    var hasWord = false
    var scalars = command.unicodeScalars.makeIterator()
    func finish() {
      if hasWord { words.append(String(word)) }
      word = String.UnicodeScalarView()
      hasWord = false
    }
    while let scalar = scalars.next() {
      switch scalar {
      case "'":
        hasWord = true
        while let next = scalars.next(), next != "'" { word.append(next) }
      case "\"":
        hasWord = true
        while let next = scalars.next(), next != "\"" {
          if next == "\\", let escaped = scalars.next() {
            if !"$`\"\\\n".unicodeScalars.contains(escaped) { word.append(next) }
            word.append(escaped)
          } else {
            word.append(next)
          }
        }
      case "\\":
        hasWord = true
        if let escaped = scalars.next(), escaped != "\n" { word.append(escaped) }
      case " ", "\t":
        finish()
      case "\n", ";", "&", "|", "(", ")":
        finish()
      default:
        hasWord = true
        word.append(scalar)
      }
    }
    finish()
    return words
  }
}
