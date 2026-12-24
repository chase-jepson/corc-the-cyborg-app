import Foundation

/// POSIX single-quote escaping for the helper's shell command strings (plan §3.3 #2, I29). Claude runs
/// hook and status-line commands as shell strings, and "Application Support" has a space, so every
/// word in them — the helper path, each `--data-root` and `--socket` value, and the user's own
/// status-line command — is quoted. `sh` reads a quoted word back as exactly the value: spaces, both
/// quote kinds, `$`, backquotes, backslashes, `;` and newlines included.
public enum ShellQuoting {
  /// The value inside `'…'`, each `'` written as `'\''` (close, escaped quote, reopen). Works on
  /// Unicode scalars, as `sh` reads bytes: a `'` followed by a combining mark is one Swift `Character`
  /// that a `String`-level replace would leave unescaped — and the shell would end the quote there.
  public static func quoted(_ value: String) -> String {
    var result = String.UnicodeScalarView()
    result.append("'")
    for scalar in value.unicodeScalars {
      if scalar == "'" {
        result.append(contentsOf: #"'\''"#.unicodeScalars)
      } else {
        result.append(scalar)
      }
    }
    result.append("'")
    return String(result)
  }

  /// Every word quoted, joined by single spaces: a command line `sh -c` splits back into `words`.
  public static func command(_ words: [String]) -> String {
    words.map(quoted).joined(separator: " ")
  }
}
