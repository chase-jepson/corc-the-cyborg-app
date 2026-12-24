import Foundation
import SessionAllocation

/// Reads `claude auth status --json` (PP0 item 2). The exit code and the JSON must agree:
/// - exit 0, `loggedIn: true`, `authMethod: "claude.ai"` → `signedIn`
/// - exit 0, `loggedIn: true`, `authMethod: "api_key"` → `noSubscriptionSignIn`: an API key alone also
///   exits 0, so the exit code never proves a plan sign-in (A6). Never `signedOut`.
/// - exit 1, `loggedIn: false`, `authMethod: "none"` → `signedOut`
/// - anything else (another method, a mismatch, unreadable output) → `unknown`
///
/// Only those two keys are decoded: the email, org and plan in the same reply are never kept.
public enum ClaudeSignInParser {
  private struct Status: Decodable {
    let loggedIn: Bool
    let authMethod: String
  }

  public static func signal(exitCode: Int32, stdout: Data) -> SignInSignal {
    guard let status = try? JSONDecoder().decode(Status.self, from: stdout) else { return .unknown }
    switch (exitCode, status.loggedIn, status.authMethod) {
    case (0, true, "claude.ai"): return .signedIn
    case (0, true, "api_key"): return .noSubscriptionSignIn
    case (1, false, "none"): return .signedOut
    default: return .unknown
    }
  }
}

/// Reads `codex login status` (PP0 item 3): one line, on stderr in 0.157.1. The exit code and the line
/// must agree:
/// - exit 0, "Logged in using ChatGPT" → `signedIn`
/// - exit 0, "Logged in using an API key…" → `noSubscriptionSignIn` (A6). Never `signedOut`.
/// - exit 1, "Not logged in" → `signedOut`
/// - anything else → `unknown`: exit 1 also covers errors ("Error checking login status: …").
///
/// The API-key line carries a masked key; it is matched by its start and never kept.
public enum CodexSignInParser {
  static let signedInLine = "Logged in using ChatGPT"
  static let apiKeyLinePrefix = "Logged in using an API key"
  static let signedOutLine = "Not logged in"

  public static func signal(exitCode: Int32, stdout: Data, stderr: Data) -> SignInSignal {
    let lines = ParsingSupport.lines(of: stdout + stderr)
      .map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    guard lines.count == 1, let line = lines.first else { return .unknown }
    switch exitCode {
    case 0 where line == signedInLine: return .signedIn
    case 0 where line.hasPrefix(apiKeyLinePrefix): return .noSubscriptionSignIn
    case 1 where line == signedOutLine: return .signedOut
    default: return .unknown
    }
  }
}
