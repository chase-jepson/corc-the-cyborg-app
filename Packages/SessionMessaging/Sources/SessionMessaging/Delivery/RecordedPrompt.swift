import AgentStateCore
import Foundation

/// A prompt the recipient itself recorded (A11): Claude's `UserPromptSubmit.prompt` or a transcript user
/// record, a Codex rollout user message. The App's signals service makes one per prompt, with every
/// marker AgentSignalsCore found in the whole text, the pasted body included (S1 #11, `PromptMarkers`).
/// The same prompt seen from two sources counts once.
public struct RecordedPrompt: Sendable, Equatable {
  /// The agent and generation whose own record this is.
  public let recipient: AgentRef
  /// The 8–64 hex markers in the prompt text. A message is delivered when its wire id (the preface) and
  /// the attempt's body nonce (the body's frame) are both among them.
  public let markers: [String]
  /// Who wrote the prompt. Only a proven `.owner` prompt starts the loop guard over.
  public let origin: PromptOrigin
  public let recordedAt: Date

  public init(recipient: AgentRef, markers: [String], origin: PromptOrigin, recordedAt: Date) {
    self.recipient = recipient
    self.markers = markers
    self.origin = origin
    self.recordedAt = recordedAt
  }

  var wireIDs: Set<MessageWireID> { Set(markers.compactMap(MessageWireID.init)) }

  /// Holds this attempt's body nonce: the body arrived, not only the preface.
  func holdsBody(_ nonce: BodyNonce) -> Bool {
    markers.contains { $0.lowercased() == nonce.rawValue }
  }
}

/// Who wrote a recorded prompt, as the App proves it. A prompt that holds a message's wire id is that
/// message's turn whatever its origin.
public enum PromptOrigin: Sendable, Equatable {
  /// The owner sent it: I1b's keystroke tap saw real key, paste or drop input in the pane since the last
  /// turn end, ending with the owner's own submitting Enter. Bytes the terminal makes on its own (CPR,
  /// DA and OSC replies, focus in/out, mouse reports) and Corc's own injector writes never count.
  case owner
  /// One of Corc's rotation writes: the successor's kickoff, the handoff request, "Continue".
  case automation
  /// Anything else — a scheduled or hook-made prompt, or an origin the App can't prove. It never starts
  /// the loop guard over.
  case other
}

/// What one typing attempt left in the recipient's record when it arrived whole: the preface's wire id
/// and the body frame's nonce.
public struct DeliveryMarkers: Sendable, Equatable {
  public let wireID: MessageWireID
  public let bodyNonce: BodyNonce

  public init(wireID: MessageWireID, bodyNonce: BodyNonce) {
    self.wireID = wireID
    self.bodyNonce = bodyNonce
  }
}

/// Searches a recipient's own records for one attempt's markers: launch recovery and Retry ask before
/// anything is typed again (A11). The App implements it over the hook spool, the Claude transcript and
/// the Codex rollout; the marker matching is AgentSignalsCore's.
public protocol RecordedPromptSearching: Sendable {
  /// Whether a prompt that `recipient` recorded at or after `since` holds `markers`.
  func search(for markers: DeliveryMarkers, recordedBy recipient: AgentRef, since: Date) async -> PromptSearchResult
}

public enum PromptSearchResult: Sendable, Equatable {
  /// A prompt holds the wire id and the body nonce: delivered.
  case found(at: Date)
  /// A prompt holds the wire id without the body nonce: the body never arrived.
  case prefaceOnly(at: Date)
  case notFound
  /// The records could not be read (gone, unreadable). Nothing is typed again on a guess.
  case unavailable(String)
}
