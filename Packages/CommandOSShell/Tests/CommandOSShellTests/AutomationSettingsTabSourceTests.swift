import Foundation
import XCTest

/// The App has no test target: pin Settings ▸ Automation's wiring (core-three plan F6 #1). Codex writes
/// have no switch anywhere in the App (A20: corc3 sets them after the Codex check); the "Also rotate
/// past" field saves its draft as the other text fields do (S1); "Rotate anyway at" takes its range from
/// the pending value (§4: pending + 5 … 95); the handoff settings work now that Hand Off is built (F5).
/// `SettingsCore`'s `AutomationSettingsTextTests` is the behavior. A pin of the source text only — it
/// proves no rendering. Line comments are removed first.
final class AutomationSettingsTabSourceTests: XCTestCase {
  private static let app = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CommandOSShellTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CommandOSShell
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root
    .appendingPathComponent("App/Sources")

  private static let tab = "Settings/AutomationSettingsTab.swift"

  private static func code(_ path: String) throws -> String {
    try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8)
      .components(separatedBy: "\n")
      .map { line in line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? line }
      .joined(separator: "\n")
  }

  private static func appSources() throws -> [(path: String, code: String)] {
    let files = FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil)?
      .compactMap { $0 as? URL }
      .filter { $0.pathExtension == "swift" } ?? []
    return try files.map { url in
      let path = String(url.path.dropFirst(app.path.count + 1))
      return (path, try code(path))
    }
  }

  /// The ways App code could still write `codexWritesEnabled`. SettingsCore gives it no setter and no init
  /// parameter (`CodexWritesSealSourceTests`), so a binding, an assignment, a whole `AutomationSettings`
  /// built with the flag (review-f6 B3, review-pol1 G1), a key path (also one cast to `WritableKeyPath` at
  /// run time), `toggle()` and an `inout` pass no longer compile or write. The compiler does not see its
  /// defaults key, or a `@testable import`, which opens SettingsCore's internal storage of the flag. A name
  /// pin cannot see a key name built at run time either (`SettingKey.automation.last!.rawValue`,
  /// `SettingsStore.resetScope`, a `hasSuffix` filter): SettingsCore reads the flag only as stored, and a
  /// whole-value write keeps the store's own (`AutomationSettingsTests`).
  private static let codexWrites: [(name: String, pattern: String)] = [
    ("names the defaults key of", #"automationCodexWritesEnabled|automation\.typeIntoCodexSessions"|automation\.codexWritesEnabled""#),
    ("opens SettingsCore's internals to write", #"@testable\s+import\b"#),
  ]

  /// What `code` does to `codexWritesEnabled` that writes it, by `codexWrites`' names.
  private static func codexWriteFindings(in code: String) throws -> [String] {
    try codexWrites.compactMap { name, pattern in
      let found = try NSRegularExpression(pattern: pattern).firstMatch(in: code, range: NSRange(code.startIndex..., in: code))
      return found == nil ? nil : name
    }
  }

  /// ⟲ CX7: the one way the App turns Codex typing on or off is the row's own toggle, through the store's one setter: one line in
  /// one file, its title and footer from `AutomationText`. The limit continue's switch gets no such row.
  func testTheToggleIsTheOneWriterOfCodexTyping() throws {
    let toggle = "Toggle(AutomationText.codexTypingTitle, isOn: $settings.typesIntoCodexSessions)"
    let tab = try Self.code(Self.tab)
    XCTAssertTrue(tab.contains(toggle))
    XCTAssertTrue(tab.contains("Text(AutomationText.codexTypingFooter)"))
    for (path, code) in try Self.appSources() where code.contains("typesIntoCodexSessions") {
      XCTAssertEqual(path, Self.tab, "\(path) writes Codex typing")
      XCTAssertEqual(code.components(separatedBy: "typesIntoCodexSessions").count - 1, 1, "one use")
    }
    for (path, code) in try Self.appSources() {
      XCTAssertFalse(code.contains("$settings.automation.codexLimitContinue"), "\(path) binds the limit switch")
      XCTAssertFalse(code.contains("Toggle(\"Type"), "\(path) has its own words for the toggle")
    }
  }

  /// ⟲ A20: nothing in the App writes `codexWritesEnabled` in any of the ways `codexWrites` names: the toggle
  /// above goes through the store's setter, and nothing else can turn Codex writes on.
  func testNoAppCodeWritesCodexWritesEnabled() throws {
    let sources = try Self.appSources()
    XCTAssertGreaterThan(sources.count, 50, "the App sources were not found")
    XCTAssertTrue(sources.contains { $0.path == Self.tab }, "the Automation tab was not scanned")
    for (path, code) in sources {
      for finding in try Self.codexWriteFindings(in: code) {
        XCTFail("\(path) \(finding) codexWritesEnabled")
      }
    }
  }

  /// ⟲ (review-f6 B3) Each way left to write the flag is found; reading it, or passing it on, is not.
  func testTheCodexWritesPinFindsEveryWayToWriteTheFlag() throws {
    let writes: [(String, String)] = [
      ("names the defaults key of", "defaults.set(true, forKey: SettingKey.automationCodexWritesEnabled.rawValue)"),
      ("names the defaults key of", "defaults.set(true, forKey: \"commandos.settings.automation.codexWritesEnabled\")"),
      ("names the defaults key of", "defaults.set(true, forKey: \"commandos.settings.automation.typeIntoCodexSessions\")"),
      ("opens SettingsCore's internals to write", "@testable import SettingsCore"),
      ("opens SettingsCore's internals to write", "@testable  import  SettingsCore"),
    ]
    for (name, code) in writes {
      XCTAssertTrue(try Self.codexWriteFindings(in: code).contains(name), "missed: \(name) — \(code)")
    }
    let reads = [
      "capabilities: ResumeCapabilities(codexWritesEnabled: settings.codexWritesEnabled, codexLimitContinue: settings.codexLimitContinue)",
      "guard settings.codexWritesEnabled, settings.limitPolicy != .ask else { return }",
      "if automation.codexWritesEnabled == true { show() }",
      "let homes = settings.messagesEnabled && settings.codexWritesEnabled ? all : []",
      "var settings: AutomationSettings { hub.settings.automation }",
      "let standard = AutomationSettings.standard",
      "let automation = settings.automation",
      "import SettingsCore",
    ]
    for code in reads {
      XCTAssertEqual(try Self.codexWriteFindings(in: code), [], "false positive: \(code)")
    }
  }

  /// ⟲ A20: every Codex write gate the App fills takes the flag from the setting, so the seal is not
  /// bypassed with a `true`: each `codexWritesEnabled:` argument passes `settings.` or
  /// `automation.codexWritesEnabled` (or, in `AutomationSettings.signalSupport`, `self.codexWritesEnabled`:
  /// a bare name could be a local, review-hard SHOULD-2), and no App code fills `SignalSupport`'s
  /// `isCodexWriteEnabled:` itself.
  func testEveryCodexWriteGateTakesTheFlagFromTheSetting() throws {
    let argument = try NSRegularExpression(pattern: #"codexWritesEnabled:\s*([^,)\n]+)"#)
    let planner = "Orchestration/Automation/AgentAutomationLaunchPlanner.swift"
    var passed: [(path: String, value: String)] = []
    for (path, code) in try Self.appSources() {
      XCTAssertFalse(code.contains("isCodexWriteEnabled:"), "\(path) fills SignalSupport's Codex gate itself")
      for match in argument.matches(in: code, range: NSRange(code.startIndex..., in: code)) {
        let value = try XCTUnwrap(Range(match.range(at: 1), in: code))
        passed.append((path, code[value].trimmingCharacters(in: .whitespaces)))
      }
    }
    XCTAssertGreaterThanOrEqual(passed.count, 7, "the gates were not found")
    let planned = passed.filter { $0 == (planner, "self.codexWritesEnabled") }
    XCTAssertEqual(planned.count, 1, "the write gate's lists, once")
    for (path, value) in passed {
      let isTheSetting = ["settings.codexWritesEnabled", "automation.codexWritesEnabled"].contains(value)
      XCTAssertTrue(isTheSetting || (path, value) == (planner, "self.codexWritesEnabled"), "\(path) passes \(value)")
    }
  }

  /// ⟲ The token cap's draft is saved on Return, when the field or the window loses focus, and when the
  /// tab closes — and refilled from the store only while nobody edits it.
  func testTheTokenCapFieldSavesItsDraftLikeTheOtherFields() throws {
    let tab = try Self.code(Self.tab)
    for call in [
      ".onSubmit(commitTokenCap)", ".onHostingWindowResignKey(perform: commitTokenCap)",
      ".onDisappear(perform: commitTokenCap)", "if wasFocused { commitTokenCap() }",
      "if !isTokenCapFocused { tokenCapDraft = model.settings.tokenCapDraft() }",
      "if model.settings.commit(tokenCapDraft) { tokenCapDraft = model.settings.tokenCapDraft() }",
    ] {
      XCTAssertTrue(tab.contains(call), "missing: \(call)")
    }
  }

  /// ⟲ CX2: the tab shows Corc's Codex file through `CodexFileSection`, re-read when Codex typing changes. Every decision
  /// is `CodexFileRow`'s and every disk step the store's, off the main actor; the store holds Add the File Again's gate.
  func testTheCodexFileSectionStaysThinAndOffTheMainActor() throws {
    let tab = try Self.code(Self.tab)
    XCTAssertTrue(tab.contains("CodexFileSection(model: codexFile)"))
    XCTAssertTrue(tab.contains(".task(id: settings.automation.codexWritesEnabled) { await refreshCodexFile() }"))
    XCTAssertTrue(tab.contains("settings: model.settings.automation)"))
    let section = try Self.code("Settings/CodexFileSection.swift")
    XCTAssertTrue(section.contains("if !model.rows.isEmpty {"), "no row, no section: Settings looks as it did")
    XCTAssertTrue(section.contains("Task.detached {\n      store.addAgain(codexHome: home, codexWritesEnabled: settings.codexWritesEnabled, testHome: testHome)"))
    XCTAssertTrue(section.contains("Task.detached { store.remove(codexHome: home) }"))
    XCTAssertTrue(section.contains("rows = await Task.detached { planner.codexFileRows(settings: settings) }.value"))
    // review-cx2 item 3: both clicks show what they did.
    XCTAssertTrue(section.contains("notes[home] = CodexMessageToolsProfileText.note(forAdd: state)"))
    XCTAssertTrue(section.contains("notes[home] = CodexMessageToolsProfileText.note(for: removal)"))
    XCTAssertTrue(section.contains("if row.showsAdd {"))
    XCTAssertTrue(section.contains("if row.showsRemove {"))
    XCTAssertFalse(section.contains(".write("), "the store is the only writer")
    XCTAssertFalse(section.contains("FileManager"), "the store is the only writer")
  }

  /// ⟲ "Rotate anyway at" offers pending + 5 … 95 from the current pending value.
  func testRotateAnywayTakesItsRangeFromThePendingValue() throws {
    let tab = try Self.code(Self.tab)
    XCTAssertTrue(
      tab.contains(
        "number: $settings.automation.rotationForcePercent,\n"
          + "        in: AutomationRanges.forcePercent(pending: automation.rotationPendingPercent), step: 5)"))
  }

  /// ⟲ (review-f6 B6) "Offer a handoff at" steps by its range's own step, so its stepper stays on the steps
  /// SettingsCore keeps it on (`AutomationSettingsTests`).
  func testTheHandoffOfferStepsByItsRangesStep() throws {
    let tab = try Self.code(Self.tab)
    XCTAssertTrue(
      tab.contains(
        "number: $settings.automation.preemptPercent, in: AutomationRanges.preemptPercent,\n"
          + "          step: AutomationRanges.preemptStep)"))
  }

  /// ⟲ Hand Off is built (F5): the handoff settings can be changed, and the footer says what Keep working
  /// does, not that Hand Off is coming; the tab is in the Settings window (review-f6 m7).
  func testTheHandoffSettingsWorkWithHandOffAndTheTabIsListed() throws {
    let tab = try Self.code(Self.tab)
    let settings = try Self.code("Settings/SettingsView.swift")
    XCTAssertTrue(tab.contains("  private static let isHandOffBuilt = true\n"), "Hand Off is built")
    XCTAssertTrue(tab.contains("      }\n      .disabled(!Self.isHandOffBuilt)\n    } header: {\n      Text(\"Early Handoff\")"))
    XCTAssertFalse(tab.contains("Hand Off is coming"))
    XCTAssertTrue(tab.contains("With no account that can take it, the session waits and its banner says why."))
    XCTAssertTrue(settings.contains("case .automation: AutomationSettingsTab()"))
  }

  /// The 360 pt Settings window opens at the top of this long form. Keep the usage-limit choice in
  /// that first viewport and give the picker a name for keyboard and accessibility navigation.
  func testTheUsageLimitChoiceComesFirstAndHasAnAccessibilityName() throws {
    let tab = try Self.code(Self.tab)
    let body = try XCTUnwrap(tab.range(of: "var body: some View {"))
    let limits = try XCTUnwrap(tab.range(of: "      limitPolicySection", range: body.upperBound..<tab.endIndex))
    let rotation = try XCTUnwrap(tab.range(of: "      rotationSection", range: body.upperBound..<tab.endIndex))
    let handoff = try XCTUnwrap(tab.range(of: "      limitsSection", range: body.upperBound..<tab.endIndex))
    XCTAssertLessThan(limits.lowerBound, rotation.lowerBound)
    XCTAssertLessThan(rotation.lowerBound, handoff.lowerBound)
    XCTAssertTrue(tab.contains(".accessibilityLabel(\"When a session hits its limit\")"))
    XCTAssertTrue(tab.contains("Keep working needs Rotation set to Automatic for an automatic handoff."))
    XCTAssertTrue(tab.contains("Automatic near-limit handoffs need Rotation set to Automatic; a manual Hand Off may still be offered."))
  }
}
