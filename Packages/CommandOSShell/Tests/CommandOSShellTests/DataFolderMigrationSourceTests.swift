import Foundation
import XCTest

/// The resolution and the move take their Application Support folder as a parameter, with no default that
/// points at HOME: a call without one does not compile, so no test, script or rehearsal can reach this Mac's
/// folder by leaving it out. And no test in any package reaches it either (review-r1 S3).
final class DataFolderMigrationSourceTests: XCTestCase {
  private static let package = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CommandOSShellTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CommandOSShell
  private static let packages = package.deletingLastPathComponent()

  /// Names that reach this Mac's home or its data folder.
  private static let homeNames = [
    "applicationSupportDirectory", "NSHomeDirectory", "homeDirectoryForCurrentUser", "standardApplicationSupport",
    "standardURL", "CommandOSDataFolder.url ", "CommandOSDataFolder.url)", "CommandOSDataFolder.url.",
    "CommandOSDataFolder.url\n", "thisMac",
  ]

  private static func files(in folder: String, named prefix: String) throws -> [(name: String, text: String)] {
    let url = package.appendingPathComponent(folder)
    return try FileManager.default.contentsOfDirectory(atPath: url.path).sorted()
      .filter { $0.hasPrefix(prefix) && $0.hasSuffix(".swift") }
      .map { ($0, try String(contentsOf: url.appendingPathComponent($0), encoding: .utf8)) }
  }

  /// ⟲ No `applicationSupport` parameter has a default, and the migration's files never look up HOME.
  func testTheMigrationCannotBeCalledWithoutARoot() throws {
    let sources = try Self.files(in: "Sources/CommandOSShell", named: "DataFolderMigration")
    XCTAssertGreaterThanOrEqual(sources.count, 4, "the migration's files were not found")
    let defaulted = try NSRegularExpression(pattern: #"applicationSupport(\s+\w+)?\s*:\s*URL\s*="#)
    let folderFile = Self.package.appendingPathComponent("Sources/CommandOSShell/CommandOSDataFolder.swift")
    let folder = (name: folderFile.lastPathComponent, text: try String(contentsOf: folderFile, encoding: .utf8))
    for (name, text) in sources + [folder] {
      let code = TestSourceScan.code(text)
      let range = NSRange(code.startIndex..., in: code)
      XCTAssertNil(defaulted.firstMatch(in: code, range: range), "\(name): an applicationSupport parameter has a default")
      guard name != folder.name else { continue }
      for home in Self.homeNames {
        XCTAssertFalse(code.contains(home), "\(name) reaches this Mac's folder with \(home)")
      }
    }
    XCTAssertTrue(
      TestSourceScan.code(folder.text).contains("init(applicationSupport: URL, fileSystem: any DataFolderFileSystem)"))
  }

  /// ⟲ (review-r1 S3) No test in any package reads this Mac's data folder, installs one, or makes a migration
  /// or a slot anywhere but the test support, whose one gate checks every root.
  func testNoTestReachesThisMacsDataFolder() throws {
    let scan = try TestSourceScan.scan(packages: Self.packages)

    XCTAssertGreaterThan(scan.files, 500, "the test files were not found")
    XCTAssertEqual(scan.offenses, [])
    XCTAssertEqual(scan.unread, [], "the scan lost the end of these files: a literal it did not close hides code")
  }

  /// The scan flags each name in code — an interpolation is code — and never in a literal or a comment.
  func testTheScanFlagsAPlantedFile() throws {
    let packages = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
      .appendingPathComponent("r1-scan-\(UUID().uuidString.prefix(8))", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: packages) }
    let tests = packages.appendingPathComponent("Planted/Tests/PlantedTests", isDirectory: true)
    try FileManager.default.createDirectory(at: tests, withIntermediateDirectories: true)
    try Self.planted.write(to: tests.appendingPathComponent("Planted.swift"), atomically: true, encoding: .utf8)
    try Self.plantedSupport.write(
      to: tests.appendingPathComponent(TestSourceScan.supportFile), atomically: true, encoding: .utf8)

    let scan = try TestSourceScan.scan(packages: packages)

    XCTAssertEqual(scan.files, 2)
    XCTAssertEqual(scan.unread, [])
    XCTAssertEqual(
      scan.offenses,
      [
        "Planted/Tests/PlantedTests/Planted.swift:10: CommandOSDataFolder.url",
        "Planted/Tests/PlantedTests/DataFolderMigrationTestSupport.swift:2: CommandOSDataFolder.url",
        "Planted/Tests/PlantedTests/Planted.swift:1: CommandOSDataFolder.url",
        "Planted/Tests/PlantedTests/Planted.swift:2: CommandOSDataFolder.install(",
        "Planted/Tests/PlantedTests/Planted.swift:3: CommandOSDataFolder.standardURL",
        "Planted/Tests/PlantedTests/Planted.swift:4: standardApplicationSupport",
        "Planted/Tests/PlantedTests/Planted.swift:5: DataFolderMigration(",
        "Planted/Tests/PlantedTests/Planted.swift:6: DataFolderSlot(",
        "Planted/Tests/PlantedTests/Planted.swift:7: CommandOSDataFolder.url",
        "Planted/Tests/PlantedTests/Planted.swift:8: DataFolderMigration(",
        "Planted/Tests/PlantedTests/Planted.swift:9: .init(applicationSupport:",
        "Planted/Tests/PlantedTests/Planted.swift:11: .init(applicationSupport:",
        "Planted/Tests/PlantedTests/Planted.swift:21: DataFolderLaunch.resolve(",
        "Planted/Tests/PlantedTests/Planted.swift:22: thisMacPreferences",
      ].sorted())
  }

  /// ⟲ (review-r1 LOW-3) The support's root gate resolves links: a link under a fake folder that leads out of
  /// it is refused, and so is a `..` step.
  func testTheFakeRootGateResolvesLinks() throws {
    let support = try FakeApplicationSupport()
    defer { support.remove() }
    let escape = support.base.appendingPathComponent("escape")
    XCTAssertEqual(symlink("/usr/share", escape.path), 0)

    XCTAssertTrue(FakeApplicationSupport.isFakeRoot(support.root))
    XCTAssertTrue(FakeApplicationSupport.isFakeRoot(support.root.appendingPathComponent("not made yet")))
    XCTAssertFalse(FakeApplicationSupport.isFakeRoot(escape))
    XCTAssertFalse(FakeApplicationSupport.isFakeRoot(escape.appendingPathComponent("Application Support")))
    XCTAssertFalse(FakeApplicationSupport.isFakeRoot(support.base.appendingPathComponent("../../usr")))
    XCTAssertFalse(FakeApplicationSupport.isFakeRoot(URL(fileURLWithPath: "/private/tmp/elsewhere")))
  }

  /// Lines 1–11 are offenses (8–9: across a line break, by two rules; 10: after a one-quote raw string, which
  /// opens no multi-line literal; 11: a slot made with `.init`; 21: the launch path; 22: this Mac's Preferences
  /// folders); the rest are literals, comments and allowed calls.
  private static let planted = ##"""
    let a = CommandOSDataFolder.url
    CommandOSDataFolder.install(override: folder)
    let b = CommandOSDataFolder . standardURL
    let c = CommandOSDataFolder.standardApplicationSupport
    let d = DataFolderMigration(applicationSupport: root, kind: .migrating, otherAppRunning: false, appCommit: "x")
    let e = DataFolderSlot (applicationSupport: root, fileSystem: LiveDataFolderFileSystem())
    let f = "folder: \(CommandOSDataFolder.url.path)"
    let g = DataFolderMigration
      .init(applicationSupport: root, kind: .migrating, otherAppRunning: false, appCommit: "x")
    let o = #"""#; let p = CommandOSDataFolder.url
    let q: DataFolderSlot = .init(applicationSupport: root, fileSystem: LiveDataFolderFileSystem())
    let h = "CommandOSDataFolder.url and CommandOSDataFolder.install(override: x)"
    // CommandOSDataFolder.standardURL and DataFolderSlot(
    /* standardApplicationSupport /* DataFolderMigration( */ CommandOSDataFolder.url */
    let i = #"DataFolderMigration(applicationSupport: "\(x)")"#
    let j = """
      CommandOSDataFolder.url
      """
    let k = CommandOSDataFolder.url(inApplicationSupport: root)
    let l = DataFolderMigrationRecord(from: "a", to: "b", time: Date(), appCommit: "c", themeSwitched: false)
    let r = DataFolderLaunch . resolve(plan, otherAppRunning: false, appCommit: "x", install: { _ in })
    let u = DataFolderRehearsalFlags.refusal(ofDefaultsSuite: "/x", preferences: DataFolderRehearsalFlags.thisMacPreferences)
    """##

  /// The support file may make migrations and slots, but never read this Mac's folder.
  private static let plantedSupport = #"""
    let m = DataFolderMigration(applicationSupport: root, kind: .migrating, otherAppRunning: false, appCommit: "x")
    let n = CommandOSDataFolder.url
    let s: DataFolderSlot = .init(applicationSupport: root, fileSystem: LiveDataFolderFileSystem())
    let t = DataFolderLaunch.resolve(plan, otherAppRunning: false, appCommit: "x", install: { _ in })
    """#
}

/// A scan of every `Packages/*/Tests/**/*.swift` for code that reaches this Mac's data folder. Literals and
/// comments are blanked first (`code`), so a source pin that quotes the App's text is not code.
enum TestSourceScan {
  /// The one file allowed to make a migration or a slot: its gate checks every root.
  static let supportFile = "DataFolderMigrationTestSupport.swift"

  private struct Rule {
    let name: String
    let pattern: NSRegularExpression
    let allowedInSupport: Bool
  }

  private static let rules: [Rule] = [
    // `CommandOSDataFolder.url(inApplicationSupport:)` builds a path; the bare `url` reads this Mac's folder.
    rule("CommandOSDataFolder.url", #"\bCommandOSDataFolder\s*\.\s*url\b(?!\s*\()"#),
    rule("CommandOSDataFolder.install(", #"\bCommandOSDataFolder\s*\.\s*install\s*\("#),
    rule("CommandOSDataFolder.standardURL", #"\bCommandOSDataFolder\s*\.\s*standardURL\b"#),
    rule("standardApplicationSupport", #"\bstandardApplicationSupport\b"#),
    rule("DataFolderMigration(", #"\bDataFolderMigration\s*(\(|\.\s*init\b)"#, allowedInSupport: true),
    rule("DataFolderSlot(", #"\bDataFolderSlot\s*(\(|\.\s*init\b)"#, allowedInSupport: true),
    // The App's launch path runs a migration of its own (RN2): only through the support's gate.
    rule("DataFolderLaunch.resolve(", #"\bDataFolderLaunch\s*\.\s*resolve\s*\("#, allowedInSupport: true),
    // A migration or a slot made as `let x: DataFolderSlot = .init(applicationSupport: …)` (review-r1 LOW-3).
    rule(".init(applicationSupport:", #"\.init\s*\(\s*applicationSupport\s*:"#, allowedInSupport: true),
    // This Mac's Preferences folders, which hold the real settings (review-rn2 L3): a test passes a fake one.
    rule("thisMacPreferences", #"\bthisMacPreferences\b"#),
  ]

  private static func rule(_ name: String, _ pattern: String, allowedInSupport: Bool = false) -> Rule {
    // The patterns are fixed: a bad one is a bug in this file.
    Rule(name: name, pattern: try! NSRegularExpression(pattern: pattern), allowedInSupport: allowedInSupport)
  }

  /// Every offense under `packages`, as "path from `packages`:line: rule", sorted; how many files were read;
  /// and each file whose code no longer ends as its source does (a literal the scanner did not close).
  static func scan(packages: URL) throws -> (files: Int, offenses: [String], unread: [String]) {
    var files = 0
    var offenses: [String] = []
    var unread: [String] = []
    for name in try FileManager.default.contentsOfDirectory(atPath: packages.path).sorted() {
      let tests = packages.appendingPathComponent(name).appendingPathComponent("Tests")
      guard let walker = FileManager.default.enumerator(at: tests, includingPropertiesForKeys: nil) else { continue }
      for case let file as URL in walker where file.pathExtension == "swift" {
        files += 1
        let path = String(file.path.dropFirst(packages.path.count + 1))
        let source = try String(contentsOf: file, encoding: .utf8)
        let code = code(source)
        offenses += offensesIn(code, isSupport: file.lastPathComponent == supportFile).map { "\(path):\($0)" }
        if lastCode(source) != lastCode(code) { unread.append(path) }
      }
    }
    return (files, offenses.sorted(), unread.sorted())
  }

  /// The last scalar that is not white space.
  private static func lastCode(_ text: String) -> Unicode.Scalar? {
    text.unicodeScalars.last { !CharacterSet.whitespacesAndNewlines.contains($0) }
  }

  /// "line: rule" for each rule that matches `code`.
  private static func offensesIn(_ code: String, isSupport: Bool) -> [String] {
    let range = NSRange(code.startIndex..., in: code)
    var found: [String] = []
    for rule in rules where !(isSupport && rule.allowedInSupport) {
      for match in rule.pattern.matches(in: code, range: range) {
        guard let start = Range(match.range, in: code)?.lowerBound else { continue }
        let line = code[..<start].reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
        found.append("\(line): \(rule.name)")
      }
    }
    return found
  }

  /// `source` with every comment and string literal blanked to spaces, its line breaks kept; the code of an
  /// interpolation, `\(…)` or `\#(…)`, is kept, since it runs. Single-line, multi-line (`"""`) and raw
  /// (`#"…"#`) literals; nested block comments; `#/…/#` regex literals.
  static func code(_ source: String) -> String {
    var scanner = CodeScanner(Array(source.unicodeScalars))
    scanner.scanCode(untilClosingParenthesis: false)
    var text = String.UnicodeScalarView()
    text.append(contentsOf: scanner.output)
    return String(text)
  }

  private struct CodeScanner {
    let source: [Unicode.Scalar]
    var index = 0
    var output: [Unicode.Scalar] = []

    init(_ source: [Unicode.Scalar]) {
      self.source = source
    }

    private func scalar(at position: Int) -> Unicode.Scalar? {
      position < source.count ? source[position] : nil
    }

    private func starts(_ scalars: [Unicode.Scalar], at position: Int) -> Bool {
      guard position + scalars.count <= source.count else { return false }
      for (offset, scalar) in scalars.enumerated() where source[position + offset] != scalar { return false }
      return true
    }

    /// Only spaces or tabs from `position` to the line break.
    private func endsLine(from position: Int) -> Bool {
      var position = position
      while let scalar = scalar(at: position), scalar == " " || scalar == "\t" { position += 1 }
      return scalar(at: position) == "\n" || scalar(at: position) == "\r"
    }

    private func count(of scalar: Unicode.Scalar, from position: Int) -> Int {
      var count = 0
      while position + count < source.count, source[position + count] == scalar { count += 1 }
      return count
    }

    /// Keeps code; returns after the `)` that closes an interpolation when asked to.
    mutating func scanCode(untilClosingParenthesis: Bool) {
      var depth = 0
      while index < source.count {
        let scalar = source[index]
        if scalar == "/", self.scalar(at: index + 1) == "/" {
          while index < source.count, source[index] != "\n" { index += 1 }
          continue
        }
        if scalar == "/", self.scalar(at: index + 1) == "*" {
          skipBlockComment()
          continue
        }
        if scalar == "#" || scalar == "\"" {
          let hashes = count(of: "#", from: index)
          if self.scalar(at: index + hashes) == "\"" {
            skipLiteral(hashes: hashes)
            continue
          }
          if hashes > 0, self.scalar(at: index + hashes) == "/" {
            skipRegex(hashes: hashes)
            continue
          }
        }
        if untilClosingParenthesis {
          if scalar == "(" { depth += 1 }
          if scalar == ")" {
            if depth == 0 {
              index += 1
              return
            }
            depth -= 1
          }
        }
        output.append(scalar)
        index += 1
      }
    }

    private mutating func skipBlockComment() {
      var depth = 0
      while index < source.count {
        if source[index] == "/", scalar(at: index + 1) == "*" {
          depth += 1
          index += 2
        } else if source[index] == "*", scalar(at: index + 1) == "/" {
          depth -= 1
          index += 2
          if depth == 0 { return }
        } else {
          if source[index] == "\n" { output.append("\n") }
          index += 1
        }
      }
    }

    private mutating func skipLiteral(hashes: Int) {
      let pounds = [Unicode.Scalar](repeating: "#", count: hashes)
      index += hashes
      // `"""` opens a multi-line literal only at the end of its line: `#"""#` is a one-quote raw string.
      let isMultiline = count(of: "\"", from: index) >= 3 && endsLine(from: index + 3)
      index += isMultiline ? 3 : 1
      let close = [Unicode.Scalar](repeating: "\"", count: isMultiline ? 3 : 1) + pounds
      output.append(" ")
      while index < source.count {
        if source[index] == "\"", starts(close, at: index) {
          index += close.count
          output.append(" ")
          return
        }
        if source[index] == "\\", starts(pounds, at: index + 1) {
          let next = index + 1 + hashes
          if scalar(at: next) == "(" {
            index = next + 1
            output.append(" ")
            scanCode(untilClosingParenthesis: true)
            continue
          }
          // An escape: the next scalar is text (a line break after `\` still breaks the line).
          if scalar(at: next) == "\n" { output.append("\n") }
          index = next + 1
          continue
        }
        if source[index] == "\n" { output.append("\n") }
        index += 1
      }
    }

    private mutating func skipRegex(hashes: Int) {
      let close = ["/"] + [Unicode.Scalar](repeating: "#", count: hashes)
      index += hashes + 1
      while index < source.count, !(source[index] == "/" && starts(close, at: index)) {
        if source[index] == "\n" { output.append("\n") }
        index += 1
      }
      index += close.count
    }
  }
}
