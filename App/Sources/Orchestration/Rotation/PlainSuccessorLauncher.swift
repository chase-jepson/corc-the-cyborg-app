import AgentStateCore
import Foundation
import SessionRotation

/// I1c's launcher as the rotation uses it: a launch that fails says why in the launcher's own plain
/// words (`AgentLauncher.message(for:)`). The rollback takes a `LocalizedError`'s text (SessionRotation),
/// but several launch errors (`AgentLaunchError`, `SessionRegistryError`) are not localized: the
/// launcher's message covers them too.
struct PlainSuccessorLauncher: SuccessorLauncher {
  let launcher: AgentLauncher

  struct Failure: Error, LocalizedError {
    let message: String

    var errorDescription: String? { message }
  }

  func launch(_ request: SuccessorLaunchRequest) async throws -> SuccessorHandle {
    do {
      return try await launcher.launch(request)
    } catch {
      let message = launcher.message(for: error).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
      throw Failure(message: message)
    }
  }

  /// The launcher's up-front refusal (a Codex folder its config does not trust), asked before the
  /// rotation holds or types anything (C0b delta 9).
  func launchRefusal(for target: RotationTarget, replacing predecessor: AgentRef) async -> String? {
    await launcher.launchRefusal(for: target, replacing: predecessor)
  }

  /// Whether the successor gets the message tools, asked before its kickoff names any message (D2).
  func launchesWithMessageTools(for target: RotationTarget, replacing predecessor: AgentRef) async -> Bool {
    await launcher.launchesWithMessageTools(for: target, replacing: predecessor)
  }

  /// The successor's folder, for the kickoff's words about the processes the mark stops (headed-89 U8).
  func launchFolder(replacing predecessor: AgentRef) async -> String? {
    await launcher.launchFolder(replacing: predecessor)
  }

  func boundConversation(of successor: SuccessorHandle) async -> ConversationID? {
    await launcher.boundConversation(of: successor)
  }

  func adopt(_ successor: SuccessorHandle, replacing predecessor: AgentRef) async -> AdoptOutcome {
    await launcher.adopt(successor, replacing: predecessor)
  }

  func discard(_ paneID: UUID) async -> Bool {
    await launcher.discard(paneID)
  }
}
