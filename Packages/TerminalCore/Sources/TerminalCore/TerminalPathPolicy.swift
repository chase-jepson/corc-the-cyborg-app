import Darwin
import Foundation

/// Where a ⌘-click on a file path goes (#72 slice 2, CT-261): inside the open project → Corc's editor;
/// outside it → Finder.
public enum TerminalPathAction: Equatable, Sendable {
  /// A regular file inside the project, with the `:line` / `:line:col` the terminal text carried.
  case openInEditor(URL, line: Int?, column: Int?)
  /// A file outside the project, or any folder: shown in Finder.
  case revealInFinder(URL)
}

/// What a path is read against. Every value is one Corc already knows; none comes from prompt text.
public struct TerminalPathContext: Sendable {
  /// The pane's working folder: where a relative path starts. A worktree pane's own folder counts as inside.
  public let paneFolder: URL
  /// The pane's project root, when its workspace exists.
  public let projectRoot: URL?
  /// What `~` means.
  public let home: URL

  public init(paneFolder: URL, projectRoot: URL?, home: URL) {
    self.paneFolder = paneFolder
    self.projectRoot = projectRoot
    self.home = home
  }
}

/// Finds the file a terminal path names and decides what ⌘-click does with it. Pure logic plus `stat`
/// calls: it never reads a file's contents and never logs a path.
///
/// Detection rules:
/// - Absolute (`/…`), home (`~` or `~/…`) and relative (`src/a.swift`, `./a`, `../a`) paths count.
///   Relative paths start at the pane's working folder.
/// - An optional `:line` or `:line:col` suffix is read. A line or column of 0 means "no position".
/// - Wrapping and sentence punctuation is stripped: leading `( [ { < " ' ``, trailing `) ] } > " ' `` and `. , ; : ! ?`.
///   The text exactly as given is also tried, for a name that really ends in `)` or `.`.
/// - A space inside a path is kept as given. For a slash path, if the whole text does not exist,
///   the part before the first space is tried too. A bare filename stays atomic.
/// - A URL, `mailto:`-style text, `$VAR/…` and `~user/…` are never paths.
/// - Only a path that exists at click time counts. A regular file or a folder qualifies; a FIFO, socket or
///   device does not (opening a FIFO in the editor would hang).
public enum TerminalPathPolicy {
  /// The longest text accepted, in characters.
  public static let maxLength = 2048

  /// One reading of the clicked text: a path as written (`~` not yet expanded) and its position suffix.
  public struct Candidate: Equatable, Sendable {
    public let path: String
    public let line: Int?
    public let column: Int?

    public init(path: String, line: Int?, column: Int?) {
      self.path = path
      self.line = line
      self.column = column
    }
  }

  private static let leadingWrappers: Set<Character> = ["(", "[", "{", "<", "\"", "'", "`"]
  private static let trailingWrappers: Set<Character> = [")", "]", "}", ">", "\"", "'", "`", ".", ",", ";", ":", "!", "?"]
  private static let nonPathPrefixes = ["mailto:", "file:", "tel:", "magnet:", "news:"]
  private static let positionPattern = try? NSRegularExpression(pattern: #"^(.+?):([0-9]{1,9})(?::([0-9]{1,9}))?$"#)

  /// The readings of `raw`, best first. Empty when it is not path text.
  public static func candidates(from raw: String) -> [Candidate] {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.count <= maxLength else { return [] }
    guard trimmed.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return [] }
    let lower = trimmed.lowercased()
    guard !trimmed.contains("://"), !nonPathPrefixes.contains(where: { lower.hasPrefix($0) }) else { return [] }

    let cleaned = stripWrappers(trimmed)
    var readings = [splitPosition(cleaned), Candidate(path: trimmed, line: nil, column: nil)]
    if cleaned.contains("/"), let space = cleaned.firstIndex(of: " ") {
      readings.append(splitPosition(stripWrappers(String(cleaned[..<space]))))
    }
    var result: [Candidate] = []
    for reading in readings where isPathShaped(reading.path) && !result.contains(reading) {
      result.append(reading)
    }
    return result
  }

  /// What ⌘-click on `raw` does, or nil when nothing should happen (not a path, or nothing there).
  public static func action(for raw: String, in context: TerminalPathContext) -> TerminalPathAction? {
    let roots = [context.projectRoot, context.paneFolder].compactMap { $0 }.compactMap { canonical($0.path) }
    for candidate in candidates(from: raw) {
      guard let expanded = absolutePath(candidate.path, in: context), let real = canonical(expanded),
        let kind = kind(ofCanonical: real)
      else { continue }
      let url = URL(fileURLWithPath: real, isDirectory: kind == .directory)
      let isInside = roots.contains { real == $0 || real.hasPrefix($0 + "/") }
      if isInside, kind == .regularFile {
        return .openInEditor(url, line: candidate.line, column: candidate.column)
      }
      return .revealInFinder(url)
    }
    return nil
  }

  // MARK: - Reading the text

  private static func stripWrappers(_ text: String) -> String {
    var result = Substring(text)
    while let first = result.first, leadingWrappers.contains(first) { result = result.dropFirst() }
    while let last = result.last, trailingWrappers.contains(last) { result = result.dropLast() }
    return String(result)
  }

  private static func splitPosition(_ text: String) -> Candidate {
    let whole = NSRange(text.startIndex..., in: text)
    guard let match = positionPattern?.firstMatch(in: text, range: whole), let path = Range(match.range(at: 1), in: text),
      let line = Range(match.range(at: 2), in: text).flatMap({ Int(text[$0]) })
    else { return Candidate(path: text, line: nil, column: nil) }
    let column = Range(match.range(at: 3), in: text).flatMap { Int(text[$0]) }
    return Candidate(path: String(text[path]), line: line > 0 ? line : nil, column: (column ?? 0) > 0 ? column : nil)
  }

  private static func isPathShaped(_ path: String) -> Bool {
    guard !path.isEmpty else { return false }
    if path.hasPrefix("~") { return path == "~" || path.hasPrefix("~/") }
    return !path.hasPrefix("$")
  }

  private static func absolutePath(_ path: String, in context: TerminalPathContext) -> String? {
    if path == "~" { return context.home.path }
    if path.hasPrefix("~/") { return context.home.path + "/" + path.dropFirst(2) }
    if path.hasPrefix("/") { return path }
    return context.paneFolder.path + "/" + path
  }

  // MARK: - The disk

  private enum Kind { case regularFile, directory }

  /// The path with every symlink and `..` resolved by the kernel; nil when nothing is there.
  private static func canonical(_ path: String) -> String? {
    guard let resolved = realpath(path, nil) else { return nil }
    defer { free(resolved) }
    return String(cString: resolved)
  }

  private static func kind(ofCanonical path: String) -> Kind? {
    var info = stat()
    guard stat(path, &info) == 0 else { return nil }
    switch info.st_mode & S_IFMT {
    case S_IFREG: return .regularFile
    case S_IFDIR: return .directory
    default: return nil
    }
  }
}
