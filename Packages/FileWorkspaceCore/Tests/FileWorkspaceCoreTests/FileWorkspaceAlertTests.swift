import XCTest

@testable import FileWorkspaceCore

/// QA pass 5 B7: every file workspace error was titled "File Workspace Error", and a refused tree
/// operation read "The operation couldn’t be completed. (FileWorkspaceCore.FileMutationError error 1.)".
final class FileWorkspaceAlertTests: XCTestCase {
  private let notes = URL(fileURLWithPath: "/private/tmp/qa5/repo/notes.txt")

  func testEachAlertSaysWhatFailedAndWhy() {
    XCTAssertEqual(
      FileWorkspaceAlert.couldNotOpen(notes, reason: "It is gone."),
      FileWorkspaceAlert(title: "Couldn't open “notes.txt”", message: "It is gone."))
    XCTAssertEqual(FileWorkspaceAlert.couldNotSave(notes, reason: "No room.").title, "Couldn't save “notes.txt”")
    XCTAssertEqual(
      FileWorkspaceAlert.couldNotRead(folder: URL(fileURLWithPath: "/private/tmp/qa5"), reason: "No.").title,
      "Couldn't read “qa5”")
    XCTAssertEqual(FileWorkspaceAlert.couldNot(.rename, "a.txt", reason: "No.").title, "Couldn't rename “a.txt”")
    XCTAssertEqual(FileWorkspaceAlert.mergedWithConflicts.title, "Merged with conflicts")
  }

  func testNoAlertIsTitledFileWorkspaceError() {
    let alerts: [FileWorkspaceAlert] = [
      .couldNotOpen(notes, reason: ""), .couldNotSave(notes, reason: ""), .couldNotRead(folder: notes, reason: ""),
      .couldNot(.create, "a", reason: ""), .couldNot(.delete, "a", reason: ""), .couldNot(.move, "a", reason: ""),
      .mergedWithConflicts,
    ]
    XCTAssertFalse(alerts.contains { $0.title.contains("File Workspace") })
  }

  func testARefusedTreeOperationSaysWhyInPlainWords() {
    let folder = URL(fileURLWithPath: "/private/tmp/qa5/src", isDirectory: true)
    XCTAssertEqual(
      FileMutationError.destinationExists(folder.appendingPathComponent("a.txt")).localizedDescription,
      "“a.txt” already exists in “src”.")
    XCTAssertEqual(FileMutationError.sourceNotFound(notes).localizedDescription, "“notes.txt” is no longer there.")
    XCTAssertEqual(FileMutationError.destinationNotADirectory(notes).localizedDescription, "“notes.txt” is not a folder.")
    XCTAssertEqual(
      FileMutationError.invalidName("a/b").localizedDescription,
      "“a/b” can't be used as a name. A name can't be empty or hold “/”, and can't be “.” or “..”.")
  }
}
