import Foundation

/// How a file is highlighted.
public enum SyntaxLanguage: Sendable, Equatable {
  /// A highlight.js language identifier.
  case named(String)
  /// An unknown extension: the highlighter guesses the language. A guess is slow (it tries every
  /// language), so `HighlightBudget` allows it only on small files.
  case autoDetect
  /// Prose, logs, or a file with no extension: never highlighted. A guess colors ordinary words
  /// ("brown", "jumps") and numbers as if they were code.
  case plainText
}

/// Maps a file's extension to the language identifier highlight.js (via HighlighterSwift) expects.
/// An unknown extension auto-detects; a failed/unsupported highlight then falls back to plain text
/// like any other nil result (locked constraint).
public enum LanguageForFile: Sendable {
  public static func language(for url: URL) -> String? {
    table[url.pathExtension.lowercased()]
  }

  public static func syntax(for url: URL) -> SyntaxLanguage {
    if let name = language(for: url) { return .named(name) }
    let pathExtension = url.pathExtension.lowercased()
    if pathExtension.isEmpty || plainTextExtensions.contains(pathExtension) { return .plainText }
    return .autoDetect
  }

  private static let plainTextExtensions: Set<String> = ["txt", "text", "log"]

  private static let table: [String: String] = [
    "swift": "swift",
    "m": "objectivec", "mm": "objectivec",
    "py": "python",
    "rb": "ruby",
    "go": "go",
    "rs": "rust",
    "java": "java",
    "kt": "kotlin", "kts": "kotlin",
    "c": "c", "h": "c",
    "cpp": "cpp", "cc": "cpp", "hpp": "cpp", "cxx": "cpp",
    "js": "javascript", "mjs": "javascript", "cjs": "javascript", "jsx": "javascript",
    "ts": "typescript", "tsx": "typescript",
    "json": "json",
    "yml": "yaml", "yaml": "yaml",
    "toml": "ini",
    "sh": "bash", "bash": "bash", "zsh": "bash",
    "html": "xml", "xml": "xml",
    "css": "css",
    "sql": "sql",
    "md": "markdown", "markdown": "markdown",
    "diff": "diff", "patch": "diff",
  ]
}
