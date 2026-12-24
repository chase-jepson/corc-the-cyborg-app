import Foundation
import XCTest

@testable import SessionPaneCore

/// Relaunching a saved session from the Agents sheet ("Previous sessions") added a cell, and left the
/// exited pane beside it (QA 2026-09-30). The relaunched pane takes its old pane's cell, as a Relaunch
/// from the cell itself does.
final class PaneReplacementsTests: XCTestCase {
  private let project = "/private/tmp/demo"

  func testAProjectsGridTakesItsReplacementsOnceInOrder() {
    let replacements = PaneReplacements()
    let (a, b, c) = (UUID(), UUID(), UUID())
    replacements.record(old: a, new: b, projectID: project)
    replacements.record(old: b, new: c, projectID: project)
    XCTAssertEqual(replacements.take(projectID: project).map(\.new), [b, c])
    XCTAssertEqual(replacements.take(projectID: project), [])
  }

  func testAnotherProjectsReplacementsWaitForItsGrid() {
    let replacements = PaneReplacements()
    let (old, new) = (UUID(), UUID())
    replacements.record(old: old, new: new, projectID: "/private/tmp/other")
    XCTAssertEqual(replacements.take(projectID: project), [])
    XCTAssertEqual(
      replacements.take(projectID: "/private/tmp/other"),
      [PaneReplacements.Replacement(old: old, new: new, projectID: "/private/tmp/other")])
  }

  /// The grid refreshes every second, so it may already show the new pane as a cell of its own; and
  /// the session may have been relaunched twice before the grid looked. Either way the new pane ends in
  /// the old cell, which keeps its place and focus.
  func testTheNewPaneEndsInTheOldCell() {
    let (left, old, right, first, second) = (UUID(), UUID(), UUID(), UUID(), UUID())
    var layout = SessionGridLayout()
    [left, old, right].forEach { layout.append($0) }
    layout.focus(old)
    layout.reconcile(liveIDs: [left, old, right, first])

    layout.apply([
      PaneReplacements.Replacement(old: old, new: first, projectID: project),
      PaneReplacements.Replacement(old: first, new: second, projectID: project),
    ])

    XCTAssertEqual(layout.ids, [left, second, right])
    XCTAssertEqual(layout.focusedID, second)
  }

  /// Review 2026-09-30: the grid's own Relaunch keeps the old cell when the new pane was closed before
  /// the swap; a relaunch from the sheet must too — never put a pane that is gone into the cell and
  /// close the old one.
  func testAReplacementWhoseNewPaneIsGoneIsSkipped() {
    let (old, gone) = (UUID(), UUID())
    let replacements = [PaneReplacements.Replacement(old: old, new: gone, projectID: project)]
    XCTAssertEqual(PaneReplacements.applicable(replacements, isLive: { _ in false }), [])
  }

  /// Relaunched twice before the grid looked: the middle pane is gone (the second relaunch closed
  /// it), yet the chain still ends in a live pane — both steps apply. A chain ending in a pane that is
  /// gone stops before that step.
  func testAChainAppliesUpToItsLastLivePane() {
    let (old, middle, last) = (UUID(), UUID(), UUID())
    let chain = [
      PaneReplacements.Replacement(old: old, new: middle, projectID: project),
      PaneReplacements.Replacement(old: middle, new: last, projectID: project),
    ]
    XCTAssertEqual(PaneReplacements.applicable(chain, isLive: { $0 == last }), chain)
    XCTAssertEqual(PaneReplacements.applicable(chain, isLive: { $0 == middle }), [chain[0]])
  }

  /// Review 2026-09-30: relaunched twice, then both new panes stopped before the grid looked. No step
  /// applies — the old cell and its last screen stay, as for a single relaunch whose pane is gone.
  func testAChainWhosePanesAreAllGoneAppliesNothing() {
    let (old, middle, last) = (UUID(), UUID(), UUID())
    let chain = [
      PaneReplacements.Replacement(old: old, new: middle, projectID: project),
      PaneReplacements.Replacement(old: middle, new: last, projectID: project),
    ]
    XCTAssertEqual(PaneReplacements.applicable(chain, isLive: { _ in false }), [])
  }

  /// A step counts as continued only by a later step that itself applies: three relaunches whose last
  /// two panes are gone stop at the first, and another cell's replacement is judged on its own.
  func testAChainStopsAtItsLastLivePaneWhateverFollows() {
    let (old, first, second, third, other, otherNew) = (UUID(), UUID(), UUID(), UUID(), UUID(), UUID())
    let replacements = [
      PaneReplacements.Replacement(old: old, new: first, projectID: project),
      PaneReplacements.Replacement(old: other, new: otherNew, projectID: project),
      PaneReplacements.Replacement(old: first, new: second, projectID: project),
      PaneReplacements.Replacement(old: second, new: third, projectID: project),
    ]
    let live: Set<UUID> = [first, otherNew]
    XCTAssertEqual(
      PaneReplacements.applicable(replacements, isLive: { live.contains($0) }), [replacements[0], replacements[1]])
  }
}
