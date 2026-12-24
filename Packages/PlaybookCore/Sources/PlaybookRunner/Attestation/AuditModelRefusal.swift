import Foundation

/// Watches an audit CLI's stdout for the CLI saying the model the run asked for does not exist: a
/// typo, or a retired model (Chase's ruling R18, 2026-10-02). The run then ends "Model not found" and
/// pauses its playbook; it is no fence breach. It only looks: it never stops the CLI, which ends on its
/// own. Only these shapes count, never a failure in general:
///
/// - Claude: an `assistant` event whose `error` is `model_not_found`. That field is the CLI's own,
///   set for the API's 404 on a model ("There's an issue with the selected model (…). It may not exist
///   or you may not have access to it."). Read from Claude Code 2.1.287's code, not yet seen live.
///   The name is the one the run asked for. A name Claude does not know at all comes back as asked in
///   its init instead, and a fallback for a model not found is a `model_fallback` event: the watcher
///   stops both (`ClaudeStreamViolation.unknownModel`).
/// - Codex: an `error` event, or a `turn.failed` event's `error`, whose message is the API's 400
///   `invalid_request_error` "The '<model>' model is not supported when using Codex with a ChatGPT
///   account." (live, PP9 C7, codex-cli 0.157.1, model `luna`). The name is the one in the message.
///   The "Model metadata for `<model>` not found" error item before it is not one: a new model that
///   the account's model list does not have yet gets it too, and runs.
///
/// What an agent writes (its messages, a command's output) never counts: it is inside an item or a
/// message's content, never in these fields.
final class AuditModelRefusalWatch: @unchecked Sendable {
  private enum Shape {
    case claude(requested: String)
    case codex
  }

  /// The words a line must hold before it is parsed at all: most lines hold neither.
  static let claudeMarker = Data("model_not_found".utf8)
  static let codexMarker = Data("model is not supported when using Codex".utf8)
  static let claudeError = "model_not_found"
  static let codexPrefix = "The '"
  static let codexSuffix = "' model is not supported when using Codex with a ChatGPT account."

  private let shape: Shape
  private let lock = NSLock()
  private var first: String?

  init(_ attestation: AuditAttestation) {
    switch attestation {
    case .claudeInit(let expectation): shape = .claude(requested: expectation.model)
    case .codexEvents: shape = .codex
    }
  }

  /// The model the CLI refused first; nil while it refused none.
  var refusedModel: String? { lock.withLock { first } }

  /// One stdout line, as the agent log gets it. Called on the run's thread.
  func observe(_ line: Data) {
    guard lock.withLock({ first == nil }), let model = refusedModel(in: line) else { return }
    lock.withLock { first = model }
  }

  private func refusedModel(in line: Data) -> String? {
    switch shape {
    case .claude(let requested):
      guard line.range(of: Self.claudeMarker) != nil, let event = Self.object(line) else { return nil }
      return Self.claudeRefusesModel(event) ? requested : nil
    case .codex:
      guard line.range(of: Self.codexMarker) != nil, let event = Self.object(line) else { return nil }
      return Self.codexRefusedModel(event)
    }
  }

  /// Claude's own error field on an assistant event, never its content.
  static func claudeRefusesModel(_ event: [String: Any]) -> Bool {
    event["type"] as? String == "assistant" && event["error"] as? String == claudeError
  }

  /// The model in Codex's 400 refusal, from an `error` event or a `turn.failed` event; nil for any
  /// other event, status, error type or message.
  static func codexRefusedModel(_ event: [String: Any]) -> String? {
    let message: Any? =
      switch event["type"] as? String {
      case "error": event["message"]
      case "turn.failed": (event["error"] as? [String: Any])?["message"]
      default: nil
      }
    guard let text = message as? String, let envelope = object(Data(text.utf8)), envelope["type"] as? String == "error",
      envelope["status"] as? Int == 400, let error = envelope["error"] as? [String: Any],
      error["type"] as? String == "invalid_request_error", let detail = error["message"] as? String,
      detail.hasPrefix(codexPrefix), detail.hasSuffix(codexSuffix)
    else { return nil }
    let model = String(detail.dropFirst(codexPrefix.count).dropLast(codexSuffix.count))
    // Only a name a run could have asked for: a plain model name (an overlap of the two ends is none).
    return AuditModelName.problem(model) == nil ? model : nil
  }

  private static func object(_ data: Data) -> [String: Any]? {
    (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
  }
}
