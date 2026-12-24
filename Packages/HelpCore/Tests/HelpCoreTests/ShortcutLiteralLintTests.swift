import Foundation
import HelpCore
import XCTest

/// Gate lint (plan A14): app code may call `.keyboardShortcut(` only in the catalog adapter, or
/// with a literal key that a `.documented(.viewLiteral(file))` catalog entry lists for that file.
/// Every other key binding must come from `ShortcutCatalog`, so Help ▸ Keyboard Shortcuts cannot
/// drift from the app. The app has no test target, so this package test scans `App/Sources`.
final class ShortcutLiteralLintTests: XCTestCase {
  private static let appSources = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // HelpCoreTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // HelpCore
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root
    .appendingPathComponent("App/Sources")

  /// The one file allowed to turn catalog chords into `.keyboardShortcut`.
  static let adapterFile = "Commands/CatalogShortcut.swift"

  func testEveryKeyboardShortcutInTheAppIsFromTheCatalogOrDocumentedThere() throws {
    let scan = try ShortcutLiteralScanner.scan(Self.appSources)

    XCTAssertGreaterThan(scan.fileCount, 50, "the scan did not reach App/Sources")
    XCTAssertTrue(
      scan.literals.contains { $0.file == Self.adapterFile },
      "\(Self.adapterFile) must hold the catalog's .keyboardShortcut call")
    let problems = ShortcutLiteralLint.problems(
      literals: scan.literals, allowList: ShortcutLiteralLint.catalogAllowList, adapterFile: Self.adapterFile)
    XCTAssertEqual(problems, [], "\n" + problems.joined(separator: "\n"))
  }

  func testTheLintRejectsAStrayLiteralAndAStaleAllowListEntry() {
    let literals = [
      ShortcutLiteral(file: "Files/EditorPaneView.swift", line: 9, arguments: "\"s\", modifiers: .command"),
      ShortcutLiteral(file: "Git/GitPanelView.swift", line: 4, arguments: "\"k\", modifiers: .command"),
      ShortcutLiteral(file: "Sessions/X.swift", line: 2, arguments: "shortcut"),
      ShortcutLiteral(file: "Commands/CatalogShortcut.swift", line: 1, arguments: "chord.keyboardShortcut"),
    ]
    let allowList = [
      AllowedLiteral(file: "Files/EditorPaneView.swift", chord: KeyChord("s", .command)),
      AllowedLiteral(file: "Files/FindBarView.swift", chord: KeyChord(.escape)),
    ]

    XCTAssertEqual(
      ShortcutLiteralLint.problems(literals: literals, allowList: allowList, adapterFile: "Commands/CatalogShortcut.swift"),
      [
        "Git/GitPanelView.swift:4: ⌘K is not in ShortcutCatalog. Bind it with .catalogShortcut(_:), or add a"
          + " .documented(.viewLiteral(\"Git/GitPanelView.swift\")) entry.",
        "Sessions/X.swift:2: .keyboardShortcut(shortcut) is not a literal key. Only"
          + " Commands/CatalogShortcut.swift may bind a computed shortcut.",
        "ShortcutCatalog documents Esc in Files/FindBarView.swift, but that file has no such .keyboardShortcut.",
      ])
  }

  func testReadsTheLiteralFormsSwiftUIAccepts() {
    let cases: [(String, KeyChord?)] = [
      ("\"w\", modifiers: .command", KeyChord("w", .command)),
      ("\"f\", modifiers: [.command, .shift]", KeyChord("f", [.command, .shift])),
      ("\"s\"", KeyChord("s", .command)),
      (".escape, modifiers: []", KeyChord(.escape)),
      (".return, modifiers: [.shift, .command]", KeyChord(.return, [.shift, .command])),
      (".defaultAction", KeyChord(.return)),
      (".cancelAction", KeyChord(.escape)),
      ("KeyEquivalent(Character(\"\\(n)\")), modifiers: .command", nil),
      ("shortcut", nil),
    ]
    for (arguments, chord) in cases {
      XCTAssertEqual(ShortcutLiteral(file: "F.swift", line: 1, arguments: arguments).chord, chord, arguments)
    }
  }

  func testTheScannerSkipsCommentLinesAndReportsLines() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder.appendingPathComponent("A"), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = """
      // a hidden `.keyboardShortcut(` button would not fire
      Button("Go") {}
        .keyboardShortcut(.return, modifiers: [])
      """
    try source.write(to: folder.appendingPathComponent("A/B.swift"), atomically: true, encoding: .utf8)

    let scan = try ShortcutLiteralScanner.scan(folder)

    XCTAssertEqual(scan.literals, [ShortcutLiteral(file: "A/B.swift", line: 3, arguments: ".return, modifiers: []")])
  }
}

// MARK: - Lint

/// A `.keyboardShortcut(…)` call in app code: its file (relative to `App/Sources`), line and
/// argument text.
struct ShortcutLiteral: Equatable {
  let file: String
  let line: Int
  let arguments: String

  /// The chord a literal call binds, or nil when the arguments are not a literal key.
  var chord: KeyChord? {
    let parts = arguments.components(separatedBy: ", modifiers:")
    let keyPart = parts[0].trimmingCharacters(in: .whitespaces)
    let modifierPart = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : nil
    switch keyPart {
    case ".defaultAction": return modifierPart == nil ? KeyChord(.return) : nil
    case ".cancelAction": return modifierPart == nil ? KeyChord(.escape) : nil
    default: break
    }
    guard let key = Self.key(keyPart) else { return nil }
    guard let modifierPart else { return KeyChord(key, .command) }  // SwiftUI's default
    return Self.modifiers(modifierPart).map { KeyChord(key, $0) }
  }

  private static let namedKeys: [String: ShortcutKey] = [
    ".return": .return, ".escape": .escape, ".delete": .delete, ".tab": .tab, ".space": .space,
    ".leftArrow": .leftArrow, ".rightArrow": .rightArrow, ".upArrow": .upArrow, ".downArrow": .downArrow,
  ]

  private static func key(_ text: String) -> ShortcutKey? {
    if let named = namedKeys[text] { return named }
    guard text.count == 3, text.first == "\"", text.last == "\"" else { return nil }
    return .character(text[text.index(after: text.startIndex)])
  }

  private static func modifiers(_ text: String) -> ShortcutModifiers? {
    let names = text.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
      .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    let table: [String: ShortcutModifiers] = [
      ".command": .command, ".shift": .shift, ".option": .option, ".control": .control,
    ]
    var result: ShortcutModifiers = []
    for name in names where !name.isEmpty {
      guard let modifier = table[name] else { return nil }
      result.insert(modifier)
    }
    return result
  }
}

/// A literal the catalog documents: a `.viewLiteral` entry's file and chord.
struct AllowedLiteral: Equatable {
  let file: String
  let chord: KeyChord
}

enum ShortcutLiteralLint {
  /// The allow-list is the catalog itself: every `.documented(.viewLiteral(file))` entry.
  static var catalogAllowList: [AllowedLiteral] {
    ShortcutCatalog.entries.flatMap { entry -> [AllowedLiteral] in
      guard case .documented(.viewLiteral(let file)) = entry.kind else { return [] }
      return entry.chords.map { AllowedLiteral(file: file, chord: $0) }
    }
  }

  /// One message per literal the catalog does not cover, and per allow-list entry no literal
  /// matches (a stale entry would document a key the app no longer binds).
  static func problems(
    literals: [ShortcutLiteral], allowList: [AllowedLiteral], adapterFile: String
  ) -> [String] {
    var problems: [String] = []
    for literal in literals where literal.file != adapterFile {
      guard let chord = literal.chord else {
        problems.append(
          "\(literal.file):\(literal.line): .keyboardShortcut(\(literal.arguments)) is not a literal key. Only"
            + " \(adapterFile) may bind a computed shortcut.")
        continue
      }
      if !allowList.contains(AllowedLiteral(file: literal.file, chord: chord)) {
        problems.append(
          "\(literal.file):\(literal.line): \(chord.display) is not in ShortcutCatalog. Bind it with"
            + " .catalogShortcut(_:), or add a .documented(.viewLiteral(\"\(literal.file)\")) entry.")
      }
    }
    for allowed in allowList
    where !literals.contains(where: { $0.file == allowed.file && $0.chord == allowed.chord }) {
      problems.append(
        "ShortcutCatalog documents \(allowed.chord.display) in \(allowed.file), but that file has no such"
          + " .keyboardShortcut.")
    }
    return problems
  }
}

enum ShortcutLiteralScanner {
  struct Scan {
    let fileCount: Int
    let literals: [ShortcutLiteral]
  }

  private static let call = "keyboardShortcut("

  /// Every `keyboardShortcut(` call in the Swift files under `root`, skipping `//` comment lines.
  static func scan(_ root: URL) throws -> Scan {
    guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else {
      throw CocoaError(.fileReadNoSuchFile)
    }
    var fileCount = 0
    var literals: [ShortcutLiteral] = []
    let rootPath = root.standardizedFileURL.path + "/"
    for case let url as URL in enumerator where url.pathExtension == "swift" {
      fileCount += 1
      let relative = String(url.standardizedFileURL.path.dropFirst(rootPath.count))
      let lines = try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\n")
      for (index, line) in lines.enumerated()
      where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
        literals += calls(in: line).map { ShortcutLiteral(file: relative, line: index + 1, arguments: $0) }
      }
    }
    return Scan(fileCount: fileCount, literals: literals.sorted { ($0.file, $0.line) < ($1.file, $1.line) })
  }

  /// The argument text of each call on one line, up to its matching `)`. A call is
  /// `keyboardShortcut(` after anything but an identifier character, so `.keyboardShortcut(` and a
  /// bare `keyboardShortcut(` inside a `View` extension both count.
  private static func calls(in line: String) -> [String] {
    var arguments: [String] = []
    var rest = Substring(line)
    while let found = rest.range(of: call) {
      if found.lowerBound > rest.startIndex {
        let before = rest[rest.index(before: found.lowerBound)]
        if before.isLetter || before.isNumber || before == "_" {
          rest = rest[found.upperBound...]
          continue
        }
      }
      var depth = 1
      var end = found.upperBound
      while end < rest.endIndex, depth > 0 {
        if rest[end] == "(" { depth += 1 }
        if rest[end] == ")" { depth -= 1 }
        if depth > 0 { end = rest.index(after: end) }
      }
      arguments.append(String(rest[found.upperBound..<end]))
      rest = end < rest.endIndex ? rest[rest.index(after: end)...] : ""
    }
    return arguments
  }
}
