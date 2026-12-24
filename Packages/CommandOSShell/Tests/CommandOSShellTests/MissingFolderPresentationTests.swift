import XCTest

@testable import CommandOSShell

final class MissingFolderPresentationTests: XCTestCase {
  /// A folder that goes missing while its workspace has unsaved tabs keeps the workspace mounted.
  func testAMissingFolderKeepsAWorkspaceWithUnsavedEditsMounted() {
    XCTAssertEqual(MissingFolderPresentation.decide(isMissing: false, hasUnsavedEdits: true), .workspace)
    XCTAssertEqual(MissingFolderPresentation.decide(isMissing: true, hasUnsavedEdits: true), .workspaceWithMissingBanner)
    XCTAssertEqual(MissingFolderPresentation.decide(isMissing: true, hasUnsavedEdits: false), .missingFolderView)
  }

  /// ⟲ QA pass 5 B6: an open project's folder renamed kept New Shell and New Agent on offer.
  func testNewSessionsAreOfferedOnlyWhileTheFolderIsThere() {
    XCTAssertTrue(MissingFolderPresentation.workspace.offersNewSessions)
    XCTAssertFalse(MissingFolderPresentation.workspaceWithMissingBanner.offersNewSessions)
    XCTAssertFalse(MissingFolderPresentation.missingFolderView.offersNewSessions)
  }
}
