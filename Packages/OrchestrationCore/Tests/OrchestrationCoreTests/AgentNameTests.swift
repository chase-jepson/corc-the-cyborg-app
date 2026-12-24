import CommandOSShell
import Foundation
import SessionAllocation
import SessionPaneCore
import XCTest

@testable import OrchestrationCore

/// Two agents of one kind in one project had the same name, so their headers and "waiting on you"
/// banners could not be told apart (QA 2026-09-30). The second one is now "… 2".
final class AgentNameTests: XCTestCase {
  private let project = ProjectContext(name: "demo", url: URL(fileURLWithPath: "/private/tmp/demo"))
  private let other = ProjectContext(name: "other", url: URL(fileURLWithPath: "/private/tmp/other"))

  private func record(
    _ ordinal: Int, subscription: Subscription = .claudePersonal, model: String = "opus", project: ProjectContext? = nil,
    id: UUID = UUID()
  ) -> AgentSessionRecord {
    AgentSessionRecord(
      id: id, subscription: subscription, model: model, project: project ?? self.project, nameOrdinal: ordinal)
  }

  func testTheFirstAgentOfAKindHasNoNumber() {
    XCTAssertEqual(AgentName.label(subscription: .claudePersonal, model: "opus", ordinal: 1), "claude·personal·opus")
  }

  func testLaterAgentsOfTheSameKindAreNumbered() {
    XCTAssertEqual(AgentName.label(subscription: .claudePersonal, model: "opus", ordinal: 2), "claude·personal·opus 2")
    XCTAssertEqual(AgentName.label(subscription: .codexWork, model: "sol", ordinal: 3), "codex·work·sol 3")
  }

  func testANewAgentTakesTheLowestFreeNumber() {
    XCTAssertEqual(AgentName.ordinal(preferred: nil, taken: []), 1)
    XCTAssertEqual(AgentName.ordinal(preferred: nil, taken: [1]), 2)
    XCTAssertEqual(AgentName.ordinal(preferred: nil, taken: [1, 3]), 2)
    XCTAssertEqual(AgentName.ordinal(preferred: nil, taken: [2]), 1)
  }

  /// A relaunched agent keeps its name, unless another agent took it meanwhile.
  func testARelaunchKeepsItsNumberWhileItIsFree() {
    XCTAssertEqual(AgentName.ordinal(preferred: 3, taken: [1]), 3)
    XCTAssertEqual(AgentName.ordinal(preferred: 1, taken: [1, 2]), 3)
    XCTAssertEqual(AgentName.ordinal(preferred: 0, taken: []), 1, "never a number below 1")
  }

  /// Only agents of the same kind (account and model) in the same project share a name's numbers; the
  /// pane a relaunch replaces gives its number up.
  func testTakenNumbersCountOnlyTheSameKindInTheSameProject() {
    let replaced = UUID()
    let records = [
      record(1), record(4, id: replaced),
      record(2, model: "haiku"), record(3, subscription: .claudeWork), record(5, subscription: .codexPersonal),
      record(6, project: other),
    ]
    let taken = AgentName.takenOrdinals(
      subscription: .claudePersonal, model: "opus", projectID: project.id, among: records, excluding: [replaced])
    XCTAssertEqual(taken, [1])
  }

  func testARecordIsNamedByItsNumberAndSavesIt() {
    let second = record(2)
    XCTAssertEqual(second.name, "claude·personal·opus 2")
    XCTAssertEqual(second.descriptor.nameOrdinal, 2)
    XCTAssertEqual(second.with(conversation: nil).nameOrdinal, 2)
  }

  func testASavedSessionIsNamedByItsNumber() {
    let saved = AgentSessionDescriptor(
      id: UUID(), subscription: .claudePersonal, model: "opus", project: project, nameOrdinal: 2)
    XCTAssertEqual(AgentName.label(of: saved), "claude·personal·opus 2")
    let older = AgentSessionDescriptor(id: UUID(), subscription: .claudePersonal, model: "opus", project: project)
    XCTAssertEqual(AgentName.label(of: older), "claude·personal·opus", "saved before numbers: no number")
  }
}
