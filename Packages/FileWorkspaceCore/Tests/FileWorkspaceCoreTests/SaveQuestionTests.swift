import XCTest

@testable import FileWorkspaceCore

/// What a save does about its file's state (owner rulings R7 and R9, 2026-10-02), and the alert text and
/// buttons for each question. The states come from real files in `EditorSaveAskFirstTests`.
final class SaveQuestionTests: XCTestCase {
  private let url = URL(fileURLWithPath: "/private/tmp/p/notes.md")

  private func present(
    locked: Bool = false, writable: Bool = true, readable: Bool = true, folderWritable: Bool = true
  ) -> SaveTargetState {
    .present(
      SaveTargetState.Access(
        isLocked: locked, isWritable: writable, isReadable: readable, isFolderWritable: folderWritable))
  }

  // MARK: - Verdict

  func testAWritableFileIsWrittenWithoutAsking() {
    XCTAssertEqual(present().verdict(for: url, overwritingReadOnly: false), .write)
  }

  func testAReadOnlyFileIsAskedAboutUntilTheUserChoosesOverwrite() {
    XCTAssertEqual(present(writable: false).verdict(for: url, overwritingReadOnly: false), .ask(.readOnly))
    XCTAssertEqual(present(writable: false).verdict(for: url, overwritingReadOnly: true), .write)
  }

  /// Asking would only lead to an error: the save goes on and reports it.
  func testAReadOnlyFileTheSaveCouldNotReplaceAnywayIsNotAskedAbout() {
    XCTAssertEqual(present(writable: false, folderWritable: false).verdict(for: url, overwritingReadOnly: false), .write)
    XCTAssertEqual(present(writable: false, readable: false).verdict(for: url, overwritingReadOnly: false), .write)
  }

  func testALockedFileIsRefusedEvenAfterOverwrite() {
    XCTAssertEqual(present(locked: true).verdict(for: url, overwritingReadOnly: false), .refuse(.locked(url)))
    XCTAssertEqual(
      present(locked: true, writable: false).verdict(for: url, overwritingReadOnly: true), .refuse(.locked(url)))
  }

  func testAMissingFileIsAskedAboutWhetherOrNotItsFolderIsThere() {
    XCTAssertEqual(
      SaveTargetState.missing(isFolderThere: true).verdict(for: url, overwritingReadOnly: true),
      .ask(.missing(isFolderThere: true)))
    XCTAssertEqual(
      SaveTargetState.missing(isFolderThere: false).verdict(for: url, overwritingReadOnly: false),
      .ask(.missing(isFolderThere: false)))
  }

  func testAnUnclearStateLetsTheSaveReportItsOwnError() {
    XCTAssertEqual(SaveTargetState.unclear.verdict(for: url, overwritingReadOnly: false), .write)
  }

  // MARK: - Alert text and buttons

  func testTheTitlesNameTheFile() {
    XCTAssertEqual(SaveQuestion.readOnly.title(for: url), "“notes.md” is read-only.")
    XCTAssertEqual(
      SaveQuestion.missing(isFolderThere: true).title(for: url), "“notes.md” is no longer in its folder.")
    XCTAssertEqual(
      SaveQuestion.missing(isFolderThere: false).title(for: url), "“notes.md” is no longer in its folder.")
  }

  func testTheMissingMessageSaysWhatSaveHereAgainDoes() {
    XCTAssertTrue(SaveQuestion.missing(isFolderThere: true).message.contains("saves it as a new file in the same place"))
    XCTAssertTrue(SaveQuestion.missing(isFolderThere: true).message.contains("Finder tags are not kept"))
    XCTAssertTrue(SaveQuestion.missing(isFolderThere: false).message.contains("Its folder is gone too"))
  }

  func testReadOnlyAsksOverwriteOrCancel() {
    for question in [SaveQuestion.readOnly, .replacingReadOnly] {
      let buttons = question.promptButtons

      XCTAssertEqual(buttons.map(\.title), ["Overwrite", "Cancel"])
      XCTAssertEqual(buttons.map(\.key), [.returnKey, .escape])
      XCTAssertEqual((0..<2).map(question.answer(forButtonAt:)), [.overwrite, .cancel])
    }
  }

  /// ⌘S saves the user's changes over the file; Save As replaces the WHOLE chosen file with the tab's
  /// text (review-saveas). Same title, own message each.
  func testTheReadOnlyMessagesSayWhatOverwriteDoes() {
    XCTAssertEqual(
      SaveQuestion.readOnly.message, "Overwrite saves your changes to it anyway. The file keeps its permission mode.")
    XCTAssertEqual(
      SaveQuestion.replacingReadOnly.message,
      "Overwrite replaces it with this tab’s text. The file keeps its permission mode.")
    XCTAssertEqual(SaveQuestion.replacingReadOnly.title(for: url), "“notes.md” is read-only.")
  }

  func testMissingAsksSaveHereAgainSaveAsOrCancel() {
    let question = SaveQuestion.missing(isFolderThere: false)

    XCTAssertEqual(question.promptButtons.map(\.title), ["Save Here Again", "Save As…", "Cancel"])
    XCTAssertEqual(question.promptButtons.map(\.key), [.returnKey, nil, .escape])
    XCTAssertEqual((0..<3).map(question.answer(forButtonAt:)), [.saveHereAgain, .saveAs, .cancel])
  }

  /// An alert ended some other way writes nothing.
  func testAnyOtherButtonIsCancel() {
    XCTAssertEqual(SaveQuestion.readOnly.answer(forButtonAt: 2), .cancel)
    XCTAssertEqual(SaveQuestion.missing(isFolderThere: true).answer(forButtonAt: -1), .cancel)
  }

  /// The Save As panel says why it opened when Save Here Again could not put the file back.
  func testTheSaveAsPanelSaysWhySaveHereAgainCouldNot() {
    XCTAssertEqual(
      SaveElsewhereReason.folderGone.panelMessage(for: url),
      "The folder that held “notes.md” is gone. Choose where to save it.")
    XCTAssertEqual(
      SaveElsewhereReason.outsideProject.panelMessage(for: url),
      "“notes.md” would be saved outside the project, so Corc won’t put it back there. Choose where to save it.")
  }

  func testTheRefusalsReadAsPlainText() {
    XCTAssertEqual(
      SaveRefusal.locked(url).localizedDescription,
      "“notes.md” is locked. Unlock it in the Finder (File ▸ Get Info), then save again.")
    XCTAssertEqual(
      SaveRefusal.openInAnotherTab(url).localizedDescription,
      "“notes.md” is open in another tab. Close that tab, or choose another name.")
  }
}
