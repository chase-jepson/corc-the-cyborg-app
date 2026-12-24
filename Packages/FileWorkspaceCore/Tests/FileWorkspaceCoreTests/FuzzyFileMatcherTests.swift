import XCTest

@testable import FileWorkspaceCore

/// Quick-open matching (⌘P). `flattenedFiles` collects the tree's files depth-first; `FuzzyFileMatcher`
/// keeps only files whose relative path contains the query as a subsequence, ranked so contiguous and
/// path-boundary matches come first. Pure string work — no filesystem needed.
final class FuzzyFileMatcherTests: XCTestCase {
  private let root = URL(fileURLWithPath: "/proj")

  private func file(_ path: String) -> FileNode {
    let url = root.appendingPathComponent(path)
    return FileNode(name: url.lastPathComponent, url: url, kind: .file)
  }

  private func tree() -> FileNode {
    // /proj
    //   src/
    //     App.swift
    //     model/Store.swift
    //   README.md
    let store = file("src/model/Store.swift")
    let model = FileNode(
      name: "model", url: root.appendingPathComponent("src/model"), kind: .directory,
      children: [store])
    let app = file("src/App.swift")
    let src = FileNode(
      name: "src", url: root.appendingPathComponent("src"), kind: .directory, children: [app, model])
    let readme = file("README.md")
    return FileNode(name: "proj", url: root, kind: .directory, children: [src, readme])
  }

  func testFlattenedFilesReturnsOnlyFilesDepthFirst() {
    let files = tree().flattenedFiles.map(\.url.lastPathComponent)
    XCTAssertEqual(files, ["App.swift", "Store.swift", "README.md"])
  }

  func testExcludesCandidatesThatAreNotASubsequence() {
    let files = tree().flattenedFiles
    let ranked = FuzzyFileMatcher.rank("zzz", in: files, relativeTo: root)
    XCTAssertTrue(ranked.isEmpty)
  }

  func testMatchesAsASubsequenceAcrossThePath() {
    // "srcmodel" is a subsequence of "src/model/Store.swift" but not of "src/App.swift".
    let files = tree().flattenedFiles
    let ranked = FuzzyFileMatcher.rank("srcmodel", in: files, relativeTo: root)
    XCTAssertEqual(ranked.map(\.url.lastPathComponent), ["Store.swift"])
  }

  func testIsCaseInsensitive() {
    let files = tree().flattenedFiles
    let ranked = FuzzyFileMatcher.rank("APP", in: files, relativeTo: root)
    XCTAssertEqual(ranked.first?.url.lastPathComponent, "App.swift")
  }

  func testAContiguousSubstringMatchOutranksAScatteredOne() {
    // Both file names contain s, t, o in order — "sto" is a subsequence of each. In "Store.swift" the
    // three sit contiguously ("Sto"); in "settings-old.txt" they are scattered (s…t…o). The
    // contiguous one must rank first, which is exactly what the contiguity bonus buys.
    let files = [file("settings-old.txt"), file("Store.swift")]
    let ranked = FuzzyFileMatcher.rank("sto", in: files, relativeTo: root)
    XCTAssertEqual(
      ranked.first?.url.lastPathComponent, "Store.swift",
      "the contiguous match should rank first")
  }

  func testAnEmptyQueryReturnsAllFilesInInputOrder() {
    let files = tree().flattenedFiles
    let ranked = FuzzyFileMatcher.rank("", in: files, relativeTo: root)
    XCTAssertEqual(ranked.map(\.id), files.map(\.id))
  }
}
