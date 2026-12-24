import AgentStateCore
import Foundation
import XCTest
@testable import SessionRotation

/// review-cx D2: the kickoff — and the CommandOS-built handoff it carries — names unconfirmed messages and
/// points at `read_messages` only when the successor launches with CommandOS's message tools. Without
/// them, that line would send it to the user's own same-named server, or to a tool it doesn't have.
final class KickoffMessageToolsTests: XCTestCase {
  private let message = UnconfirmedMessage(id: "7F3A91C2", sender: "claude·personal·opus 2", firstLine: "Status?")

  /// ⟲ A successor without the tools gets no message line and no wire id.
  func testASuccessorWithoutTheToolsGetsNoMessageLine() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.messages.setUnconfirmed([message])
    await fixture.launcher.setMessageTools(false)

    _ = await fixture.rotateFully()

    let kickoff = try await unwrap(await fixture.launcher.lastKickoff)
    XCTAssertFalse(kickoff.contains("read_messages"), kickoff)
    XCTAssertFalse(kickoff.contains("7F3A91C2"), kickoff)
    await expectEqual(
      await fixture.launcher.messageToolsAsked, [RotationTarget(account: RotationFixture.account, model: RotationFixture.model)])
  }

  /// ⟲ The CommandOS-built handoff of a full context drops its messages section too.
  func testABuiltHandoffForASuccessorWithoutTheToolsNamesNoMessages() async throws {
    let fixture = try await RotationFixture.make(
      collected: HandoffBuilderInput(entries: [TranscriptEntry(kind: .userPrompt, text: "Port the parser")]))
    await fixture.messages.setUnconfirmed([message])
    await fixture.launcher.setMessageTools(false)

    await fixture.coordinator.observe(fixture.observation(input: .contextExhausted, owner: .startFreshSession))
    _ = await fixture.coordinator.waitForRun()

    let saved = try await unwrap(await fixture.archive.handoffs.first)
    XCTAssertFalse(saved.contains("read_messages"), saved)
    XCTAssertFalse(saved.contains("7F3A91C2"), saved)
    let kickoff = try await unwrap(await fixture.launcher.lastKickoff)
    XCTAssertFalse(kickoff.contains("7F3A91C2"), kickoff)
  }

  /// ⟲ review-f3b MF-2: a delivered message in the transcript becomes a note with no tool in it, in the
  /// built handoff and so in the kickoff; the launcher is asked once, and the launch request says what
  /// the kickoff went by.
  func testADeliveredMessageInABuiltHandoffNamesNoTool() async throws {
    let fixture = try await RotationFixture.make(
      collected: HandoffBuilderInput(entries: [
        TranscriptEntry(kind: .userPrompt, text: "Port the parser"),
        TranscriptEntry(kind: .userPrompt, text: "Corc message 7F3A91C2 from claude·personal·opus 2:\nStatus?"),
      ]))
    await fixture.launcher.setMessageTools(false)

    await fixture.coordinator.observe(fixture.observation(input: .contextExhausted, owner: .startFreshSession))
    _ = await fixture.coordinator.waitForRun()

    let saved = try await unwrap(await fixture.archive.handoffs.first)
    XCTAssertFalse(saved.contains("read_messages"), saved)
    XCTAssertTrue(saved.contains(CommandOSHandoffBuilder.messageNoteWithoutTools), saved)
    let kickoff = try await unwrap(await fixture.launcher.lastKickoff)
    XCTAssertFalse(kickoff.contains("read_messages"), kickoff)
    await expectEqual(await fixture.launcher.messageToolsAsked.count, 1, "asked more than once in one run")
    await expectEqual(await fixture.launcher.requests.first?.expectsMessageTools, false)
  }

  /// ⟲ With the tools, the launch request says the kickoff went by them.
  func testTheLaunchRequestSaysTheKickoffExpectsTheTools() async throws {
    let fixture = try await RotationFixture.make()

    _ = await fixture.rotateFully()

    await expectEqual(await fixture.launcher.requests.first?.expectsMessageTools, true)
  }

  /// ⟲ review-f3b delta (LOW d): a successor without the tools is told so in one line — an agent-written
  /// handoff may still say "read_messages" in its own words. One with the tools is not.
  func testASuccessorWithoutTheToolsIsToldSo() async throws {
    let without = try await RotationFixture.make()
    await without.launcher.setMessageTools(false)
    _ = await without.rotateFully()
    let told = try await unwrap(await without.launcher.lastKickoff)
    XCTAssertTrue(told.contains(RotationTemplates.noMessageToolsLine), told)

    let with = try await RotationFixture.make()
    _ = await with.rotateFully()
    let untold = try await unwrap(await with.launcher.lastKickoff)
    XCTAssertFalse(untold.contains(RotationTemplates.noMessageToolsLine), untold)
  }

  /// With the tools, both still name each message by id and sender.
  func testASuccessorWithTheToolsKeepsTheMessageLine() async throws {
    let fixture = try await RotationFixture.make(
      collected: HandoffBuilderInput(entries: [TranscriptEntry(kind: .userPrompt, text: "Port the parser")]))
    await fixture.messages.setUnconfirmed([message])

    await fixture.coordinator.observe(fixture.observation(input: .contextExhausted, owner: .startFreshSession))
    _ = await fixture.coordinator.waitForRun()

    let saved = try await unwrap(await fixture.archive.handoffs.first)
    XCTAssertTrue(saved.contains("- 7F3A91C2 from claude·personal·opus 2"), saved)
    let kickoff = try await unwrap(await fixture.launcher.lastKickoff)
    XCTAssertTrue(kickoff.contains("Read them with the commandos read_messages tool"), kickoff)
  }
}
