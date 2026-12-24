import Foundation
import ProjectMoveCore
import XCTest

/// MV2's arguments (README, "MV2's contract"): the dry run is the default, only `--go` runs a plan, and any
/// use of the flag the mode can't read stops in the mode, never in the app's normal launch.
final class ProjectMoveLaunchTests: XCTestCase {
  private let app = "/private/tmp/Corc the Cyborg.app/Contents/MacOS/Corc the Cyborg"
  private let old = "/private/tmp/x/command-os"
  private let new = "/private/tmp/x/corc-the-cyborg"

  private func parse(_ words: [String]) -> ProjectMoveLaunch { ProjectMoveLaunch.parse(arguments: [app] + words) }

  func testANormalLaunchIsNotTheMode() {
    XCTAssertEqual(parse([]), .notThisMode)
    XCTAssertEqual(parse(["--commandos-snapshot", "/private/tmp/run"]), .notThisMode)
    XCTAssertFalse(ProjectMoveLaunch.isAsked([app, "-NSDocumentRevisionsDebugMode", "YES"]))
  }

  /// ⟲ (mutant: no `--go` reads as a go) Without `--go`, the mode is the dry run: it saves the plan.
  func testTheDryRunIsTheDefault() {
    XCTAssertEqual(
      parse([ProjectMoveHeadless.flag, old, new, "--save-plan", "/private/tmp/x/plan.json"]),
      .run(ProjectMoveRequest(oldRoot: old, newRoot: new, action: .dryRun(savingTo: URL(fileURLWithPath: "/private/tmp/x/plan.json")))))
  }

  func testGoRunsTheSavedPlan() {
    XCTAssertEqual(
      parse([ProjectMoveHeadless.flag, old, new, "--go", "/private/tmp/x/plan.json"]),
      .run(ProjectMoveRequest(oldRoot: old, newRoot: new, action: .go(savedPlan: URL(fileURLWithPath: "/private/tmp/x/plan.json")))))
  }

  func testTheDataFolderFlagIsReadAnywhereAfterTheFolders() {
    let request = ProjectMoveRequest(
      oldRoot: old, newRoot: new, action: .go(savedPlan: URL(fileURLWithPath: "/private/tmp/p")),
      dataFolderOverride: "/private/tmp/data")
    XCTAssertEqual(
      parse([ProjectMoveHeadless.flag, old, new, "--commandos-data-folder", "/private/tmp/data", "--go", "/private/tmp/p"]),
      .run(request))
    XCTAssertEqual(
      parse([ProjectMoveHeadless.flag, old, new, "--go", "/private/tmp/p", "--commandos-data-folder", "/private/tmp/data"]),
      .run(request))
  }

  /// ⟲ (mutant: a misspelled flag reads as a normal launch) Every use of the flag that the mode can't read is
  /// invalid: it never falls through to the app's normal launch.
  func testEveryOtherUseOfTheFlagIsInvalid() {
    let flag = ProjectMoveHeadless.flag
    let invalid: [[String]] = [
      [flag + "=x", old, new, "--save-plan", "/p"],
      ["--commandos-snapshot", "/r", flag, old, new, "--save-plan", "/p"],
      [flag],
      [flag, old],
      [flag, old, new],
      [flag, "--go", "/p"],
      [flag, old, new, "--save-plan"],
      [flag, old, new, "--save-plan", "plan.json"],
      [flag, old, new, "--go", "relative/plan.json"],
      [flag, old, new, "--go", "/p", "--save-plan", "/q"],
      [flag, old, new, "--go", "/p", "--go", "/q"],
      [flag, old, new, "--go", "/p", "--corc-defaults-suite", "/s"],
      [flag, old, new, "--go", "/p", "extra"],
      [flag, old, new, "--go", ""],
    ]
    for words in invalid {
      guard case .invalid = parse(words) else { return XCTFail("\(words) is not invalid: \(parse(words))") }
      XCTAssertTrue(ProjectMoveLaunch.isAsked([app] + words), "\(words)")
    }
  }

  func testTheFlagIsTheContractsLiteral() {
    XCTAssertEqual(ProjectMoveHeadless.flag, "--corc-move-project")
    XCTAssertEqual(ProjectMoveLaunch.goFlag, "--go")
    XCTAssertEqual(ProjectMoveLaunch.savePlanFlag, "--save-plan")
  }
}
