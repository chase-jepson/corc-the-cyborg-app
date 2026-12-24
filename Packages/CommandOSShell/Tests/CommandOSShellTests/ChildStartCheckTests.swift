#if DEBUG
import Foundation
import XCTest

@testable import CommandOSShell

/// The CX0 reviews: a Debug run's check before each child. Installed, it runs before the bounded runner spawns and can
/// refuse the child; with none installed nothing runs.
final class ChildStartCheckTests: XCTestCase {
  override func tearDown() {
    ChildStartCheck.install(nil)
    super.tearDown()
  }

  private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func add() { lock.withLock { value += 1 } }
    var count: Int { lock.withLock { value } }
  }

  private static func spec() -> BoundedProcessSpec {
    BoundedProcessSpec(
      executableURL: URL(fileURLWithPath: "/usr/bin/true"), arguments: [], environment: [:],
      workingDirectory: URL(fileURLWithPath: "/private/tmp", isDirectory: true), standardInput: Data(),
      inputEnd: .afterInput, timeout: 10, killGrace: 0.5, stdoutLimit: 1_024, stderrLimit: 1_024)
  }

  private static func run() -> BoundedProcessResult {
    BoundedProcess().runBlocking(spec(), control: BoundedProcessControl(), hooks: BoundedProcessHooks())
  }

  /// ⟲ Each spawn of the bounded runner runs the check first, told the program and its folder; after `install(nil)`
  /// none does.
  func testTheBoundedRunnerRunsTheCheckBeforeEachChild() {
    let counter = Counter()
    ChildStartCheck.install { executable, folder in
      XCTAssertEqual(executable, "/usr/bin/true")
      XCTAssertEqual(folder, "/private/tmp")
      counter.add()
    }
    XCTAssertEqual(Self.run().exitStatus, 0)
    XCTAssertEqual(counter.count, 1)
    _ = Self.run()
    XCTAssertEqual(counter.count, 2)
    ChildStartCheck.install(nil)
    _ = Self.run()
    XCTAssertEqual(counter.count, 2)
  }

  /// ⟲ A refusal starts no child: the run reads as one that did not start.
  func testARefusalStartsNoChild() {
    ChildStartCheck.install { _, _ in throw ChildStartCheck.Refusal("not here") }
    XCTAssertTrue(Self.run().launchFailed)
    XCTAssertEqual(ChildStartCheck.Refusal("not here").localizedDescription, "not here", "the words reach the views")
  }
}
#endif
