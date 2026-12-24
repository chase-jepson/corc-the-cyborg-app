import Foundation
import XCTest

@testable import SessionPaneCore

final class ResizeDebouncerTests: XCTestCase {
  private let quiet: TimeInterval = 0.05
  private let queue = DispatchQueue(label: "ResizeDebouncerTests")

  private final class Sent: @unchecked Sendable {
    private let lock = NSLock()
    private var sizes: [PaneSize] = []
    func append(_ size: PaneSize) { lock.lock(); sizes.append(size); lock.unlock() }
    var all: [PaneSize] { lock.lock(); defer { lock.unlock() }; return sizes }
  }

  private func settle() { queue.sync {}; usleep(useconds_t(quiet * 4 * 1_000_000)); queue.sync {} }

  /// A divider drag delivers a size per tick; the child must get ONE resize, the last size.
  func testABurstSendsOnlyTheLastSize() {
    let sent = Sent()
    let debouncer = ResizeDebouncer(quietPeriod: quiet, queue: queue) { sent.append($0) }
    for columns in 60..<82 {
      queue.sync { debouncer.request(PaneSize(rows: 24, columns: UInt16(columns))) }
    }
    settle()
    XCTAssertEqual(sent.all, [PaneSize(rows: 24, columns: 81)])
  }

  func testSizesSeparatedByAQuietPeriodAreBothSent() {
    let sent = Sent()
    let debouncer = ResizeDebouncer(quietPeriod: quiet, queue: queue) { sent.append($0) }
    queue.sync { debouncer.request(PaneSize(rows: 24, columns: 80)) }
    settle()
    queue.sync { debouncer.request(PaneSize(rows: 30, columns: 90)) }
    settle()
    XCTAssertEqual(sent.all, [PaneSize(rows: 24, columns: 80), PaneSize(rows: 30, columns: 90)])
  }

  /// Ending a burst on the size the child already has sends nothing (no needless SIGWINCH).
  func testASizeTheChildAlreadyHasIsNotSentAgain() {
    let sent = Sent()
    let debouncer = ResizeDebouncer(quietPeriod: quiet, queue: queue) { sent.append($0) }
    queue.sync { debouncer.request(PaneSize(rows: 24, columns: 80)) }
    settle()
    queue.sync {
      debouncer.request(PaneSize(rows: 24, columns: 70))
      debouncer.request(PaneSize(rows: 24, columns: 80))
    }
    settle()
    XCTAssertEqual(sent.all, [PaneSize(rows: 24, columns: 80)])
  }

  private struct ResizeFailed: Error {}

  /// A resize that failed never reached the child, so asking for the same size again must retry it.
  func testAFailedResizeIsRetriedForTheSameSize() {
    let sent = Sent()
    let failsFirst = Sent()
    let debouncer = ResizeDebouncer(quietPeriod: quiet, queue: queue) { size in
      sent.append(size)
      if failsFirst.all.isEmpty {
        failsFirst.append(size)
        throw ResizeFailed()
      }
    }
    queue.sync { debouncer.request(PaneSize(rows: 24, columns: 80)) }
    settle()
    queue.sync { debouncer.request(PaneSize(rows: 24, columns: 80)) }
    settle()
    XCTAssertEqual(sent.all, [PaneSize(rows: 24, columns: 80), PaneSize(rows: 24, columns: 80)])
  }

  // A layout pass can hand a terminal a tiny size for a moment (a new window's first layout squeezed
  // the sessions column to 2 columns); the child must never hear it — zsh redrew its prompt two
  // letters per line, and an agent's screen would be garbled the same way.
  private let minimum = PaneSize(rows: 2, columns: 8)

  func testASizeBelowTheMinimumIsNeverSent() {
    let sent = Sent()
    let debouncer = ResizeDebouncer(quietPeriod: quiet, queue: queue, minimum: minimum) { sent.append($0) }
    queue.sync {
      debouncer.request(PaneSize(rows: 24, columns: 2))
      debouncer.request(PaneSize(rows: 1, columns: 80))
    }
    settle()
    XCTAssertEqual(sent.all, [])
  }

  func testATinySizeDoesNotCancelTheRealSizeBeforeIt() {
    let sent = Sent()
    let debouncer = ResizeDebouncer(quietPeriod: quiet, queue: queue, minimum: minimum) { sent.append($0) }
    queue.sync {
      debouncer.request(PaneSize(rows: 24, columns: 80))
      debouncer.request(PaneSize(rows: 24, columns: 2))
    }
    settle()
    XCTAssertEqual(sent.all, [PaneSize(rows: 24, columns: 80)])
  }

  func testTheMinimumItselfIsSent() {
    let sent = Sent()
    let debouncer = ResizeDebouncer(quietPeriod: quiet, queue: queue, minimum: minimum) { sent.append($0) }
    queue.sync { debouncer.request(PaneSize(rows: 2, columns: 8)) }
    settle()
    XCTAssertEqual(sent.all, [PaneSize(rows: 2, columns: 8)])
  }
}
