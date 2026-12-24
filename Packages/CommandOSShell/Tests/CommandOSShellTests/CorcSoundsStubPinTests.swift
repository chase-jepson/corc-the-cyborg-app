import XCTest

/// Step 6 U4: the pins of U4's two files (`App/Sources/Corc/Sounds/CorcSounds.swift` and
/// `App/Sources/Settings/CorcSettingsTab.swift`), filled since I0b's stubs. U4 edits THIS file and no other pin
/// file. Source text only; the App build and the snapshot shots prove behavior. (The file keeps its I0b name.)
final class CorcSoundsStubPinTests: XCTestCase {
  private static let sounds = "App/Sources/Corc/Sounds/CorcSounds.swift"
  private static let tab = "App/Sources/Settings/CorcSettingsTab.swift"
  private static let callers = [
    "App/Sources/Corc/Bubble/CorcAsksService.swift", "App/Sources/Corc/Answers/CorcAnswersService.swift",
  ]
  /// Built at run time: `CorcSoundGuardTests` fails a test file that names the live player.
  private static let livePlayer = "CorcLive" + "SoundPlayer"

  func testTheSoundsAndTabFilesExist() {
    CorcPin.assertFileExists(Self.sounds)
    CorcPin.assertFileExists(Self.tab)
  }

  /// ⟲ Both files are filled: the I0 marker is gone, so the stub allow-list no longer applies to them.
  func testTheStubMarkersAreGone() throws {
    XCTAssertFalse(try CorcPin.text(Self.sounds).contains(CorcPin.marker), "CorcSounds is still a stub")
    XCTAssertFalse(try CorcPin.text(Self.tab).contains(CorcPin.marker), "CorcSettingsTab is still a stub")
  }

  /// ⟲ The cue policy plays through the live player, not a silent one.
  func testTheSoundsPolicyPlaysThroughTheLivePlayer() throws {
    let body = try XCTUnwrap(CorcPin.initBody(of: Self.sounds)).joined(separator: "\n")
    XCTAssertTrue(body.contains("policy = CorcCuePolicy(player: \(Self.livePlayer)())"), body)
    XCTAssertFalse(try CorcPin.code(Self.sounds).contains("Silent"), "a silent player is still wired")
  }

  /// ⟲ One file in `App/` builds the live player: any other would be a second door to a sound.
  func testOnlyCorcSoundsNamesTheLivePlayer() throws {
    var naming = [String]()
    for path in try CorcPin.swiftFiles(under: "App/Sources") where try CorcPin.code(path).contains(Self.livePlayer) {
      naming.append(path)
    }
    XCTAssertEqual(naming, [Self.sounds])
  }

  /// ⟲ Sounds follow the setting at each call: `isEnabled` reads Settings ▸ Corc ▸ Sounds live (default off), and
  /// every cue call passes it. A cue that passed `true`, or a stored copy of the setting, would ignore a change.
  func testEveryCueFollowsTheSoundsSettingLive() throws {
    let code = try CorcPin.code(Self.sounds)
    let flag = try XCTUnwrap(CorcPinBody.of("var isEnabled: Bool", in: code))
    XCTAssertEqual(flag.trimmingCharacters(in: .whitespacesAndNewlines), "settings.corcSoundsEnabled")
    var calls = 0
    for path in Self.callers {
      let source = try CorcPin.code(path)
      calls += source.components(separatedBy: "sounds.policy.").count - 1
      XCTAssertFalse(source.contains("isEnabled: true"), "\(path) forces a cue on")
    }
    XCTAssertEqual(calls, 3, "the three cues (new ask, answer ready, call failed) are each played from one place")
    let asks = try CorcPin.code(Self.callers[0])
    XCTAssertTrue(asks.contains("sounds.policy.newAsksAppeared(count: fold.newCount, isEnabled: sounds.isEnabled)"))
    let answers = try CorcPin.code(Self.callers[1])
    XCTAssertTrue(answers.contains("sounds.policy.answerReady(isEnabled: sounds.isEnabled)"))
    XCTAssertTrue(answers.contains("sounds.policy.callFailed(isEnabled: sounds.isEnabled)"))
  }

  /// ⟲ Settings ▸ Corc is a tab of the real window (U4 flipped `isCorcTabShown`); the snapshot has its own shot.
  func testTheCorcTabIsInTheRealWindow() throws {
    let view = try CorcPin.code("App/Sources/Settings/SettingsView.swift")
    XCTAssertTrue(view.contains("static let isCorcTabShown = true"))
    XCTAssertTrue(view.contains("ForEach(Self.shownTabs)"), "the real window must list shownTabs, not allCases")
    XCTAssertTrue(view.contains("case .corc: CorcSettingsTab()"))
    XCTAssertTrue(view.contains("case .corc: \"Corc\""))
    let surfaces = try CorcPin.code("App/Sources/Snapshot/SnapshotSurfaces.swift")
    XCTAssertTrue(surfaces.contains("case .settingsCorc: return settings(.corc,"))
  }

  /// ⟲ Each of the seven settings has its control, bound to its own `SettingsStore` property, with the plan's
  /// label (§4.8). Settings go through `SettingsStore` only: the tab names no storage of its own.
  func testTheCorcTabBindsEachSettingToItsOwnProperty() throws {
    let tab = try CorcPin.code(Self.tab)
    let controls = [
      #"Toggle("Show Corc", isOn: $settings.showsCorc)"#,
      #"Picker("Corc size", selection: $settings.corcSize)"#,
      #"Toggle("Animate Corc", isOn: $settings.corcAnimates)"#,
      #"Toggle("Float when the main window is minimized", isOn: $settings.corcFloatsWhenMinimized)"#,
      #"Toggle("Always on top while floating", isOn: $settings.corcStaysOnTopWhileFloating)"#,
      #"Toggle("Show asks in Corc's bubble", isOn: $settings.corcShowsAsksInBubble)"#,
      #"Toggle("Sounds", isOn: $settings.corcSoundsEnabled)"#,
    ]
    for control in controls { XCTAssertTrue(tab.contains(control), "missing \(control)") }
    XCTAssertTrue(tab.contains("ForEach(CorcSize.allCases)"), "the size picker lists every size")
    for storage in ["UserDefaults", "AppStorage", "AppDefaults", ".standard"] {
      XCTAssertFalse(tab.contains(storage), "the Corc tab reads or writes \(storage) directly")
    }
  }

  /// ⟲ The tab fits the default Settings window (360 pt) with no scrolling: two sections, one footer, seven rows
  /// (measured by the default-size snapshot, which showed the last row and the footer). A third section or a
  /// second footer would push Sounds out of view again.
  func testTheCorcTabStaysCompactEnoughForTheDefaultWindow() throws {
    let tab = try CorcPin.code(Self.tab)
    XCTAssertEqual(tab.components(separatedBy: "Section {").count - 1, 2)
    XCTAssertEqual(tab.components(separatedBy: "Section(").count - 1, 0, "a titled Section( adds a header")
    XCTAssertEqual(tab.components(separatedBy: "header:").count - 1, 0, "a section header costs height")
    XCTAssertEqual(tab.components(separatedBy: "footer:").count - 1, 1)
    XCTAssertEqual(tab.components(separatedBy: "Toggle(").count - 1 + tab.components(separatedBy: "Picker(").count - 1, 7)
    let view = try CorcPin.code("App/Sources/Settings/SettingsView.swift")
    XCTAssertTrue(view.contains("static let height: CGFloat = 360"))
  }

  /// ⟲ "Always on top" only means something while floating, so it is off when floating is off.
  func testAlwaysOnTopIsDisabledWithoutFloating() throws {
    let tab = try CorcPin.code(Self.tab)
    XCTAssertTrue(tab.contains(".disabled(!settings.corcFloatsWhenMinimized)"))
  }
}
