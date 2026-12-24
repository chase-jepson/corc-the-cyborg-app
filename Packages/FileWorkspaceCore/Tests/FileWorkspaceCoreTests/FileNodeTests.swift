import XCTest

@testable import FileWorkspaceCore

final class FileNodeTests: XCTestCase {
  func testIdentityIsItsURL() {
    let node = FileNode(name: "a.txt", url: URL(fileURLWithPath: "/tmp/a.txt"), kind: .file)
    XCTAssertEqual(node.id, node.url)
  }

  func testDisplayChildrenIsNilForAFileEvenIfChildrenWereConstructedNonEmpty() {
    // A file should never show a SwiftUI disclosure control. Constructing one with non-empty
    // `children` shouldn't happen via FileTreeBuilder, but the display property must still key off
    // `kind`, not array emptiness, so a malformed node fails safe.
    let stray = FileNode(name: "weird", url: URL(fileURLWithPath: "/tmp/weird"), kind: .directory)
    let file = FileNode(
      name: "a.txt", url: URL(fileURLWithPath: "/tmp/a.txt"), kind: .file, children: [stray])

    XCTAssertNil(file.displayChildren)
  }

  func testDisplayChildrenIsTheChildrenArrayForADirectory() {
    let child = FileNode(name: "a.txt", url: URL(fileURLWithPath: "/tmp/dir/a.txt"), kind: .file)
    let dir = FileNode(
      name: "dir", url: URL(fileURLWithPath: "/tmp/dir"), kind: .directory, children: [child])

    XCTAssertEqual(dir.displayChildren, [child])
  }

  // MARK: - Entries the tree lists but does not open (QA pass 5 B1)

  func testALinkOrAnUnreadableFolderHasNoDisclosureArrow() {
    let link = FileNode(name: "l", url: URL(fileURLWithPath: "/tmp/l"), kind: .link(destination: "src"))
    let locked = FileNode(name: "k", url: URL(fileURLWithPath: "/tmp/k"), kind: .unreadable(reason: "No."))

    XCTAssertNil(link.displayChildren)
    XCTAssertNil(locked.displayChildren)
    XCTAssertEqual(link.flattenedFiles, [])
    XCTAssertEqual(locked.flattenedFiles, [])
  }

  /// The row's help says what the entry is and why it does not open.
  func testALinkAndAnUnreadableFolderSayWhatTheyAre() {
    let link = FileNode(name: "l", url: URL(fileURLWithPath: "/tmp/l"), kind: .link(destination: "repo/src"))
    let locked = FileNode(
      name: "k", url: URL(fileURLWithPath: "/tmp/k"), kind: .unreadable(reason: "You don't have permission."))
    let file = FileNode(name: "a.txt", url: URL(fileURLWithPath: "/tmp/a.txt"), kind: .file)

    XCTAssertEqual(link.note, "A link to “repo/src”. Corc lists links to folders but does not open them.")
    XCTAssertEqual(locked.note, "Corc can't read this folder. You don't have permission.")
    XCTAssertNil(file.note)
  }

  /// The tree's selection opens only what the tree lists as a file.
  func testNodeAtFindsAnEntryAnywhereUnderTheNode() {
    let deep = FileNode(name: "b.txt", url: URL(fileURLWithPath: "/tmp/p/a/b.txt"), kind: .file)
    let link = FileNode(name: "l", url: URL(fileURLWithPath: "/tmp/p/l"), kind: .link(destination: "x"))
    let folder = FileNode(name: "a", url: URL(fileURLWithPath: "/tmp/p/a"), kind: .directory, children: [deep])
    let root = FileNode(name: "p", url: URL(fileURLWithPath: "/tmp/p"), kind: .directory, children: [folder, link])

    XCTAssertEqual(root.node(at: deep.url), deep)
    XCTAssertEqual(root.node(at: link.url)?.kind, .link(destination: "x"))
    XCTAssertEqual(root.node(at: root.url), root)
    XCTAssertNil(root.node(at: URL(fileURLWithPath: "/tmp/p/missing.txt")))
  }
}
