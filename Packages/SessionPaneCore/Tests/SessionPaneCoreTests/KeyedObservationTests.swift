import AppKit
import Observation
import SwiftUI
import XCTest

@testable import SessionPaneCore

/// review-f1 B8 — a pane's change redraws only its own cell. Each key is observed on its own: a reader of
/// one key is never told of another key's change, in `withObservationTracking` and in a SwiftUI grid of 8
/// cells laid out in a window that is never shown.
@MainActor
final class KeyedObservationTests: XCTestCase {
  private let a = UUID()
  private let b = UUID()

  /// Runs `read` under observation tracking; true once a change it read is reported.
  private final class Tracked: @unchecked Sendable {
    var isChanged = false
  }

  private func track(_ read: () -> Void) -> Tracked {
    let tracked = Tracked()
    withObservationTracking(read) { tracked.isChanged = true }
    return tracked
  }

  /// ⟲ A reader of pane B is not told of pane A's change; a reader of A is.
  func testAReaderOfOneKeyIsToldOnlyOfThatKeysChange() {
    let values = KeyedObservable<UUID, Int>()
    let readerOfA = track { _ = values[a] }
    let readerOfB = track { _ = values[b] }
    values.set(42, for: a)
    XCTAssertTrue(readerOfA.isChanged)
    XCTAssertFalse(readerOfB.isChanged, "B's reader was told of A's change")
    XCTAssertEqual(values[a], 42)
    XCTAssertNil(values[b])
  }

  /// An equal value tells no one; a removal tells the key's readers.
  func testAnEqualValueTellsNoOneAndARemovalTellsItsReaders() {
    let values = KeyedObservable<UUID, Int>()
    values.set(42, for: a)
    let same = track { _ = values[a] }
    values.set(42, for: a)
    XCTAssertFalse(same.isChanged)
    let removed = track { _ = values[a] }
    values.set(nil, for: a)
    XCTAssertTrue(removed.isChanged)
    XCTAssertNil(values[a])
  }

  /// The registrar alone: a mutation of one key tells only that key's readers.
  func testTheRegistrarTellsOnlyTheMutatedKeysReaders() {
    let registrar = KeyedObservationRegistrar<UUID>()
    let readerOfA = track { registrar.access(a) }
    let readerOfB = track { registrar.access(b) }
    registrar.withMutation(of: b) {}
    XCTAssertFalse(readerOfA.isChanged)
    XCTAssertTrue(readerOfB.isChanged)
  }

  // MARK: A grid of 8 cells

  private final class BodyCounts {
    var grid = 0
    var cells: [UUID: Int] = [:]
  }

  private struct Grid: View {
    let panes: [UUID]
    let values: KeyedObservable<UUID, Int>
    let counts: BodyCounts

    var body: some View {
      let _ = counts.grid += 1
      VStack(spacing: 0) {
        ForEach(panes, id: \.self) { pane in
          Cell(pane: pane, values: values, counts: counts)
        }
      }
    }
  }

  /// Reads its own pane only, as an agent cell's reader (the App's `AgentCellReader`) reads its snapshot and
  /// its board entries.
  private struct Cell: View {
    let pane: UUID
    let values: KeyedObservable<UUID, Int>
    let counts: BodyCounts

    var body: some View {
      let _ = counts.cells[pane, default: 0] += 1
      Text(values[pane].map { "\($0)%" } ?? "—")
    }
  }

  /// Lays out 8 cells off screen, then reports the body evaluations `change` causes.
  private func bodyEvaluations(
    panes: [UUID], values: KeyedObservable<UUID, Int>, after change: () -> Void
  ) -> BodyCounts {
    _ = NSApplication.shared
    let counts = BodyCounts()
    let window = NSWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: 400, height: 400), styleMask: .borderless,
      backing: .buffered, defer: false)
    let host = NSHostingView(rootView: Grid(panes: panes, values: values, counts: counts))
    window.contentView = host
    host.frame = NSRect(x: 0, y: 0, width: 400, height: 400)
    settle(host)
    XCTAssertEqual(counts.grid, 1, "the grid was not drawn")
    XCTAssertEqual(counts.cells.count, panes.count, "not every cell was drawn")
    counts.grid = 0
    counts.cells = [:]
    change()
    settle(host)
    return counts
  }

  private func settle(_ host: NSView) {
    host.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    host.layoutSubtreeIfNeeded()
  }

  /// ⟲ (B8) A change to pane A redraws cell A once, and neither the grid nor any other cell: with 8
  /// agents reading 4 times a second, the others stay put.
  func testAPaneChangeRedrawsOnlyItsOwnCell() {
    let panes = (0..<8).map { _ in UUID() }
    let values = KeyedObservable<UUID, Int>()
    for (index, pane) in panes.enumerated() { values.set(10 + index, for: pane) }
    let counts = bodyEvaluations(panes: panes, values: values) { values.set(42, for: panes[0]) }
    XCTAssertEqual(counts.cells[panes[0]], 1, "cell A did not redraw: the harness saw no change")
    XCTAssertEqual(counts.grid, 0, "the grid redrew")
    XCTAssertEqual(counts.cells.filter { $0.key != panes[0] }, [:], "other cells redrew")
  }

  /// A pane that gains its first value, or loses it, redraws only its own cell too.
  func testAPaneThatGainsOrLosesItsValueRedrawsOnlyItsOwnCell() {
    let panes = (0..<8).map { _ in UUID() }
    let values = KeyedObservable<UUID, Int>()
    values.set(7, for: panes[1])
    let gained = bodyEvaluations(panes: panes, values: values) { values.set(42, for: panes[0]) }
    XCTAssertEqual(gained.cells, [panes[0]: 1])
    XCTAssertEqual(gained.grid, 0)
    let lost = bodyEvaluations(panes: panes, values: values) { values.set(nil, for: panes[1]) }
    XCTAssertEqual(lost.cells, [panes[1]: 1])
    XCTAssertEqual(lost.grid, 0)
  }
}
