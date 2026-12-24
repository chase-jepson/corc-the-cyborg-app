import Foundation
import XCTest

@testable import OrchestrationCore

/// Whose the file is, by its bytes (CX2, the lane's D2, updating A7; owner ruling G2). The shapes after a launch and after
/// `/model` are the ones Codex 0.164.0 wrote, measured (CX1's r10, r11; CX2's live rows).
final class CodexMessageToolsProfileTests: XCTestCase {
  private let stub = CodexMessageToolsProfile.contents
  /// What Codex 0.164.0 adds to a profile at each plain launch.
  private let bookkeeping = """

    [tui]
    screen_reader_detection_done = true

    [tui.model_availability_nux]
    "gpt-6.1-sol" = 1

    """
  /// What `/model` adds: top-level keys, ABOVE the comment header.
  private let modelChoice = "model = \"gpt-6.1-sol\"\nmodel_reasoning_effort = \"low\"\n"

  private func reading(_ text: String) -> CodexMessageToolsProfile.FileReading {
    CodexMessageToolsProfile.reading(ofFile: Data(text.utf8))
  }

  /// ⟲ The file exactly as Corc writes it is Corc's, with no line of the user's.
  func testTheFileCorcWritesIsOurs() {
    XCTAssertEqual(reading(stub), .ours(userLines: []))
    XCTAssertTrue(stub.contains("command = \"/usr/bin/false\""), "A8: the stub carries a command")
    XCTAssertTrue(stub.contains("enabled = false"))
  }

  /// The bytes Codex 0.164.0 left in Corc's exact file, verbatim from CX2's live rows (rows-cx2/r20, r21, on the test home).
  private static let measuredHeader = """
    # Corc the Cyborg wrote this file (corc-message-tools).
    # It keeps Corc's message tools and Codex's /recap working together in Codex sessions Corc starts.
    # Codex can save your /model, notice and folder trust choices here when you run it from Corc.
    # To undo this, use Settings > Automation > Remove Corc's Codex File in Corc.
    [mcp_servers.commandos]
    command = "/usr/bin/false"
    enabled = false

    [tui]
    screen_reader_detection_done = true

    [tui.model_availability_nux]
    "gpt-6.1-sol" = 2

    """

  /// ⟲ Two plain launches, then a trust answer, then `/model`, measured: the first is Corc's with nothing of the user's;
  /// the others are Corc's with the user's lines, and Remove would refuse them.
  func testTheBytesCodexLeftOnALiveRunReadAsTheyShould() {
    XCTAssertEqual(reading(Self.measuredHeader), .ours(userLines: []))
    XCTAssertEqual(
      reading(Self.measuredHeader + "\n[projects.\"/private/tmp/corc-cx2/cx2/fresh-1793607515\"]\ntrust_level = \"trusted\"\n"),
      .ours(userLines: ["[projects.\"/private/tmp/corc-cx2/cx2/fresh-1793607515\"]", "trust_level = \"trusted\""]))
    XCTAssertEqual(
      reading("model = \"gpt-6.1-sol\"\nmodel_reasoning_effort = \"low\"\n" + Self.measuredHeader),
      .ours(userLines: ["model = \"gpt-6.1-sol\"", "model_reasoning_effort = \"low\""]))
  }

  /// ⟲ Mutant "an allowlisted bookkeeping key treated as the user's": Remove would always refuse, because Codex adds
  /// these on every launch.
  func testCodexsBookkeepingIsNotTheUsers() {
    XCTAssertEqual(reading(stub + bookkeeping), .ours(userLines: []))
    XCTAssertEqual(reading(stub + "\n[tui]\nscreen_reader_detection_done = true\n"), .ours(userLines: []))
    XCTAssertEqual(reading(stub + "\n[tui.model_availability_nux]\n\"gpt-6.1-sol\" = 1\ngpt-6-sol = 25\n"), .ours(userLines: []))
    XCTAssertEqual(reading(stub + "\n[tui]\n"), .ours(userLines: []), "an empty [tui] holds nothing of the user's")
  }

  /// ⟲ Mutant "an unknown key treated as bookkeeping" (data loss): whatever isn't on the exact list is the user's, a
  /// future key too, and comes back in file order.
  func testEveryOtherKeyIsTheUsers() {
    for line in ["theme = \"dark\"", "pet = \"cat\"", "status_line = [\"a\"]", "future_key = 1"] {
      XCTAssertEqual(reading(stub + "\n[tui]\nscreen_reader_detection_done = true\n\(line)\n"), .ours(userLines: [line]), line)
    }
    XCTAssertEqual(
      reading(stub + "\n[tui.model_availability_nux.deeper]\nx = 1\n"),
      .ours(userLines: ["[tui.model_availability_nux.deeper]", "x = 1"]))
    XCTAssertEqual(reading(stub + "\n[tui.keymap.global]\nquit = \"q\"\n"), .ours(userLines: ["[tui.keymap.global]", "quit = \"q\""]))
    XCTAssertEqual(reading("tui_later = 1\n" + stub), .ours(userLines: ["tui_later = 1"]))
    XCTAssertEqual(reading(stub + "\n[[tui]]\n"), .ours(userLines: ["[[tui]]"]))
    XCTAssertEqual(reading(stub + "\n[future_table]\n"), .ours(userLines: ["[future_table]"]), "a header alone counts")
  }

  /// ⟲ Mutants "any value counts", "a comment after it counts" (review-cx2 item 2, data loss): a line is Codex's only with
  /// Codex's own value and nothing after it. `tui/src/screen_reader.rs:95` writes `true`, `core/src/config/edit.rs:182-200`
  /// model slugs mapped to integers. Each shape here is what Remove must refuse, never delete.
  func testBookkeepingNeedsCodexsExactShape() {
    let underTui = [
      "screen_reader_detection_done = true # keep me", "screen_reader_detection_done = \"my note\"",
      "screen_reader_detection_done = false", "screen_reader_detection_done=true",
    ]
    for line in underTui {
      XCTAssertEqual(reading(stub + "\n[tui]\n\(line)\n"), .ours(userLines: [line]), line)
    }
    let underNux = [
      "my_setting = \"value\"", "mysetting = 5", "x = { token = \"abc\" }", "\"gpt-6.1-sol\" = 1 # note",
      "\"gpt-6.1-sol\" = \"one\"", "\"gpt-6.1-sol\" = -1", "\"gpt-6.1-sol\" = 1.5", "\"gpt-6.1-sol\" = 01",
      "\"gpt-6.1-sol\" = 4294967296", "\"gpt-6.1-sol\" = true", "My-Model = 1", "\"my note\" = 1", "a.b-c = 1",
    ]
    for line in underNux {
      XCTAssertEqual(reading(stub + "\n[tui.model_availability_nux]\n\(line)\n"), .ours(userLines: [line]), line)
    }
    XCTAssertEqual(reading(stub + "\ntui_key = 1\n[tui]\n"), .notOurs, "below the stub it is the stub's")
    XCTAssertEqual(reading("tui.screen_reader_detection_done = true\n" + stub), .ours(userLines: ["tui.screen_reader_detection_done = true"]))
    let multiLine = [
      ("essay = \"\"\"\nmy essay\nmore of it\n\"\"\"", "essay = \"\"\""),
      ("list = [\n  \"a\",\n  \"b\",\n]", "list = ["),
      ("\"gpt-6-sol\" = [\n  1,\n]", "\"gpt-6-sol\" = ["),
    ]
    for (text, first) in multiLine {
      XCTAssertEqual(reading(stub + "\n[tui.model_availability_nux]\n\(text)\n"), .ours(userLines: [first]), text)
    }
  }

  /// ⟲ Mutant "a comment on a header counts": a bookkeeping header with a comment is the user's line, and Corc's stub
  /// header with a comment makes the file not Corc's. Both refuse.
  func testAHeaderWithACommentIsTheUsers() {
    XCTAssertEqual(reading(stub + "\n[tui] # my note\n"), .ours(userLines: ["[tui] # my note"]))
    XCTAssertEqual(
      reading(stub + "\n[tui.model_availability_nux] # my note\n"), .ours(userLines: ["[tui.model_availability_nux] # my note"]))
    XCTAssertEqual(reading(stub + "\n[ tui ]\n"), .ours(userLines: ["[ tui ]"]))
    XCTAssertEqual(
      reading(stub.replacingOccurrences(of: "[mcp_servers.commandos]", with: "[mcp_servers.commandos] # my note")), .notOurs)
  }

  /// ⟲ Codex adds `animations = false` beside the detection key when it detects a screen reader (`screen_reader.rs:91-94`).
  /// It isn't on the list: Remove refuses and shows it, the safe way to be wrong.
  func testAKeyCodexAddsThatIsntOnTheListIsTheUsers() {
    XCTAssertEqual(
      reading(stub + "\n[tui]\nanimations = false\nscreen_reader_detection_done = true\n"),
      .ours(userLines: ["animations = false"]))
  }

  /// ⟲ `/model`'s keys land above the header (measured): the file stays Corc's, and they are the user's. The marker can
  /// sit anywhere, so it can't be "the first line".
  func testChoicesAboveTheHeaderKeepTheFileOursAndAreTheUsers() {
    XCTAssertEqual(
      reading(modelChoice + stub + bookkeeping),
      .ours(userLines: ["model = \"gpt-6.1-sol\"", "model_reasoning_effort = \"low\""]))
  }

  /// ⟲ D3: a trust answer and a notice choice are the user's: Remove refuses rather than silently losing them.
  func testTrustAnswersAndNoticeChoicesAreTheUsers() {
    let trust = "\n[projects.\"/private/tmp/some repo\"]\ntrust_level = \"trusted\"\n"
    XCTAssertEqual(
      reading(stub + trust + bookkeeping),
      .ours(userLines: ["[projects.\"/private/tmp/some repo\"]", "trust_level = \"trusted\""]))
    XCTAssertEqual(
      reading(stub + "\n[notice]\nhide_rate_limit_model_nudge = true\n"),
      .ours(userLines: ["[notice]", "hide_rate_limit_model_nudge = true"]))
  }

  /// ⟲ A comment Corc did not write counts as the user's: a note left there would go with the file.
  func testACommentCorcDidNotWriteIsTheUsers() {
    XCTAssertEqual(reading("# my note\n" + stub), .ours(userLines: ["# my note"]))
  }

  /// ⟲ Ownership needs both: the marker, and Corc's stub exactly. Anything else at the path is not Corc's, and every
  /// state but `ours` falls back to the `-c` form.
  func testAFileWithoutTheMarkerOrTheExactStubIsNotOurs() {
    let marker = CodexMessageToolsProfile.markerLine
    let table = "[mcp_servers.commandos]\n"
    XCTAssertEqual(reading(""), .notOurs)
    XCTAssertEqual(reading("model = \"x\"\n"), .notOurs)
    XCTAssertEqual(reading("[mcp_servers.commandos]\ncommand = \"/usr/bin/false\"\nenabled = false\n"), .notOurs, "no marker")
    XCTAssertEqual(reading(marker + "\n"), .notOurs, "no stub")
    XCTAssertEqual(reading(marker + "\n" + table + "enabled = false\n"), .notOurs, "no command: A8")
    XCTAssertEqual(reading(marker + "\n" + table + "command = \"/usr/bin/false\"\n"), .notOurs, "not off")
    XCTAssertEqual(reading(marker + "\n" + table + "command = \"/usr/bin/false\"\nenabled = true\n"), .notOurs)
    XCTAssertEqual(reading(marker + "\n" + table + "command = \"theirs\"\nenabled = false\n"), .notOurs)
    XCTAssertEqual(reading(marker + "\n" + table + "command = \"/usr/bin/false\"\nenabled = false # note\n"), .notOurs)
  }

  /// ⟲ A8: the user's own key on Corc's server (Codex would merge it into the pane's `-c` keys) makes the file not Corc's,
  /// wherever it hides.
  func testAnythingElseNamingOurServerIsNotOurs() {
    for extra in [
      "\n[mcp_servers.commandos.env]\nA = \"1\"\n",
      "\nmcp_servers.commandos.cwd = \"/x\"\n",
      "\n[profiles.fast.mcp_servers.commandos]\ncommand = \"theirs\"\n",
      "\n[other]\nx = { mcp_servers = { commandos = { command = \"theirs\" } } }\n",
    ] {
      XCTAssertEqual(reading(stub + extra), .notOurs, extra)
    }
    XCTAssertEqual(
      reading(stub.replacingOccurrences(of: "enabled = false\n", with: "enabled = false\nenv = { A = \"1\" }\n")), .notOurs)
    XCTAssertEqual(reading(stub + "\n[mcp_servers.commandos]\ncommand = \"/usr/bin/false\"\nenabled = false\n"), .notOurs, "twice")
    XCTAssertEqual(
      reading(stub.replacingOccurrences(of: "[mcp_servers.commandos]", with: "[[mcp_servers.commandos]]")), .notOurs)
  }

  /// ⟲ Another server of the user's is only a line of the user's.
  func testAnotherServerIsTheUsersLine() {
    XCTAssertEqual(
      reading(stub + "\n[mcp_servers.github]\ncommand = \"npx\"\n"),
      .ours(userLines: ["[mcp_servers.github]", "command = \"npx\""]))
  }

  /// ⟲ The marker in a string isn't the marker; a file this reader can't follow isn't Corc's (fail closed).
  func testWhatTheReaderCantFollowIsNotOurs() {
    let table = "[mcp_servers.commandos]\ncommand = \"/usr/bin/false\"\nenabled = false\n"
    XCTAssertEqual(reading("x = \"\"\"\n\(CodexMessageToolsProfile.markerLine)\n\"\"\"\n" + table), .notOurs)
    XCTAssertEqual(CodexMessageToolsProfile.reading(ofFile: Data([0xFF, 0xFE, 0x00])), .notOurs)
    XCTAssertEqual(reading(stub + "\n[broken\n"), .notOurs)
    XCTAssertEqual(reading(stub + "\nkey = \n"), .notOurs)
  }

  /// ⟲ A multi-line value of the user's is the user's and does not hide the stub.
  func testAMultiLineValueIsReadWhole() {
    XCTAssertEqual(
      reading(stub + "\n[extras]\nargs = [\n  \"a\",\n  \"b\",\n]\n"), .ours(userLines: ["[extras]", "args = ["]))
  }

  /// ⟲ D7, D4: a file decides by its bytes; only a missing one needs the record. Corc's data folder tells "never written"
  /// from "the user took it away", and a record it can't read can't tell them apart.
  func testTheStateTable() {
    let ours = CodexMessageToolsProfile.Disk.file(Data(stub.utf8))
    for record in [CodexMessageToolsProfile.Record.neverWritten, .written, .removed, .unreadable] {
      XCTAssertEqual(CodexMessageToolsProfile.state(disk: ours, record: record), .ours(userLines: []), "\(record)")
      XCTAssertEqual(CodexMessageToolsProfile.state(disk: .file(Data("x = 1\n".utf8)), record: record), .notOurs, "\(record)")
      XCTAssertEqual(CodexMessageToolsProfile.state(disk: .other, record: record), .notOurs, "\(record)")
      XCTAssertEqual(CodexMessageToolsProfile.state(disk: .unreadable("no"), record: record), .unwritable("no"), "\(record)")
    }
    XCTAssertEqual(CodexMessageToolsProfile.state(disk: .missing, record: .neverWritten), .notWritten)
    XCTAssertEqual(CodexMessageToolsProfile.state(disk: .missing, record: .written), .removedByUser)
    XCTAssertEqual(CodexMessageToolsProfile.state(disk: .missing, record: .removed), .removedByUser)
    guard case .unwritable = CodexMessageToolsProfile.state(disk: .missing, record: .unreadable) else {
      return XCTFail("a record Corc can't read must not read as never written")
    }
    guard case .unwritable(let forgot) = CodexMessageToolsProfile.state(disk: .missing, record: .forgotten) else {
      return XCTFail("a record that forgot must not read as never written")
    }
    XCTAssertTrue(forgot.contains("lost its older notes"), forgot)
    XCTAssertEqual(
      CodexMessageToolsProfile.state(disk: .file(Data(stub.utf8)), record: .forgotten), .ours(userLines: []))
    XCTAssertEqual(
      CodexMessageToolsProfile.state(disk: .missing, record: .unreadable, recordProblem: "at this path"), .unwritable("at this path"))
  }

  /// ⟲ Only `ours` passes `-p`.
  func testOnlyOursIsOurs() {
    XCTAssertTrue(CodexMessageToolsProfile.ours(userLines: []).isOurs)
    XCTAssertTrue(CodexMessageToolsProfile.ours(userLines: ["x = 1"]).isOurs)
    for state in [CodexMessageToolsProfile.notWritten, .notOurs, .removedByUser, .unwritable("no")] {
      XCTAssertFalse(state.isOurs, "\(state)")
    }
  }

  /// ⟲ The name passes Codex's rule for `-p` (`[A-Za-z0-9_-]+`, measured: `a.b` and `../x` exit 2).
  func testTheNameIsOneCodexTakes() {
    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
    XCTAssertTrue(CodexMessageToolsProfile.profileName.unicodeScalars.allSatisfy(allowed.contains))
    XCTAssertEqual(CodexMessageToolsProfile.fileName, "corc-message-tools.config.toml")
    XCTAssertEqual(
      CodexMessageToolsProfile.path(codexHome: "/private/tmp/h"), "/private/tmp/h/corc-message-tools.config.toml")
  }
}
