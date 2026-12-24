import XCTest

@testable import FileWorkspaceCore

/// Find-in-project (search file contents across the whole project). `ProjectSearchEngine.search`
/// walks the project tree the SAME way `FileTreeBuilder` does — reusing `IgnoreRules` rather than
/// reinventing directory skipping — so a match can never leak from `.git`/`node_modules`/etc. Pure
/// filesystem read + `FindState`'s tested UTF-16 match logic; no regex, no caching, no UI.
final class ProjectSearchEngineTests: XCTestCase {
  private var root: URL!

  override func setUpWithError() throws {
    root = URL(fileURLWithPath: "/private/tmp")
      .appendingPathComponent("pse-fixture-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: root)
  }

  @discardableResult
  private func write(_ text: String, to relativePath: String) throws -> URL {
    let url = root.appendingPathComponent(relativePath)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try text.write(to: url, atomically: true, encoding: .utf8)
    return url
  }

  func testFindsMatchesInRealFilesWithCorrectLineNumbersAndRanges() throws {
    try write("first line\nneedle here\nthird needle line\n", to: "src/App.swift")

    let matches = ProjectSearchEngine.search("needle", in: root)

    XCTAssertEqual(matches.count, 2)
    XCTAssertEqual(matches[0].lineNumber, 2)
    XCTAssertEqual(matches[0].lineText, "needle here")
    XCTAssertEqual(matches[0].matchRange, 0..<6)
    XCTAssertEqual(matches[1].lineNumber, 3)
    XCTAssertEqual(matches[1].lineText, "third needle line")
    XCTAssertEqual(matches[1].matchRange, 6..<12)
  }

  func testDocumentRangeLocatesTheMatchInTheFullFileText() throws {
    let fullText = "first line\nneedle here\nthird needle line\n"
    try write(fullText, to: "src/App.swift")

    let matches = ProjectSearchEngine.search("needle", in: root)

    for match in matches {
      let nsText = fullText as NSString
      let extracted = nsText.substring(
        with: NSRange(location: match.documentRange.lowerBound, length: match.documentRange.count))
      XCTAssertEqual(extracted, "needle")
    }
  }

  func testNoMatchesLeakFromGitOrNodeModules() throws {
    try write("needle in real file\n", to: "src/App.swift")
    try write("needle in git internals\n", to: ".git/HEAD")
    try write("needle in node_modules\n", to: "node_modules/pkg/index.js")

    let matches = ProjectSearchEngine.search("needle", in: root)

    XCTAssertEqual(matches.map { $0.fileURL.lastPathComponent }, ["App.swift"])
  }

  func testGitignoredContentIsOmittedButNamedEntriesCanBeShownInTree() throws {
    try write("build/\n*.secret\n", to: ".gitignore")
    try write("needle\n", to: "build/output.txt")
    try write("needle\n", to: "token.secret")
    try write("needle\n", to: "source.txt")
    let git = Process()
    git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    git.arguments = ["-C", root.path, "init", "-q"]
    try git.run()
    git.waitUntilExit()
    XCTAssertEqual(git.terminationStatus, 0)

    let tree = try FileTreeBuilder().build(root: root)
    let ignoredDirectory = try XCTUnwrap(tree.node(at: root.appendingPathComponent("build")))
    XCTAssertTrue(ignoredDirectory.isGitIgnored)
    XCTAssertNotNil(ignoredDirectory.note)
    XCTAssertTrue(tree.flattenedFiles.contains { $0.name == "output.txt" }, "Quick Open keeps visible files")
    XCTAssertEqual(
      ProjectSearchEngine.search("needle", in: root).map(\.fileURL.lastPathComponent),
      ["source.txt"])
  }

  func testAdditionalHiddenNameIsOmittedFromTreeAndSearch() throws {
    try write("needle", to: "cache/private.txt")
    try write("needle", to: "source.txt")
    let rules = IgnoreRules(ignoredNames: IgnoreRules.default.ignoredNames.union(["cache"]))

    XCTAssertNil(try FileTreeBuilder(ignoreRules: rules).build(root: root).node(at: root.appendingPathComponent("cache")))
    XCTAssertEqual(ProjectSearchEngine.search("needle", in: root, ignoreRules: rules).map(\.fileURL.lastPathComponent), ["source.txt"])
  }

  func testTrackedFileInsideIgnoredDirectoryRemainsSearchable() throws {
    try write("build/\n", to: ".gitignore")
    try write("needle", to: "build/kept.txt")
    try write("needle", to: "build/ignored.txt")
    try git(["init", "-q"], in: root)
    try git(["add", "-f", "build/kept.txt"], in: root)

    XCTAssertEqual(
      ProjectSearchEngine.search("needle", in: root).map(\.fileURL.lastPathComponent),
      ["kept.txt"])
  }

  func testSymlinkedProjectRootStillUsesGitignore() throws {
    try write("*.secret\n", to: ".gitignore")
    try write("needle", to: "hidden.secret")
    try write("needle", to: "source.txt")
    try git(["init", "-q"], in: root)
    let alias = root.deletingLastPathComponent().appendingPathComponent("pse-alias-\(UUID().uuidString)")
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: root)
    defer { try? FileManager.default.removeItem(at: alias) }

    XCTAssertEqual(
      ProjectSearchEngine.search("needle", in: alias).map(\.fileURL.lastPathComponent),
      ["source.txt"])
  }

  func testNestedRepositoryDoesNotEraseOuterGitignoreResults() throws {
    try write("*.secret\n", to: ".gitignore")
    try write("needle", to: "outer.secret")
    try write("needle", to: "outer.txt")
    try write("*.tmp\n", to: "nested/.gitignore")
    try write("needle", to: "nested/inner.tmp")
    try write("needle", to: "nested/inner.txt")
    try git(["init", "-q"], in: root)
    let nested = root.appendingPathComponent("nested")
    try git(["init", "-q"], in: nested)
    try git(["add", "."], in: nested)
    try git(["-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-qm", "init"], in: nested)
    try git(["add", "nested"], in: root)

    XCTAssertEqual(
      Set(ProjectSearchEngine.search("needle", in: root).map(\.fileURL.lastPathComponent)),
      ["outer.txt", "inner.txt"])
  }

  func testOuterIgnoredNestedRepositoryDoesNotLeakInnerFilesIntoSearch() throws {
    try write("vendor/\n", to: ".gitignore")
    try write("needle", to: "vendor/inner.txt")
    try write("needle", to: "outer.txt")
    try git(["init", "-q"], in: root)
    try git(["init", "-q"], in: root.appendingPathComponent("vendor"))

    let tree = try FileTreeBuilder().build(root: root)
    XCTAssertTrue(try XCTUnwrap(tree.node(at: root.appendingPathComponent("vendor"))).isGitIgnored)
    XCTAssertEqual(
      ProjectSearchEngine.search("needle", in: root).map(\.fileURL.lastPathComponent),
      ["outer.txt"])
  }

  private func git(_ arguments: [String], in directory: URL) throws {
    let command = Process()
    command.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    command.arguments = ["-C", directory.path] + arguments
    command.standardOutput = FileHandle.nullDevice
    command.standardError = FileHandle.nullDevice
    try command.run()
    command.waitUntilExit()
    XCTAssertEqual(command.terminationStatus, 0, "git \(arguments.joined(separator: " "))")
  }

  /// Review N2: a file that starts with a UTF-8 BOM. The editor keeps the BOM as U+FEFF, one UTF-16
  /// unit, so a result's range must count it too, or it selects one character early.
  func testARangeInABOMFileMatchesTheEditorsText() throws {
    let url = root.appendingPathComponent("bom.txt")
    let bytes: [UInt8] = [0xEF, 0xBB, 0xBF] + Array("hello\r\nneedle here\r\n".utf8)
    try Data(bytes).write(to: url)

    let match = try XCTUnwrap(ProjectSearchEngine.search("needle", in: root).first)

    let editorText = String(decoding: bytes, as: UTF8.self) as NSString
    let expected = editorText.range(of: "needle")
    XCTAssertEqual(match.documentRange, expected.location..<NSMaxRange(expected))
    XCTAssertEqual(match.lineNumber, 2)
  }

  func testSkipsNonUTF8Files() throws {
    let binaryURL = root.appendingPathComponent("binary.dat")
    // 0xFF and 0xFE are never valid UTF-8 lead bytes, so this file is guaranteed non-UTF-8.
    let invalidBytes: [UInt8] = [0xFF, 0xFE, 0x6E, 0x65, 0x65, 0x64, 0x6C, 0x65]
    try Data(invalidBytes).write(to: binaryURL)
    try write("needle in text file\n", to: "readme.txt")

    let matches = ProjectSearchEngine.search("needle", in: root)

    XCTAssertEqual(matches.map { $0.fileURL.lastPathComponent }, ["readme.txt"])
  }

  func testIsCaseInsensitiveByDefault() throws {
    try write("Needle NEEDLE needle\n", to: "a.txt")

    let matches = ProjectSearchEngine.search("needle", in: root)

    XCTAssertEqual(matches.count, 3)
  }

  func testCaseSensitiveOptionMatchesExactly() throws {
    try write("Needle NEEDLE needle\n", to: "a.txt")

    let matches = ProjectSearchEngine.search("needle", in: root, caseSensitive: true)

    XCTAssertEqual(matches.count, 1)
  }

  func testAnEmptyQueryFindsNothing() throws {
    try write("needle\n", to: "a.txt")

    XCTAssertTrue(ProjectSearchEngine.search("", in: root).isEmpty)
  }

  func testAQueryWithNoMatchesReturnsNoResults() throws {
    try write("nothing to see here\n", to: "a.txt")

    XCTAssertTrue(ProjectSearchEngine.search("zzz", in: root).isEmpty)
  }
}
