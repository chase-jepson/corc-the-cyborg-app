import XCTest
@testable import WorktreeCore

final class CommitDraftsTests: XCTestCase {
  private let base = "/private/tmp/commitdrafts-\(UUID().uuidString)"

  func testADraftSurvivesSwitchingToAnotherFolderAndBack() {
    var drafts = CommitDrafts()
    let yours = CommitDrafts.key(projectID: base + "/repo", directory: base + "/repo")
    let copy = CommitDrafts.key(projectID: base + "/repo", directory: base + "/repo.worktrees/fix")
    drafts.setDraft("fix: login", for: yours)
    XCTAssertEqual(drafts.draft(for: copy), "")
    drafts.setDraft("wip copy", for: copy)
    XCTAssertEqual(drafts.draft(for: yours), "fix: login")
    XCTAssertEqual(drafts.draft(for: copy), "wip copy")
  }

  func testTheSameFolderThroughTheTmpSymlinkSharesADraft() {
    var drafts = CommitDrafts()
    drafts.setDraft("msg", for: CommitDrafts.key(projectID: "p", directory: base + "/repo"))
    let tmpForm = base.replacingOccurrences(of: "/private/tmp", with: "/tmp") + "/repo"
    XCTAssertEqual(drafts.draft(for: CommitDrafts.key(projectID: "p", directory: tmpForm)), "msg")
  }

  func testDraftsAreKeptPerProject() {
    var drafts = CommitDrafts()
    drafts.setDraft("a", for: CommitDrafts.key(projectID: "one", directory: base + "/repo"))
    XCTAssertEqual(drafts.draft(for: CommitDrafts.key(projectID: "two", directory: base + "/repo")), "")
  }

  func testAnEmptyMessageForgetsTheDraft() {
    var drafts = CommitDrafts()
    let key = CommitDrafts.key(projectID: "p", directory: base + "/repo")
    drafts.setDraft("msg", for: key)
    drafts.setDraft("", for: key)
    XCTAssertEqual(drafts.draft(for: key), "")
  }
}
