import Darwin
import XCTest

@testable import PlaybookCore

/// Plan §3.2 and A10, PB1 issue 2: every other entry in a playbook folder must be a regular file
/// (`lstat`, no links, real path inside the folder), UTF-8 text, 256 KB in total. Anything else fails
/// the run with a plain reason, so a link to `~/.config/gh` or a `.env` never lands in a prompt.
/// Fixtures live under `/private/tmp` only.
final class PlaybookFolderReaderTests: XCTestCase {
  private var root: URL!
  private var folder: URL!
  private let reader = PlaybookFolderReader()
  private var project: URL { root.appendingPathComponent("project") }

  override func setUpWithError() throws {
    root = URL(fileURLWithPath: "/private/tmp/playbookcore-tests-\(UUID().uuidString)")
    folder = root.appendingPathComponent("project/.commandos/playbooks/security")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try write("PLAYBOOK.md", "---\nrole: A\nschedule: manual\n---\nJob.\n")
  }

  override func tearDownWithError() throws {
    try FileManager.default.removeItem(at: root)
  }

  private func write(_ name: String, _ text: String, in directory: URL? = nil) throws {
    try Data(text.utf8).write(to: (directory ?? folder).appendingPathComponent(name))
  }

  private func referenceError(
    _ reader: PlaybookFolderReader? = nil, id: String = "security", project: URL? = nil
  ) -> PlaybookFolderError? {
    do {
      _ = try (reader ?? self.reader).referenceFiles(id: id, project: project ?? self.project)
      return nil
    } catch {
      return error as? PlaybookFolderError
    }
  }

  // MARK: What is read

  func testRegularUTF8FilesAreReadSortedByNameWithoutThePlaybookFile() throws {
    try write("b-notes.md", "second")
    try write("a-scope.txt", "first")

    let files = try reader.referenceFiles(id: "security", project: project)

    XCTAssertEqual(files, [ReferenceFile(name: "a-scope.txt", text: "first"), ReferenceFile(name: "b-notes.md", text: "second")])
  }

  /// Hidden entries (Finder's `.DS_Store`, a planted `.env`, a hidden link) are never opened and never
  /// reach a prompt.
  func testHiddenEntriesAreNeverRead() throws {
    try Data([0xFF, 0x00, 0xFE]).write(to: folder.appendingPathComponent(".DS_Store"))
    try write(".env", "SECRET=1")
    let outside = root.appendingPathComponent("outside.txt")
    try write("outside.txt", "secret", in: root)
    try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent(".link"), withDestinationURL: outside)

    XCTAssertEqual(try reader.referenceFiles(id: "security", project: project), [])
  }

  func testTheFolderCanBeReachedThroughTheTmpLink() throws {
    try write("scope.md", "text")
    let projectViaTmp = URL(fileURLWithPath: project.path.replacingOccurrences(of: "/private/tmp/", with: "/tmp/"))

    XCTAssertEqual(
      try reader.referenceFiles(id: "security", project: projectViaTmp), [ReferenceFile(name: "scope.md", text: "text")])
  }

  // MARK: What is refused

  /// ⟲ A link — to a file outside the folder, or even inside it — is refused, never followed.
  func testALinkIsRefused() throws {
    try write("secret.txt", "token", in: root)
    try FileManager.default.createSymbolicLink(
      at: folder.appendingPathComponent("gh.md"), withDestinationURL: root.appendingPathComponent("secret.txt"))

    XCTAssertEqual(referenceError(), .link("gh.md"))

    try FileManager.default.removeItem(at: folder.appendingPathComponent("gh.md"))
    try write("real.md", "text")
    try FileManager.default.createSymbolicLink(
      at: folder.appendingPathComponent("alias.md"), withDestinationURL: folder.appendingPathComponent("real.md"))
    XCTAssertEqual(referenceError(), .link("alias.md"))
  }

  /// ⟲ A folder, a pipe: not a regular file. A pipe never blocks the read.
  func testNonRegularEntriesAreRefused() throws {
    try FileManager.default.createDirectory(at: folder.appendingPathComponent("more"), withIntermediateDirectories: false)
    XCTAssertEqual(referenceError(), .notRegularFile("more"))

    try FileManager.default.removeItem(at: folder.appendingPathComponent("more"))
    XCTAssertEqual(mkfifo(folder.appendingPathComponent("pipe").path, 0o600), 0)
    XCTAssertEqual(referenceError(), .notRegularFile("pipe"))
  }

  /// ⟲ A hard link is a regular file inside the folder that is also some other file — say
  /// `~/.config/gh/hosts.yml`. Refused.
  func testAHardLinkIsRefused() throws {
    try write("hosts.yml", "oauth_token: x", in: root)
    try FileManager.default.linkItem(
      at: root.appendingPathComponent("hosts.yml"), to: folder.appendingPathComponent("notes.md"))

    XCTAssertEqual(referenceError(), .hardLinked("notes.md"))
  }

  /// ⟲ The opened file's real path must be inside the folder. A swap between the check and the open
  /// is simulated with the resolver.
  func testARealPathOutsideTheFolderIsRefused() throws {
    try write("scope.md", "text")
    let swapped = PlaybookFolderReader(resolvePath: { _ in "/private/tmp/elsewhere/scope.md" })

    XCTAssertEqual(referenceError(swapped), .outsideFolder("scope.md"))
  }

  /// ⟲
  func testNonUTF8TextIsRefused() throws {
    try Data([0x61, 0xFF, 0x62]).write(to: folder.appendingPathComponent("image.png"))

    XCTAssertEqual(referenceError(), .notUTF8("image.png"))
  }

  /// ⟲ 256 KB in total: exactly the cap reads, one byte more is refused.
  func testReferenceFilesAreCappedAt256KBInTotal() throws {
    let half = PlaybookFolderReader.referenceFilesByteLimit / 2
    try write("a.md", String(repeating: "a", count: half))
    try write("b.md", String(repeating: "b", count: half))
    XCTAssertEqual(try reader.referenceFiles(id: "security", project: project).map(\.text.count), [half, half])

    try write("c.md", "c")
    XCTAssertEqual(referenceError(), .tooLarge("reference files"))
    XCTAssertEqual(PlaybookFolderReader.referenceFilesByteLimit, 262_144)
  }

  /// ⟲ A line break of any kind in a name would reshape the prompt: control characters and the
  /// Unicode line and paragraph separators (U+2028, U+2029) are refused.
  func testANameWithALineBreakIsRefused() throws {
    for name in ["a\nb.md", "a\u{2028}b.md", "a\u{2029}b.md"] {
      try write(name, "text")
      XCTAssertEqual(referenceError(), .unusualName(name), name.debugDescription)
      try FileManager.default.removeItem(at: folder.appendingPathComponent(name))
    }
  }

  func testALinkedPlaybookFolderIsRefused() throws {
    let linked = folder.deletingLastPathComponent().appendingPathComponent("linked")
    try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: folder)

    XCTAssertEqual(referenceError(id: "linked"), .folderNotADirectory)
  }

  /// ⟲ A10, LOW-7: the folder's real path must be exactly `<project>/.commandos/playbooks/<id>`. A
  /// committed `.commandos` link reads nothing — whether it points outside the project, or at a
  /// git-ignored folder inside it whose files must not become reference files.
  func testAPlaybookFolderMovedByALinkIsRefused() throws {
    let outside = root.appendingPathComponent("elsewhere")
    let linkedOut = root.appendingPathComponent("linked-out")
    let linkedIn = root.appendingPathComponent("linked-in")
    let ignored = linkedIn.appendingPathComponent("build/cache")
    for target in [outside, ignored] {
      let moved = target.appendingPathComponent("playbooks/security")
      try FileManager.default.createDirectory(at: moved, withIntermediateDirectories: true)
      try write("PLAYBOOK.md", "---\nrole: A\nschedule: manual\n---\nJob.\n", in: moved)
      try write("notes.md", "secret", in: moved)
    }
    try FileManager.default.createDirectory(at: linkedOut, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: linkedOut.appendingPathComponent(".commandos"), withDestinationURL: outside)
    try FileManager.default.createSymbolicLink(at: linkedIn.appendingPathComponent(".commandos"), withDestinationURL: ignored)

    for linkedProject in [linkedOut, linkedIn] {
      XCTAssertEqual(referenceError(project: linkedProject), .folderRedirected, linkedProject.lastPathComponent)
      XCTAssertThrowsError(try reader.playbookFile(id: "security", project: linkedProject)) { error in
        XCTAssertEqual(error as? PlaybookFolderError, .folderRedirected)
      }
    }
  }

  // MARK: PLAYBOOK.md itself

  func testThePlaybookFileIsReadTheSameSafeWay() throws {
    XCTAssertEqual(try reader.playbookFile(id: "security", project: project), Data("---\nrole: A\nschedule: manual\n---\nJob.\n".utf8))

    try FileManager.default.removeItem(at: folder.appendingPathComponent("PLAYBOOK.md"))
    try write("secret.md", "token", in: root)
    try FileManager.default.createSymbolicLink(
      at: folder.appendingPathComponent("PLAYBOOK.md"), withDestinationURL: root.appendingPathComponent("secret.md"))
    XCTAssertThrowsError(try reader.playbookFile(id: "security", project: project)) { error in
      XCTAssertEqual(error as? PlaybookFolderError, .link("PLAYBOOK.md"))
    }
  }

  func testAMissingPlaybookFileSaysSo() throws {
    try FileManager.default.removeItem(at: folder.appendingPathComponent("PLAYBOOK.md"))

    XCTAssertThrowsError(try reader.playbookFile(id: "security", project: project)) { error in
      XCTAssertEqual(error as? PlaybookFolderError, .missingPlaybookFile)
    }
  }

  func testEveryErrorReadsAsAPlainReason() {
    XCTAssertEqual(
      PlaybookFolderError.link("gh.md").description, "gh.md is a link. Reference files must be regular files.")
    XCTAssertEqual(
      PlaybookFolderError.tooLarge("reference files").description, "The reference files are larger than 256 KB in total.")
  }
}
