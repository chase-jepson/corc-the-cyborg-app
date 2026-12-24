import AgentSignalsCore
import Foundation
import SessionMessaging

/// One delivery attempt as the pane's injector types it (core-three F2 #2, §16 "Framed bodies"). The
/// order is fixed: `PromptSanitizer.sanitizeBody` → `PromptBody.framing` with the attempt's body nonce
/// (SessionMessaging owns it; its typing record holds it) → `PromptLine.messagePreface` (AgentSignalsCore
/// is the only preface builder) → `PromptInjection.make`. Pure.
public enum MessageWrite {
  /// The write for `attempt`. Deliver Now's write kind overrides only the typing rule and an open breaker
  /// (PF9); the verdict keeps every other hold.
  public static func make(for attempt: MessageAttempt, deliverNow: Bool) -> Result<AutomationWrite, MessageWriteProblem> {
    let sanitized: SanitizedText
    switch PromptSanitizer.sanitizeBody(attempt.body) {
    case .success(let text): sanitized = text
    case .failure(let error): return .failure(.body(String(describing: error)))
    }
    let body: PromptBody
    switch PromptBody.framing(sanitized, nonce: attempt.bodyNonce.rawValue) {
    case .success(let framed): body = framed
    case .failure(let error): return .failure(.body(String(describing: error)))
    }
    let line: PromptLine
    switch PromptLine.messagePreface(id: attempt.wireID.display, sender: attempt.senderName) {
    case .success(let made): line = made
    case .failure(let error): return .failure(.preface(String(describing: error)))
    }
    switch PromptInjection.make(line: line, body: body) {
    case .success(let injection):
      return .success(AutomationWrite(kind: deliverNow ? .deliverNow : .message, injection: injection))
    case .failure(let error):
      return .failure(.preface(String(describing: error)))
    }
  }

  /// What the injector's outcome means for the ledger (the SessionMessaging injector contract):
  /// - nothing written → `notWritten`: the message waits again;
  /// - bytes went in but no Enter → `enterWithheld`: not confirmed, never re-typed on its own; the reason's
  ///   sentence and its `WithholdCode` go into the ledger's event (lane-paste R3), and when the screen rule
  ///   held it, its last look's facts (`ScreenLook`, lane-prec);
  /// - the Enter went in, recorded or not → `submitted`: only the recipient's own record of the prompt,
  ///   holding the wire id and the body nonce, makes it delivered (A11).
  public static func injectionResult(of outcome: AutomationWriteOutcome) -> InjectionResult {
    switch outcome {
    case .notWritten(let reason): .notWritten(reason)
    case .uncertain(let reason, enterSent: false, let look):
      .enterWithheld(reason, code: WithholdCode.of(reason).rawValue, look: look.map(withheldLook))
    case .recorded, .uncertain(_, enterSent: true, _): .submitted
    }
  }

  /// A screen look as the ledger keeps it: its facts by name.
  static func withheldLook(_ look: ScreenLook) -> WithheldLook {
    let facts = look.facts
    return WithheldLook(numbers: facts.numbers, flags: facts.flags, words: facts.words)
  }
}

/// Why an attempt could not be composed. Nothing is written for it.
public enum MessageWriteProblem: Error, Sendable, Equatable, CustomStringConvertible {
  case body(String)
  case preface(String)

  public var description: String {
    switch self {
    case .body(let detail): "Corc couldn't prepare the message text (\(detail))."
    case .preface(let detail): "Corc couldn't prepare the message note (\(detail))."
    }
  }
}
