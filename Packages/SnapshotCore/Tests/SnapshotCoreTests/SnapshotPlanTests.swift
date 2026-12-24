import XCTest

@testable import SnapshotCore

final class SnapshotPlanTests: XCTestCase {
  func testTheStandardPlanRendersEverySurfaceInBothAppearances() {
    let shots = SnapshotPlan.shots(for: .standard)
    // Per appearance: the workspace at two sizes, seven Settings tabs (the Corc tab is the seventh), Help,
    // Playbooks at two sizes, and the New Session ask.
    XCTAssertEqual(shots.count, 26)
    XCTAssertEqual(shots.count, 2 * (2 + 7 + 1 + 2 + 1))
    XCTAssertEqual(Set(shots.map(\.fileName)).count, shots.count, "every shot needs its own file")
    XCTAssertEqual(
      shots.filter { $0.appearance == .light }.map(\.fileName),
      [
        "workspace-1280x820-light.png", "workspace-1024x700-light.png", "settings-general-light.png",
        "settings-agents-light.png", "settings-automation-light.png", "settings-terminal-light.png",
        "settings-editor-light.png", "settings-notifications-light.png", "settings-corc-light.png", "help-light.png",
        "playbooks-1280x820-light.png", "playbooks-1024x700-light.png", "launch-ask-light.png",
      ])
  }

  func testShotsAreGroupedByAppearance() {
    let shots = SnapshotPlan.shots(for: .standard)
    let half = shots.count / 2
    XCTAssertTrue(shots.prefix(half).allSatisfy { $0.appearance == .light })
    XCTAssertTrue(shots.suffix(half).allSatisfy { $0.appearance == .dark })
  }

  /// Playbooks is shown at its 720 pt minimum width as well as a normal one (plan §3.11, PB4 #6).
  func testPlaybooksTakesTheSpecSizesLikeTheWorkspace() {
    var spec = SnapshotSpec.standard
    spec.surfaces = [.playbooks]
    spec.appearances = [.light]
    spec.workspaceSizes = [SnapshotSize(width: 720, height: 480), SnapshotSize(width: 1100, height: 760)]
    XCTAssertEqual(
      SnapshotPlan.shots(for: spec).map(\.fileName), ["playbooks-720x480-light.png", "playbooks-1100x760-light.png"])
  }

  func testOnlyTheWorkspaceAndPlaybooksTakeTheSpecSizes() {
    var spec = SnapshotSpec.standard
    spec.surfaces = [.help, .workspace]
    spec.appearances = [.dark]
    spec.workspaceSizes = [SnapshotSize(width: 1440, height: 900)]
    XCTAssertEqual(
      SnapshotPlan.shots(for: spec),
      [
        SnapshotShot(surface: .help, appearance: .dark, size: nil),
        SnapshotShot(surface: .workspace, appearance: .dark, size: SnapshotSize(width: 1440, height: 900)),
      ])
    XCTAssertEqual(SnapshotPlan.shots(for: spec).map(\.fileName), ["help-dark.png", "workspace-1440x900-dark.png"])
  }
}
