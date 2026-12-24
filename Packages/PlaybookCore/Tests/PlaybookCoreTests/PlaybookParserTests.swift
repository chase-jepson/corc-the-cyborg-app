import PlaybookCore
import SessionAllocation
import XCTest

/// Plan §3.2, PB1 issues 1–2: a strict parser. An unknown key, a duplicate key, a bad value or a
/// missing required key makes the playbook Invalid, with the line number — a typo in a schedule line
/// must not silently change when spend happens.
final class PlaybookParserTests: XCTestCase {
  private let full = """
    ---
    name: Scale review
    role: Senior system-design architect
    target: Packages/, App/
    schedule: weekly mon 08:00
    provider: claude
    account: personal
    model: opus
    time-limit: 45m
    ---
    Read the code as if you must scale it to 10x the users.
    """

  private func parse(_ text: String, id: String = "architecture") throws -> PlaybookDefinition {
    try PlaybookParser.parse(id: id, text: text)
  }

  private func error(_ text: String, id: String = "architecture") -> PlaybookParseError? {
    do {
      _ = try parse(text, id: id)
      return nil
    } catch let error as PlaybookParseError {
      return error
    } catch {
      XCTFail("unexpected error \(error)")
      return nil
    }
  }

  /// The header with only the two required keys.
  private func minimal(_ extraLines: String = "", body: String = "Do the job.") -> String {
    "---\nrole: Reviewer\nschedule: manual\n\(extraLines)---\n\(body)\n"
  }

  // MARK: Every key

  func testEveryKeyIsRead() throws {
    let playbook = try parse(full)

    XCTAssertEqual(playbook.id, "architecture")
    XCTAssertEqual(playbook.name, "Scale review")
    XCTAssertEqual(playbook.role, "Senior system-design architect")
    XCTAssertEqual(playbook.targets, ["Packages/", "App/"])
    XCTAssertEqual(playbook.schedule, .weekly(.mon, TimeOfDay(hour: 8, minute: 0)))
    XCTAssertEqual(playbook.provider, .claude)
    XCTAssertEqual(playbook.account, .named(.personal))
    XCTAssertEqual(playbook.model, .named("opus"))
    XCTAssertEqual(playbook.timeLimitMinutes, 45)
    XCTAssertEqual(playbook.body, "Read the code as if you must scale it to 10x the users.")
  }

  /// ⟲ Defaults: name = folder name, target `.`, provider claude, account auto, model default (the
  /// audit default, D13: Opus for Claude, Chase 2026-10-01), time limit 30 minutes (D10).
  func testOptionalKeysTakeTheirDefaults() throws {
    let playbook = try parse(minimal(), id: "docs-drift")

    XCTAssertEqual(playbook.name, "docs-drift")
    XCTAssertEqual(playbook.targets, ["."])
    XCTAssertEqual(playbook.provider, .claude)
    XCTAssertEqual(playbook.account, .auto)
    XCTAssertEqual(playbook.model, .auditDefault)
    XCTAssertEqual(playbook.resolvedModel, "opus")
    XCTAssertEqual(playbook.timeLimitMinutes, PlaybookTunables.defaultTimeLimitMinutes)
    XCTAssertEqual(playbook.timeLimitMinutes, 30)
  }

  func testTheCodexAuditDefaultIsItsOwn() throws {
    let playbook = try parse(minimal("provider: codex\n"))

    XCTAssertEqual(playbook.resolvedModel, "gpt-6-sol")
  }

  func testEveryScheduleFormParses() throws {
    let cases: [(String, PlaybookSchedule)] = [
      ("manual", .manual),
      ("daily 00:00", .daily(TimeOfDay(hour: 0, minute: 0))),
      ("weekdays 23:59", .weekdays(TimeOfDay(hour: 23, minute: 59))),
      ("weekly sun 07:30", .weekly(.sun, TimeOfDay(hour: 7, minute: 30))),
    ]
    for (value, expected) in cases {
      let text = "---\nrole: Reviewer\nschedule: \(value)\n---\nJob.\n"
      XCTAssertEqual(try parse(text).schedule, expected, value)
      XCTAssertEqual(expected.headerValue, value)
    }
  }

  func testWindowsLineEndingsAndAByteOrderMarkRead() throws {
    let text = "\u{FEFF}---\r\nrole: Reviewer\r\nschedule: daily 09:15\r\n---\r\nJob.\r\n"

    let playbook = try parse(text)

    XCTAssertEqual(playbook.schedule, .daily(TimeOfDay(hour: 9, minute: 15)))
    XCTAssertEqual(playbook.body, "Job.")
  }

  func testBlankLinesInTheHeaderAreAllowed() throws {
    XCTAssertEqual(try parse("---\nrole: Reviewer\n\nschedule: manual\n---\nJob.").schedule, .manual)
  }

  func testTheBodyKeepsItsMarkdownAndDropsOnlySurroundingBlankLines() throws {
    let playbook = try parse(minimal(body: "\n\n# Look for\n\n- a: b\n---\nmore\n\n"))

    XCTAssertEqual(playbook.body, "# Look for\n\n- a: b\n---\nmore")
  }

  // MARK: Line-numbered errors

  /// ⟲ An unknown key — including any attempt to turn a playbook on from its own file — is Invalid.
  func testAnUnknownKeyIsInvalidWithItsLine() {
    XCTAssertEqual(
      error(minimal("enabled: true\n")), PlaybookParseError(line: 4, message: "unknown key `enabled`"))
  }

  func testKeysAreCaseSensitive() {
    XCTAssertEqual(error("---\nRole: Reviewer\nschedule: manual\n---\nJob.")?.line, 2)
  }

  /// ⟲
  func testADuplicateKeyIsInvalidAtItsSecondLine() {
    XCTAssertEqual(
      error("---\nrole: A\nschedule: manual\nrole: B\n---\nJob."),
      PlaybookParseError(line: 4, message: "`role` is set twice (first on line 2)"))
  }

  /// ⟲
  func testAMissingRequiredKeyIsInvalid() {
    XCTAssertEqual(
      error("---\nschedule: manual\n---\nJob."), PlaybookParseError(line: 1, message: "the header has no `role`"))
    XCTAssertEqual(
      error("---\nrole: A\n---\nJob."), PlaybookParseError(line: 1, message: "the header has no `schedule`"))
  }

  func testALineThatIsNotKeyColonValueIsInvalid() {
    XCTAssertEqual(
      error(minimal("just words\n")), PlaybookParseError(line: 4, message: "expected `key: value`"))
  }

  func testAnEmptyValueIsInvalid() {
    XCTAssertEqual(error(minimal("model:\n")), PlaybookParseError(line: 4, message: "`model` has no value"))
  }

  func testAFileWithoutAHeaderIsInvalid() {
    XCTAssertEqual(error("role: A\n"), PlaybookParseError(line: 1, message: "PLAYBOOK.md must start with a `---` line"))
    XCTAssertEqual(
      error("---\nrole: A\nschedule: manual\n"),
      PlaybookParseError(line: 1, message: "the header has no closing `---` line"))
  }

  /// A playbook with no job below the header would spend on a prompt with nothing to do.
  func testAnEmptyBodyIsInvalid() {
    XCTAssertEqual(
      error("---\nrole: A\nschedule: manual\n---\n \n"),
      PlaybookParseError(line: 5, message: "there is no job text below the header"))
  }

  // MARK: Bad values

  /// ⟲ A typo in a schedule line never becomes some other schedule.
  func testBadSchedulesAreInvalid() {
    for value in [
      "weekly 08:00", "daily 8:00", "daily 24:00", "daily 12:60", "weekly monday 08:00", "hourly",
      "Daily 08:00", "daily 08:00 extra", "manual now", "weekdays", "daily 08:00:00",
    ] {
      let found = error("---\nrole: A\nschedule: \(value)\n---\nJob.")
      XCTAssertEqual(found?.line, 3, value)
    }
  }

  func testBadEnumValuesAreInvalid() {
    XCTAssertEqual(error(minimal("provider: Claude\n"))?.message, "`provider` must be claude or codex")
    XCTAssertEqual(error(minimal("provider: gemini\n"))?.line, 4)
    XCTAssertEqual(error(minimal("account: team\n"))?.message, "`account` must be auto, personal or work")
  }

  /// ⟲ D10: 5–120 minutes, written `<n>m`.
  func testTimeLimitMustBeFiveToOneHundredTwentyMinutes() throws {
    XCTAssertEqual(try parse(minimal("time-limit: 5m\n")).timeLimitMinutes, 5)
    XCTAssertEqual(try parse(minimal("time-limit: 120m\n")).timeLimitMinutes, 120)
    for value in ["4m", "121m", "30", "30 m", "1h", "0m", "-5m", "030m5"] {
      XCTAssertEqual(error(minimal("time-limit: \(value)\n"))?.line, 4, value)
    }
  }

  /// The model goes on the command line as one argument: it may never look like a flag.
  func testAModelNameMustBeAPlainName() throws {
    XCTAssertEqual(try parse(minimal("model: claude-opus-5-5\n")).model, .named("claude-opus-5-5"))
    XCTAssertEqual(try parse(minimal("model: sonnet[1m]\n")).model, .named("sonnet[1m]"))
    for value in ["--dangerously-skip-permissions", "-p", "opus 5", "opus;rm", String(repeating: "a", count: 65)] {
      XCTAssertEqual(error(minimal("model: \(value)\n"))?.line, 4, value)
    }
  }

  func testNameAndRoleHaveCaps() throws {
    XCTAssertEqual(try parse(minimal("name: \(String(repeating: "n", count: 60))\n")).name.count, 60)
    XCTAssertEqual(error(minimal("name: \(String(repeating: "n", count: 61))\n"))?.line, 4)
    let longRole = "---\nrole: \(String(repeating: "r", count: 201))\nschedule: manual\n---\nJob."
    XCTAssertEqual(error(longRole)?.message, "`role` is longer than 200 characters")
    // One character of 20,000 combining marks: within 200 characters, far over 4 bytes a character.
    let bombRole = "---\nrole: a\(String(repeating: "\u{0301}", count: 20_000))\nschedule: manual\n---\nJob."
    XCTAssertEqual(error(bombRole)?.message, "`role` is larger than 800 bytes")
    XCTAssertEqual(try parse(minimal("name: \(String(repeating: "\u{E9}", count: 60))\n")).name.count, 60)
  }

  // MARK: Id and targets (PB1 issue 2)

  /// ⟲ Plan §3.1: `[a-z0-9-]`, 1–31 characters, so `playbook-<id>` fits the 40-character worktree slug
  /// whole; no leading, trailing or double dash, which the slug would fold into another id's copy.
  func testIDRules() throws {
    for good in ["a", "docs-drift", "x1", String(repeating: "a", count: 31)] {
      XCTAssertNil(PlaybookID.problem(good), good)
      XCTAssertEqual(try parse(minimal(), id: good).id, good)
    }
    for bad in ["", String(repeating: "a", count: 32), "Docs", "docs_drift", "docs drift", "-a", "a-", "a--b", "é", ".", ".."] {
      XCTAssertNotNil(PlaybookID.problem(bad), bad)
      XCTAssertEqual(error(minimal(), id: bad)?.line, nil, bad)
      XCTAssertNotNil(error(minimal(), id: bad), bad)
    }
  }

  /// ⟲ `target` shapes the prompt; it is not a fence. Still, no absolute path and no `..`.
  func testTargetsMustBeRelativeWithoutParentSteps() throws {
    XCTAssertEqual(try parse(minimal("target: docs/, README.md\n")).targets, ["docs/", "README.md"])
    XCTAssertEqual(try parse(minimal("target: ./App\n")).targets, ["./App"])
    let cases = [
      ("target: /etc", "`target` path `/etc` must be relative to the project"),
      ("target: ~/.ssh", "`target` path `~/.ssh` must be relative to the project"),
      ("target: docs, ../other", "`target` path `../other` must not use `..`"),
      ("target: a/../../b", "`target` path `a/../../b` must not use `..`"),
      ("target: docs,,App", "`target` has an empty path"),
    ]
    for (line, message) in cases {
      XCTAssertEqual(error(minimal("\(line)\n")), PlaybookParseError(line: 4, message: message), line)
    }
  }

  func testNonUTF8BytesAreInvalid() {
    let bytes = Data("---\nrole: A\nschedule: manual\n---\n".utf8) + Data([0xFF, 0xFE, 0x41])

    XCTAssertThrowsError(try PlaybookParser.parse(id: "a", contents: bytes)) { error in
      XCTAssertEqual(error as? PlaybookParseError, PlaybookParseError(line: nil, message: "PLAYBOOK.md is not UTF-8 text"))
    }
  }
}
