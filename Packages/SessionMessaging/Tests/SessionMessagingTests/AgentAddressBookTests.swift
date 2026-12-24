import AgentStateCore
import Foundation
import XCTest

@testable import SessionMessaging

/// S2 #1: a recipient is named by its current name, a former name in this project, or its agent id;
/// same project only; a name two agents answer to is refused.
final class AgentAddressBookTests: XCTestCase {
  func testResolvesTheCurrentNameIgnoringCaseAndSpaces() throws {
    let bob = makeAgent("claude·personal·opus 2")
    let book = AgentAddressBook(project: bob.project, agents: [makeAgent("claude·personal·opus 1"), bob])

    XCTAssertEqual(try book.resolve("  Claude·Personal·Opus   2 ").get(), bob)
  }

  func testResolvesAFormerName() throws {
    let moved = makeAgent("codex·personal·sol 1", provider: .codex, formerNames: ["claude·personal·opus 2"])
    let book = AgentAddressBook(project: moved.project, agents: [makeAgent("claude·personal·opus 1"), moved])

    XCTAssertEqual(try book.resolve("claude·personal·opus 2").get(), moved)
  }

  func testResolvesTheAgentID() throws {
    let bob = makeAgent("claude·personal·opus 2")
    let book = AgentAddressBook(project: bob.project, agents: [bob])

    XCTAssertEqual(try book.resolve(bob.agentID.description.uppercased()).get(), bob)
  }

  func testRefusesANameTwoAgentsAnswerTo() {
    let moved = makeAgent("codex·personal·sol 1", provider: .codex, formerNames: ["claude·personal·opus 2"])
    let newcomer = makeAgent("claude·personal·opus 2")
    let book = AgentAddressBook(project: moved.project, agents: [moved, newcomer])

    let result = book.resolve("claude·personal·opus 2")

    XCTAssertEqual(
      result, .failure(.ambiguous("claude·personal·opus 2", candidates: ["codex·personal·sol 1", "claude·personal·opus 2"])))
  }

  func testAnAgentOfAnotherProjectCannotBeReached() {
    let here = makeAgent("claude·personal·opus 1")
    let elsewhere = makeAgent(
      "claude·personal·opus 2", projectRoot: URL(fileURLWithPath: "/private/tmp/commandos-messaging-tests/other"))
    let book = AgentAddressBook(project: here.project, agents: [here, elsewhere])

    XCTAssertEqual(book.resolve("claude·personal·opus 2"), .failure(.unknown("claude·personal·opus 2")))
    XCTAssertEqual(
      book.resolve(elsewhere.agentID.description), .failure(.unknown(elsewhere.agentID.description)))
    XCTAssertEqual(book.agents, [here])
  }

  func testRefusesAnEmptyOrUnknownAddress() {
    let book = AgentAddressBook(project: makeAgent("a").project, agents: [makeAgent("claude·personal·opus 1")])

    XCTAssertEqual(book.resolve("  "), .failure(.empty))
    XCTAssertEqual(book.resolve("nobody"), .failure(.unknown("nobody")))
  }

  /// A25: the ledger key is the descriptor's project root, never the folder the agent runs in, so an
  /// Own-copy agent shares its project's ledger and address book.
  func testAnOwnCopyAgentBelongsToItsProjectNotItsCopyFolder() throws {
    let copy = URL(fileURLWithPath: "/private/tmp/commandos-messaging-tests/copies/project-1", isDirectory: true)
    let main = makeAgent("claude·personal·opus 1")
    let ownCopy = makeAgent("claude·personal·opus 2", workingFolder: copy)

    XCTAssertEqual(ownCopy.project, ProjectKey(projectRoot: projectRoot))
    XCTAssertNotEqual(ownCopy.project, ProjectKey(projectRoot: copy))
    let book = AgentAddressBook(project: main.project, agents: [main, ownCopy])
    XCTAssertEqual(try book.resolve("claude·personal·opus 2").get(), ownCopy)
  }
}
