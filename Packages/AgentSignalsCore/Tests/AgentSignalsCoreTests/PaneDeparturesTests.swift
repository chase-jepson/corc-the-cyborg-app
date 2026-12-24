import Foundation
import XCTest

@testable import AgentSignalsCore

/// review-f1 B3, review-f4 N2 — a pane's input lock, banners and badges go when it leaves for good: a
/// closed or replaced pane at once, a retiring predecessor only once the launcher has ended it.
final class PaneDeparturesTests: XCTestCase {
  private let a = UUID()
  private let b = UUID()

  /// ⟲ A closed pane stops being watched and is gone at once; a pane still in the list stays.
  func testAClosedPaneIsGoneAtOnce() {
    var departures = PaneDepartures()
    let step = departures.look(watched: [a, b], live: [b], isRetiring: { _ in false })
    XCTAssertEqual(step.stopped, [a])
    XCTAssertEqual(step.gone, [a])
    XCTAssertEqual(departures.retiring, [])
    let next = departures.look(watched: [b], live: [b], isRetiring: { _ in false })
    XCTAssertEqual(next.stopped, [])
    XCTAssertEqual(next.gone, [], "a pane still in the list is never gone")
  }

  /// ⟲ A retiring predecessor stops being watched at once but keeps its lock and its banner until the
  /// launcher has ended it; then it is gone, once.
  func testARetiringPaneIsGoneOnlyOnceTheLauncherEndedIt() {
    var departures = PaneDepartures()
    var retiring: Set<UUID> = [a]
    let adopt = departures.look(watched: [a, b], live: [b], isRetiring: { retiring.contains($0) })
    XCTAssertEqual(adopt.stopped, [a])
    XCTAssertEqual(adopt.gone, [], "the predecessor lost its lock while the launcher still retires it")
    XCTAssertEqual(departures.retiring, [a])
    let meanwhile = departures.look(watched: [b], live: [b], isRetiring: { retiring.contains($0) })
    XCTAssertEqual(meanwhile.gone, [])
    retiring = []
    let ended = departures.look(watched: [b], live: [b], isRetiring: { retiring.contains($0) })
    XCTAssertEqual(ended.stopped, [])
    XCTAssertEqual(ended.gone, [a])
    XCTAssertEqual(departures.retiring, [])
    XCTAssertEqual(departures.look(watched: [b], live: [b], isRetiring: { _ in false }).gone, [], "gone twice")
  }

  /// A closed pane and a predecessor the launcher ended in the same look are both gone.
  func testAClosedPaneAndAnEndedPredecessorGoTogether() {
    var departures = PaneDepartures()
    _ = departures.look(watched: [a], live: [], isRetiring: { _ in true })
    let step = departures.look(watched: [b], live: [], isRetiring: { _ in false })
    XCTAssertEqual(step.stopped, [b])
    XCTAssertEqual(Set(step.gone), [a, b])
  }
}
