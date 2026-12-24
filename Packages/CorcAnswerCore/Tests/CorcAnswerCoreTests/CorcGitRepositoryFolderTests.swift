import XCTest

@testable import CorcAnswerCore

final class CorcGitRepositoryFolderTests: XCTestCase {
  private func scratch() throws -> URL {
    let url = URL(fileURLWithPath: "/private/tmp/corc-u3-git-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: url) }
    return url
  }

  func testAGitFolderAboveTheDataFolderIsNamed() throws {
    let repo = try scratch()
    try FileManager.default.createDirectory(at: repo.appendingPathComponent(".git"), withIntermediateDirectories: false)
    let data = repo.appendingPathComponent("data/inner")
    try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
    XCTAssertEqual(CorcWorkFolder.gitRepositoryFolder(dataFolder: data), CorcWorkFolder.realPath(repo.path))
  }

  func testNoGitFolderGivesNil() throws {
    let plain = try scratch()
    XCTAssertNil(CorcWorkFolder.gitRepositoryFolder(dataFolder: plain))
  }

  func testAMissingDataFolderGivesNil() {
    XCTAssertNil(CorcWorkFolder.gitRepositoryFolder(dataFolder: URL(fileURLWithPath: "/private/tmp/corc-u3-none-\(UUID().uuidString)")))
  }
}
