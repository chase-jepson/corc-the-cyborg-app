import AgentStateCore
import CommandOSShell
import Foundation
@testable import OrchestrationCore
import SessionAllocation
import SessionPaneCore
import XCTest

/// "Don't Rotate This Session" in memory (review-i1a LOW-5): read from the saved sessions, closed when
/// they can't be read, carried to the new agent a relaunch makes.
final class RotationOptOutsTests: XCTestCase {
  private static let project = ProjectContext(name: "demo", url: URL(fileURLWithPath: "/private/tmp/demo"))

  private func entry(optOut: Bool) -> AgentSessionDescriptor {
    AgentSessionDescriptor(id: UUID(), subscription: .claudePersonal, model: "opus", project: Self.project)
      .settingRotationOptOut(optOut)
  }

  func testTheSavedOptOutsAreRead() {
    let mine = entry(optOut: true)
    let other = entry(optOut: false)
    let optOuts = RotationOptOuts.reading { [mine, other] }
    XCTAssertTrue(optOuts.contains(mine.agentID))
    XCTAssertFalse(optOuts.contains(other.agentID))
    XCTAssertNil(optOuts.unreadable)
  }

  /// ⟲ Saved sessions that can't be read — or that haven't been read yet — opt every agent out.
  func testAnUnreadableFileOptsEveryAgentOut() {
    struct Corrupt: Error {}
    let optOuts = RotationOptOuts.reading { throw Corrupt() }
    XCTAssertTrue(optOuts.contains(AgentID()))
    XCTAssertNotNil(optOuts.unreadable)
    XCTAssertTrue(optOuts.setting(false, agent: AgentID()).contains(AgentID()), "still closed")
    XCTAssertTrue(RotationOptOuts.notReadYet.contains(AgentID()))
  }

  /// ⟲ A relaunch that makes a new agent of an opted-out entry carries the opt-out; another's is untouched.
  func testANewAgentFromAnOptedOutEntryKeepsTheOptOut() {
    let opted = entry(optOut: true)
    let free = entry(optOut: false)
    let fresh = AgentID()
    let optOuts = RotationOptOuts.reading { [opted, free] }
    XCTAssertTrue(optOuts.carrying(from: opted.agentID, to: fresh).contains(fresh))
    XCTAssertFalse(optOuts.carrying(from: free.agentID, to: fresh).contains(fresh))
    XCTAssertFalse(optOuts.setting(false, agent: opted.agentID).contains(opted.agentID))
  }
}
