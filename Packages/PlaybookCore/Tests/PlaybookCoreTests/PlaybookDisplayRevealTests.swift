import Foundation
import PlaybookCore
import XCTest

/// Plan §3.11 — a notification click opens the Playbooks window at its run. The window takes the
/// request; a run the list does not show yet waits for a scan newer than the request. The route drops
/// a request no window took after a short time (`revealLifetime`), which must not cancel one the
/// window already took and waits on (a slow cold launch: the first scan can take longer).
final class PlaybookDisplayRevealTests: XCTestCase {
  private let t0 = Date(timeIntervalSince1970: 1_790_000_000)
  private var t1: Date { t0.addingTimeInterval(30) }

  private func step(
    requested: String?, waiting: PlaybookRevealWait<String>?, listed: Set<String> = [], lastScanned: Date?
  ) -> PlaybookRevealStep<String> {
    PlaybookReveal.step(requested: requested, waiting: waiting, isListed: listed.contains, lastScanned: lastScanned)
  }

  func testNothingAskedDoesNothing() {
    XCTAssertEqual(step(requested: nil, waiting: nil, lastScanned: t0), .idle)
  }

  func testAListedRunIsShown() {
    XCTAssertEqual(step(requested: "r1", waiting: nil, listed: ["r1"], lastScanned: t0), .show("r1"))
  }

  /// An unlisted run is taken: the window waits for a scan newer than the last one.
  func testAnUnlistedRunWaitsForANewerScan() {
    XCTAssertEqual(step(requested: "r1", waiting: nil, lastScanned: t0), .wait("r1", since: t0))
    let waiting = PlaybookRevealWait(run: "r1", lastScanned: t0)
    XCTAssertEqual(step(requested: "r1", waiting: waiting, lastScanned: t0), .keepWaiting)
    XCTAssertEqual(step(requested: "r1", waiting: waiting, listed: ["r1"], lastScanned: t1), .show("r1"))
    XCTAssertEqual(step(requested: "r1", waiting: waiting, lastScanned: t1), .drop)
  }

  /// ⟲ The route's timer cleared the request, but the window had taken it: it keeps waiting, and the
  /// run is shown when the scan lists it — not the first playbook.
  func testATakenRequestOutlivesTheRoutesTimer() {
    let waiting = PlaybookRevealWait(run: "r1", lastScanned: nil)
    XCTAssertEqual(step(requested: nil, waiting: waiting, lastScanned: nil), .keepWaiting)
    XCTAssertEqual(step(requested: nil, waiting: waiting, listed: ["r1"], lastScanned: t1), .show("r1"))
    XCTAssertEqual(step(requested: nil, waiting: waiting, lastScanned: t1), .drop)
  }

  /// A new click replaces the run being waited on.
  func testANewRequestReplacesTheWait() {
    let waiting = PlaybookRevealWait(run: "r1", lastScanned: t0)
    XCTAssertEqual(step(requested: "r2", waiting: waiting, lastScanned: t0), .wait("r2", since: t0))
  }

  /// ⟲ The user picked a row while a reveal was pending: their pick wins, and the late reveal is
  /// dropped instead of moving the selection away.
  func testAUserPickCancelsAPendingReveal() {
    let waiting = PlaybookRevealWait(run: "r1", lastScanned: t0)
    XCTAssertEqual(PlaybookReveal.afterUserSelection(requested: nil, waiting: waiting), .drop)
    XCTAssertEqual(PlaybookReveal.afterUserSelection(requested: "r1", waiting: waiting), .drop)
    XCTAssertEqual(PlaybookReveal.afterUserSelection(requested: "r1", waiting: nil), .drop)
    XCTAssertEqual(PlaybookReveal.afterUserSelection(requested: String?.none, waiting: nil), .idle)
  }
}
