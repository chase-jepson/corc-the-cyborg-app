import Foundation
import PlaybookCore
import XCTest

@testable import PlaybookRunner

/// Review PP8 (LOW-5 follow-up): when the CLI sent a report but the fence check did not pass, the
/// run's reason says what the check found. Only a change says the agent changed something; a check
/// that could not run says that. Either is still a fence breach: the playbook pauses, the copy is
/// kept, and the findings are not recorded.
final class FenceBreachReasonTests: XCTestCase {
  private static let changed = "The agent changed things it may only read, so its findings were not recorded."

  private func run(_ steps: FakeRunSteps) async throws -> PlaybookRunRecord {
    let key = FakeRunSteps.key
    let request = PlaybookRunRequest(
      key: key, project: URL(fileURLWithPath: key.repository), trigger: .runNow, slot: nil, dayKey: "1970-01-01",
      timeZone: TimeZone(identifier: "UTC")!)
    guard case .finished(let record) = await PlaybookRun.run(request, steps: steps, control: PlaybookRunControl()) else {
      XCTFail("the run did not finish")
      throw CancellationError()
    }
    return record
  }

  private var dirty: CopySnapshot {
    CopySnapshot(
      head: FakeRunSteps.copy.baseCommit, headBranch: FakeRunSteps.copy.branch, branchTip: FakeRunSteps.copy.baseCommit,
      changes: ["? notes.txt"], tagsDigest: "tags")
  }

  /// Codex's thread store as a snapshot sees it when every read fails the same way.
  private func codexStore(_ files: CodexThreadStore.StoreFiles) -> MemorySnapshot {
    MemorySnapshot(stores: [
      CodexThreadStore.snapshot(
        codexHome: "/private/tmp/commandos-test/home/.codex", folders: [FakeRunSteps.copy.path], files: files),
    ])
  }

  private static let unreadableStore = CodexThreadStore.StoreFiles(
    state: { _ in .unusable("Permission denied") }, copy: { _, _ in }, pause: { _ in })

  /// Every look at the store sees a new modification time, so each copy may be torn.
  private static func busyStore() -> CodexThreadStore.StoreFiles {
    let looks = Counter()
    return CodexThreadStore.StoreFiles(
      state: { _ in .file(inode: 7, size: 4_096, modified: looks.next()) }, copy: { _, _ in }, pause: { _ in })
  }

  private func assertBreach(
    _ record: PlaybookRunRecord, _ steps: FakeRunSteps, reason: String, file: StaticString = #filePath,
    line: UInt = #line
  ) {
    XCTAssertEqual(
      record.outcome, PlaybookRunOutcome(.failed(reason: reason), isFenceBreach: true), file: file, line: line)
    XCTAssertEqual(record.copy?.keptReason?.hasPrefix("Fence breach"), true, file: file, line: line)
    XCTAssertEqual(steps.states?.record(for: FakeRunSteps.key)?.mode, .paused(.fenceBreach), file: file, line: line)
    XCTAssertTrue(steps.savedLedgers.isEmpty, "findings were recorded", file: file, line: line)
  }

  /// ⟲ A change in the copy keeps the change text, word for word.
  func testAChangedCopySaysTheAgentChangedThings() async throws {
    let steps = FakeRunSteps(inspections: [FakeRunSteps.clean, dirty])
    assertBreach(try await run(steps), steps, reason: Self.changed)
  }

  /// ⟲ A write to an audit-only memory folder is a change too.
  func testAChangedMemoryFolderSaysTheAgentChangedThings() async throws {
    let steps = FakeRunSteps()
    let store = "/private/tmp/commandos-test/claude/projects/-private-tmp-x"
    steps.memory = [
      MemorySnapshot(stores: [.init(path: store, entries: nil)]),
      MemorySnapshot(stores: [.init(path: store, entries: ["a"])]),
    ]
    assertBreach(try await run(steps), steps, reason: Self.changed)
  }

  /// ⟲ Codex's thread store that cannot be read after the run: nothing was seen to change.
  func testAnUnreadableCodexStoreSaysItCouldNotBeChecked() async throws {
    let steps = FakeRunSteps()
    steps.memory = [MemorySnapshot(stores: []), codexStore(Self.unreadableStore)]
    let record = try await run(steps)

    assertBreach(
      record, steps,
      reason: "Corc could not check Codex's own history file, so it treated the run as unsafe and did not "
        + "record its findings.")
    XCTAssertEqual(record.fenceProblems, ["Codex's thread store could not be checked (state_5.sqlite): Permission denied"])
  }

  /// ⟲ Codex's thread store that kept changing while it was copied (Chase's own Codex sessions write
  /// it): the same, it could not be checked.
  func testABusyCodexStoreSaysItCouldNotBeChecked() async throws {
    let steps = FakeRunSteps()
    steps.memory = [MemorySnapshot(stores: []), codexStore(Self.busyStore())]
    let record = try await run(steps)

    assertBreach(
      record, steps,
      reason: "Corc could not check Codex's own history file, so it treated the run as unsafe and did not "
        + "record its findings.")
    XCTAssertEqual(
      record.fenceProblems, ["Codex's thread store could not be checked (state_5.sqlite): the store changed while it was copied"])
  }

  /// ⟲ A copy that cannot be checked after the run says so.
  func testACopyThatCannotBeCheckedSaysSo() async throws {
    let steps = FakeRunSteps()
    steps.inspectionsBeforeFailure = 1
    let record = try await run(steps)

    assertBreach(
      record, steps,
      reason: "Corc could not check the run's copy, so it treated the run as unsafe and did not record its findings.")
    XCTAssertEqual(record.fenceProblems, ["The copy could not be checked after the run: inspectCopy failed"])
  }

  /// ⟲ Neither could be checked: the reason names both.
  func testACopyAndAStoreThatCannotBeCheckedNameBoth() async throws {
    let steps = FakeRunSteps()
    steps.inspectionsBeforeFailure = 1
    steps.memory = [MemorySnapshot(stores: []), codexStore(Self.unreadableStore)]

    assertBreach(
      try await run(steps), steps,
      reason: "Corc could not check the run's copy or Codex's own history file, so it treated the run as unsafe "
        + "and did not record its findings.")
  }

  /// ⟲ A change seen anywhere decides the text, whatever else could not be checked.
  func testAChangeBesideAnUncheckedStoreSaysTheAgentChangedThings() async throws {
    let steps = FakeRunSteps(inspections: [FakeRunSteps.clean, dirty])
    steps.memory = [MemorySnapshot(stores: []), codexStore(Self.unreadableStore)]

    assertBreach(try await run(steps), steps, reason: Self.changed)
  }
}

/// Counts up from 1, one step per call, from any thread.
private final class Counter: @unchecked Sendable {
  private let lock = NSLock()
  private var value: Int64 = 0

  func next() -> Int64 {
    lock.withLock {
      value += 1
      return value
    }
  }
}
