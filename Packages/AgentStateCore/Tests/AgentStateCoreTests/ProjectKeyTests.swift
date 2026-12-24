import CryptoKit
import Foundation
import XCTest

@testable import AgentStateCore

/// §3.7, A25: `messages/<project-key>` — one key per project, from the project root.
final class ProjectKeyTests: XCTestCase {
  private var scratch: Scratch!

  override func setUpWithError() throws {
    scratch = try Scratch()
  }

  override func tearDown() {
    scratch?.remove()
    super.tearDown()
  }

  /// ⟲ The key is the first 16 hex of SHA-256 of the canonical project path.
  func testKeyIsTheFirst16HexOfSHA256OfTheProjectPath() throws {
    let project = scratch.folder("project")
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    let digest = SHA256.hash(data: Data(project.path.utf8)).map { String(format: "%02x", $0) }.joined()
    XCTAssertEqual(ProjectKey(projectRoot: project).rawValue, String(digest.prefix(16)))
  }

  /// ⟲ One project, one key, however its path is spelled: a trailing slash, `.` and `..`, a link to it,
  /// `/tmp` for `/private/tmp`. Two projects, two keys.
  func testOneProjectHasOneKeyAcrossSpellings() throws {
    let project = scratch.folder("project")
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    let link = scratch.folder("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: project)
    let key = ProjectKey(projectRoot: project)
    let spellings = [
      project.path + "/", scratch.url.path + "/./project", scratch.url.path + "/other/../project", link.path,
      "/tmp/" + scratch.url.lastPathComponent + "/project",
    ]
    for spelling in spellings {
      XCTAssertEqual(ProjectKey(projectRoot: URL(fileURLWithPath: spelling)), key, spelling)
    }
    XCTAssertNotEqual(ProjectKey(projectRoot: scratch.folder("another")), key)
  }

  /// ⟲ A `..` after a link goes up from where the link points, as the system resolves it — not from
  /// the folder the link sits in.
  func testDotDotAfterALinkFollowsTheLink() throws {
    let manager = FileManager.default
    try manager.createDirectory(at: scratch.folder("a/proj"), withIntermediateDirectories: true)
    try manager.createDirectory(at: scratch.folder("y/z"), withIntermediateDirectories: true)
    try manager.createDirectory(at: scratch.folder("y/proj"), withIntermediateDirectories: true)
    try manager.createSymbolicLink(at: scratch.folder("a/link"), withDestinationURL: scratch.folder("y/z"))
    let spelled = URL(fileURLWithPath: scratch.url.path + "/a/link/../proj")
    XCTAssertEqual(CanonicalPath.of(spelled), scratch.url.path + "/y/proj")
    XCTAssertEqual(ProjectKey(projectRoot: spelled), ProjectKey(projectRoot: scratch.folder("y/proj")))
  }

  /// ⟲ The `/System/Volumes/Data` firmlink spelling of a project folder is the same project: one key.
  func testTheDataVolumeSpellingIsTheSameProject() throws {
    let project = scratch.folder("project")
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    let firmlink = URL(fileURLWithPath: "/System/Volumes/Data" + project.path, isDirectory: true)
    XCTAssertTrue(FileManager.default.fileExists(atPath: firmlink.path), firmlink.path)
    XCTAssertEqual(ProjectKey(projectRoot: firmlink), ProjectKey(projectRoot: project))
  }

  func testRawValuesReadBackOnlyAsSixteenLowercaseHex() throws {
    let key = ProjectKey(projectRoot: scratch.folder("project"))
    XCTAssertEqual(ProjectKey(rawValue: key.rawValue), key)
    XCTAssertNotNil(ProjectKey(rawValue: "abcdef0123456789"))
    XCTAssertNil(ProjectKey(rawValue: "ABCDEF0123456789"))
    XCTAssertNil(ProjectKey(rawValue: "../../etc"))
    XCTAssertNil(ProjectKey(rawValue: String(key.rawValue.dropLast())))
    XCTAssertEqual(try JSONDecoder().decode(ProjectKey.self, from: try JSONEncoder().encode(key)), key)
  }
}
