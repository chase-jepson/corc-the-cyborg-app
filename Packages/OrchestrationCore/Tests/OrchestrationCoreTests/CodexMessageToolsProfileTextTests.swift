import XCTest

@testable import OrchestrationCore

/// Settings ▸ Automation's row for Corc's file: what shows when (CX2, D1, D4, G2). A pure value; the App only draws it.
final class CodexMessageToolsProfileTextTests: XCTestCase {
  private let home = "/private/tmp/h"

  private func row(
    _ state: CodexMessageToolsProfile, on: Bool = true, testHome: String? = nil, tools: CodexFileTools? = nil,
    setAside: [String] = []
  ) -> CodexFileRow? {
    CodexFileRow(
      state: state, codexHome: home, accountName: "Personal", codexWritesEnabled: on, testHome: testHome,
      tools: tools ?? (on ? .available : .automationOff), setAsideFiles: setAside)
  }

  /// ⟲ D1: with Codex automation off, only Corc's own file has a row: Settings looks as it does today for every other
  /// state. A Debug test-home run has them all, and automation on has them all.
  func testWithAutomationOffOnlyCorcsOwnFileHasARow() throws {
    for state in [CodexMessageToolsProfile.notWritten, .notOurs, .removedByUser, .unwritable("no")] {
      XCTAssertNil(row(state, on: false), "\(state)")
      XCTAssertNotNil(row(state, on: false, testHome: home), "\(state)")
      XCTAssertNotNil(row(state), "\(state)")
    }
    XCTAssertNotNil(row(.ours(userLines: []), on: false))
  }

  /// ⟲ The row left with automation off has its Remove, the way out needs no flag, and says nothing of tools no session
  /// has.
  func testCorcsFileWithAutomationOffShowsItsRemoveAndNoFalseWords() throws {
    let left = try XCTUnwrap(row(.ours(userLines: []), on: false))
    XCTAssertTrue(left.showsRemove)
    XCTAssertFalse(left.showsAdd)
    XCTAssertTrue(left.status.contains(home + "/corc-message-tools.config.toml"))
    XCTAssertTrue(left.status.contains("while Codex typing is off"), left.status)
    XCTAssertFalse(left.status.contains("message tools"), left.status)
    for state in [CodexMessageToolsProfile.notOurs, .removedByUser, .unwritable("no")] {
      let status = try XCTUnwrap(row(state, on: false, testHome: home)).status
      XCTAssertFalse(status.contains("message tools"), status)
    }
  }

  /// ⟲ Mutant "the words ignore B11" (review-cx2 item 4): with no file in use and a launch that gets no tools, the row
  /// never says it gets them. `enabled = true`, the marker gone or a comment on a stub line each read `.defined`, over a
  /// fake home's real files.
  func testTheWordsFollowWhatB11Says() throws {
    let folder = "/private/tmp/corc-cx2-words-\(UUID().uuidString)"
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(atPath: folder) }
    let file = CodexMessageToolsProfile.path(codexHome: folder)
    let base = CodexMessageToolsProfile.contents
    let shapes = [
      base.replacingOccurrences(of: "enabled = false", with: "enabled = true"),
      base.replacingOccurrences(of: CodexMessageToolsProfile.markerLine + "\n", with: ""),
      base.replacingOccurrences(of: "enabled = false", with: "enabled = false # my note"),
    ]
    for text in shapes {
      try Data(text.utf8).write(to: URL(fileURLWithPath: file))
      let finding = CodexMCPServerCheck.accountCheck(
        serverName: "commandos", codexHome: folder,
        read: { $0.hasPrefix(folder + "/") ? CodexMCPServerCheck.readFile($0) : .missing }, hasManagedPreferences: { false },
        isPresent: { _ in false }, listFolders: { _ in .missing })
      XCTAssertEqual(finding, .defined(path: file), text)
      let tools = CodexFileTools.of(codexWritesEnabled: true, messagesEnabled: true, writeGateAllows: true) { UserServerCheck(finding) }
      XCTAssertEqual(tools, .userServer(.defined))
      let state = CodexMessageToolsProfile.state(disk: .file(Data(text.utf8)), record: .written)
      XCTAssertEqual(state, .notOurs)
      let status = try XCTUnwrap(row(state, tools: tools)).status
      XCTAssertFalse(status.contains("still get"), status)
      XCTAssertTrue(status.contains("get no message tools"), status)
    }
  }

  /// ⟲ A launch that gets no tools for another reason: each state says nothing false of them.
  func testTheWordsForEveryToolsAnswer() throws {
    let ours = CodexMessageToolsProfile.ours(userLines: [])
    XCTAssertTrue(try XCTUnwrap(row(ours)).status.contains("have the message tools"))
    let off: [(CodexFileTools, String)] = [
      (.automationOff, "while Codex typing is off"), (.messagesOff, "while Messages between agents is off"),
      (.versionPaused, "can't type into this Codex version"), (.userServer(.defined), "your Codex setup has a server named commandos"),
      (.userServer(.unchecked), "couldn't check your Codex setup"),
    ]
    for (tools, words) in off {
      let status = try XCTUnwrap(row(ours, tools: tools)).status
      XCTAssertTrue(status.contains(words), status)
      XCTAssertFalse(status.contains("have the message tools"), status)
      XCTAssertFalse(status.contains("still get"), status)
      for state in [CodexMessageToolsProfile.notOurs, .removedByUser, .unwritable("no")] {
        let other = try XCTUnwrap(row(state, tools: tools)).status
        XCTAssertFalse(other.contains("still get"), other)
        XCTAssertFalse(other.contains("/recap"), other)
      }
    }
    XCTAssertTrue(try XCTUnwrap(row(.notWritten, tools: .messagesOff)).status.contains("only for a Codex session with the message tools"))
  }

  /// ⟲ The tools' answer follows the launch's own order, and B11 is read only when it can change it.
  func testTheToolsAnswer() {
    var reads = 0
    let found = { () -> UserServerCheck in
      reads += 1
      return .defined
    }
    XCTAssertEqual(CodexFileTools.of(codexWritesEnabled: false, messagesEnabled: true, writeGateAllows: true, serverCheck: found), .automationOff)
    XCTAssertEqual(CodexFileTools.of(codexWritesEnabled: true, messagesEnabled: false, writeGateAllows: true, serverCheck: found), .messagesOff)
    XCTAssertEqual(CodexFileTools.of(codexWritesEnabled: true, messagesEnabled: true, writeGateAllows: false, serverCheck: found), .versionPaused)
    XCTAssertEqual(reads, 0)
    XCTAssertEqual(CodexFileTools.of(codexWritesEnabled: true, messagesEnabled: true, writeGateAllows: true, serverCheck: found), .userServer(.defined))
    XCTAssertEqual(CodexFileTools.of(codexWritesEnabled: true, messagesEnabled: true, writeGateAllows: true) { .unchecked }, .userServer(.unchecked))
    XCTAssertEqual(CodexFileTools.of(codexWritesEnabled: true, messagesEnabled: true, writeGateAllows: true) { .none }, .available)
  }

  /// ⟲ A set-aside file with the user's lines shows, with automation off too.
  func testASetAsideFileAlwaysShows() throws {
    let aside = "/private/tmp/h/.corc-message-tools-aside-x.tmp"
    let shown = try XCTUnwrap(row(.notWritten, on: false, setAside: [aside]))
    XCTAssertEqual(shown.setAsideNotes.count, 1)
    XCTAssertTrue(shown.setAsideNotes[0].contains(aside))
  }

  /// ⟲ Mutant "the Add click's error dropped" (review-cx2 item 3): a click that wrote nothing says why.
  func testAnAddThatWroteNothingSaysWhy() throws {
    XCTAssertNil(CodexMessageToolsProfileText.note(forAdd: .ours(userLines: [])))
    XCTAssertTrue(try XCTUnwrap(CodexMessageToolsProfileText.note(forAdd: .unwritable("Permission denied."))).contains("Permission denied."))
    XCTAssertNotNil(CodexMessageToolsProfileText.note(forAdd: .notOurs))
    XCTAssertNotNil(CodexMessageToolsProfileText.note(forAdd: .removedByUser))
    XCTAssertNotNil(CodexMessageToolsProfileText.note(forAdd: .notWritten))
  }

  /// ⟲ D4, CX1: with automation on, each state but `ours` says what the user loses, the title too.
  func testEveryOtherStateSaysWhatFailsInThosePanes() throws {
    for state in [CodexMessageToolsProfile.notOurs, .removedByUser, .unwritable("Permission denied.")] {
      let status = try XCTUnwrap(row(state)).status
      XCTAssertTrue(status.contains("/recap and conversation titles fail"), status)
      XCTAssertTrue(status.contains("still get Corc's message tools"), status)
    }
    XCTAssertTrue(try XCTUnwrap(row(.unwritable("Permission denied."))).status.contains("Permission denied."))
    XCTAssertTrue(try XCTUnwrap(row(.removedByUser)).status.contains("won't write it again"))
    XCTAssertTrue(try XCTUnwrap(row(.ours(userLines: []))).status.contains("/recap and conversation titles work"))
  }

  /// ⟲ Add the File Again shows for a file that is gone, and in a Debug test-home run with automation off. Never over a
  /// file that is there.
  func testAddShowsOnlyWhereItCanHelp() throws {
    XCTAssertTrue(try XCTUnwrap(row(.removedByUser)).showsAdd)
    XCTAssertTrue(try XCTUnwrap(row(.unwritable("x"))).showsAdd)
    XCTAssertTrue(try XCTUnwrap(row(.removedByUser, on: false, testHome: home)).showsAdd)
    XCTAssertTrue(try XCTUnwrap(row(.notWritten, on: false, testHome: home)).showsAdd)
    XCTAssertFalse(try XCTUnwrap(row(.notWritten)).showsAdd, "the next launch writes it")
    for state in [CodexMessageToolsProfile.ours(userLines: []), .notOurs] {
      XCTAssertFalse(try XCTUnwrap(row(state)).showsAdd, "\(state)")
    }
  }

  /// ⟲ Remove shows only for Corc's file, and G2's lines come with it.
  func testRemoveShowsOnlyForOursWithTheUsersLines() throws {
    let lines = ["model = \"gpt-6.1-sol\""]
    let ours = try XCTUnwrap(row(.ours(userLines: lines)))
    XCTAssertTrue(ours.showsRemove)
    XCTAssertEqual(ours.userLines, lines)
    XCTAssertTrue(ours.status.hasSuffix("It also holds lines Corc did not write:"), ours.status)
    for state in [CodexMessageToolsProfile.notWritten, .notOurs, .removedByUser, .unwritable("x")] {
      XCTAssertFalse(try XCTUnwrap(row(state)).showsRemove, "\(state)")
    }
  }

  /// ⟲ G2's words: the footer says what Codex saves here, and what a plain codex does (D3).
  func testTheFooterSaysWhatCodexSavesThere() {
    let footer = CodexMessageToolsProfileText.footer
    for words in ["/model", "notice", "folders you trust", "not in your config.toml", "ask again", "Remove won't delete"] {
      XCTAssertTrue(footer.contains(words), words)
    }
  }

  /// ⟲ Each outcome of a click that changed nothing has words; the one that worked leaves it to the status line.
  func testTheRemovalNotes() throws {
    XCTAssertNil(CodexMessageToolsProfileText.note(for: .removed))
    XCTAssertTrue(try XCTUnwrap(CodexMessageToolsProfileText.note(for: .refused(userLines: ["x"]))).contains("lines above"))
    XCTAssertNotNil(CodexMessageToolsProfileText.note(for: .notOurs))
    XCTAssertNotNil(CodexMessageToolsProfileText.note(for: .nothingThere))
    XCTAssertTrue(try XCTUnwrap(CodexMessageToolsProfileText.note(for: .removedAndNewFileAppeared)).contains("new file"))
    XCTAssertTrue(
      try XCTUnwrap(CodexMessageToolsProfileText.note(for: .setAside(path: "/private/tmp/h/aside", userLines: ["x = 1"]))).contains("/private/tmp/h/aside"))
    let noLines = try XCTUnwrap(CodexMessageToolsProfileText.note(for: .setAside(path: "/private/tmp/h/aside", userLines: [])))
    XCTAssertTrue(noLines.contains("/private/tmp/h/aside"), noLines)
    XCTAssertFalse(noLines.contains("held lines"), "no lines: it says none")
    XCTAssertTrue(try XCTUnwrap(CodexMessageToolsProfileText.note(for: .failed("why"))).contains("why"))
  }
}
