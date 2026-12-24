import Foundation
import SessionAllocation

/// A typed question: the bubble's text, trimmed, with control characters removed and its length capped.
/// Never empty: the bubble sends nothing for an empty field.
public struct CorcQuestion: Sendable, Equatable {
  public static let maximumLength = 500

  public let text: String

  public init?(_ typed: String) {
    let clean = CorcText.withoutControlCharacters(typed, keepingNewlines: false)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !clean.isEmpty else { return nil }
    text = String(clean.prefix(Self.maximumLength))
  }
}

/// What Corc shows for one question. An answer never carries an action: the only buttons are Help
/// topics from the catalog (`topicIDs`, at most three).
public enum CorcAnswer: Sendable, Equatable {
  /// A model answered. `reply.text` still holds neutral pane tokens ("pane 2"): the App swaps its own
  /// names in only when it shows it (`CorcPaneNames.swapped`).
  case answered(CorcReply, by: Provider)
  /// The local Help lookup answered, and why there was no model call.
  case helpPages(CorcLookupReason, topicIDs: [String])
  /// The account the call ran on is signed out.
  case signedOut(Provider, topicIDs: [String])
  /// The call failed: a timeout, bad output, a fence kill, a work folder Corc cannot use.
  case failed(topicIDs: [String])
  /// The bubble closed, or a newer question replaced this one.
  case cancelled

  /// Corc's words for this outcome, in order (the answer's own text is `reply.text`).
  public var words: [String] {
    switch self {
    case .answered: []
    case .helpPages(let reason, let ids): reason.words(hasTopics: !ids.isEmpty)
    case .signedOut(let provider, _): [CorcAnswerWords.signedOut(provider), CorcAnswerWords.signIn]
    case .failed: [CorcAnswerWords.failed]
    case .cancelled: []
    }
  }

  /// The Help topic buttons, in order.
  public var topicIDs: [String] {
    switch self {
    case .answered(let reply, _): reply.topicIDs
    case .helpPages(_, let ids), .signedOut(_, let ids), .failed(let ids): ids
    case .cancelled: []
    }
  }
}

/// Why the local Help lookup answered instead of a model.
public enum CorcLookupReason: Sendable, Equatable {
  /// No account is ready or unknown.
  case noModel
  /// Every ready or unknown account is at its own usage limit.
  case atLimit
  /// The running Codex version has no checked Corc list.
  case codexNotChecked
  /// Codex is off for Corc (the Playbooks Codex switch in code, read through the seam), a Codex
  /// account could answer, and no Claude account can.
  case codexOff

  /// The words, in order. With no Help topic to show, the first line does not promise pages.
  public func words(hasTopics: Bool) -> [String] {
    let pages = hasTopics ? " " + CorcAnswerWords.pagesMatch : ""
    switch self {
    case .noModel: return [CorcAnswerWords.noModel + pages, CorcAnswerWords.signIn]
    case .atLimit: return [CorcAnswerWords.atLimit + pages]
    case .codexNotChecked: return [CorcAnswerWords.codexNotChecked + pages]
    case .codexOff: return [CorcAnswerWords.codexOff + pages]
    }
  }
}

/// A model's reply after the clean-up (`CorcReplyParser`).
public struct CorcReply: Sendable, Equatable {
  public let text: String
  /// From the reply's `Help:` line, catalog ids only; the ranking's best topics when it named none.
  public let topicIDs: [String]

  public init(text: String, topicIDs: [String]) {
    self.text = text
    self.topicIDs = topicIDs
  }
}

/// Every word Corc shows for an answer that is not the model's own text (voice guide: plain, never a
/// toad touch in an error). On Chase's review list (CT-217 on).
public enum CorcAnswerWords {
  public static let noModel = "No model is signed in."
  public static let atLimit = "Every signed-in account is at its usage limit."
  public static let codexNotChecked = "I can't use this Codex version yet."
  public static let codexOff = "I can't use Codex for answers yet."
  /// Follows the first line of a lookup that shows Help topics.
  public static let pagesMatch = "These Help pages match:"
  public static let signIn = "Sign in to Claude or Codex for typed answers."
  public static let failed = "That did not work. Try again in a moment."

  /// The sign-in words the app already shows for a signed-out provider (`AccountReadiness.reason`).
  public static func signedOut(_ provider: Provider) -> String {
    (AccountReadiness.signedOut.reason(for: provider) ?? "") + "."
  }
}
