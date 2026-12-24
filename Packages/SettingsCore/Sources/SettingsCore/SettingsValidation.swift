import Foundation

/// Why a shell program name was refused.
public enum ShellProgramProblem: Error, Equatable, Sendable {
  case empty
  /// Arguments are not supported: the New Session popover runs one program.
  case containsWhitespace
  /// A path is not supported: the program is looked up on PATH.
  case containsSlash

  public var message: String {
    switch self {
    case .empty: "Enter a program name, like zsh."
    case .containsWhitespace: "Program name only — no arguments or spaces."
    case .containsSlash: "Program name only, not a path — zsh, not /bin/zsh."
    }
  }
}

/// A9: the default shell is a program name found on PATH — non-empty, no whitespace, no "/".
public enum ShellProgramRule {
  /// The name without surrounding whitespace, or why it cannot be used.
  public static func validate(_ raw: String) -> Result<String, ShellProgramProblem> {
    let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if name.isEmpty { return .failure(.empty) }
    if name.unicodeScalars.contains(where: { $0.properties.isWhitespace }) { return .failure(.containsWhitespace) }
    if name.contains("/") { return .failure(.containsSlash) }
    return .success(name)
  }
}

/// Why a model name was refused.
public enum ModelNameProblem: Error, Equatable, Sendable {
  case empty

  public var message: String { "Enter a model name." }
}

/// A9: a default model only has to be non-empty; the CLI itself says when it does not know one.
public enum ModelNameRule {
  public static func validate(_ raw: String) -> Result<String, ModelNameProblem> {
    let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    return name.isEmpty ? .failure(.empty) : .success(name)
  }
}

/// A9: a ChatGPT-account Codex refuses bare names like `sol` — it wants the full slug (`gpt-6-sol`).
/// Only a soft warning: the check is a guess, and it never blocks the value.
public enum CodexModelName {
  public static let shortNameWarning =
    "Codex usually needs a full model name, like gpt-6-sol. A short name like sol may be refused."

  /// Every full slug has a hyphen between two words (`gpt-6-sol`, `gpt-5.5`, `codex-auto-review`).
  public static func looksLikeFullSlug(_ name: String) -> Bool {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.unicodeScalars.contains(where: { $0.properties.isWhitespace }) else { return false }
    return trimmed.contains("-") && !trimmed.hasPrefix("-") && !trimmed.hasSuffix("-")
  }
}

/// A11: the Claude model picker offers these, or free text.
public enum ClaudeModelPreset: String, CaseIterable, Identifiable, Sendable {
  case haiku
  case sonnet
  case opus

  public var id: String { rawValue }
}

/// Why a stored CLI version does not read as one exact version.
public enum ExactVersionProblem: Error, Equatable, Sendable {
  case empty
  /// Not digits separated by dots: a range, a wildcard or a name (A17: writes run on exact versions).
  case notExact

  public var message: String {
    switch self {
    case .empty: "Enter a version, like 2.1.293."
    case .notExact: "Enter one exact version, like 2.1.293 — no ranges or wildcards."
    }
  }
}

/// One exact version in a stored list (`AllowedVersions`) — two or more dot-separated numbers, a leading `v` dropped
/// (`v2.1.293` → `2.1.293`).
public enum ExactVersionRule {
  public static func validate(_ raw: String) -> Result<String, ExactVersionProblem> {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return .failure(.empty) }
    let version = trimmed.hasPrefix("v") ? String(trimmed.dropFirst()) : trimmed
    let parts = version.split(separator: ".", omittingEmptySubsequences: false)
    let isExact = parts.count >= 2 && parts.allSatisfy { part in
      !part.isEmpty && part.count <= 9 && part.unicodeScalars.allSatisfy { ("0"..."9").contains($0) }
    }
    return isExact ? .success(version) : .failure(.notExact)
  }
}

/// Why a token cap was refused.
public enum TokenCapProblem: Error, Equatable, Sendable {
  case notANumber
  case outOfRange

  public var message: String {
    let range = AutomationRanges.tokenCap
    switch self {
    case .notANumber: return "Enter a number of tokens, or leave it empty for no cap."
    case .outOfRange: return "Enter \(range.lowerBound.formatted()) to \(range.upperBound.formatted()) tokens."
    }
  }
}

/// PF4: "Also rotate past N tokens" — empty is off; else a whole number in `AutomationRanges.tokenCap`.
/// Digits may be grouped with commas, spaces or underscores (`200,000`).
public enum TokenCapRule {
  public static func validate(_ raw: String) -> Result<Int?, TokenCapProblem> {
    let digits = raw.filter { !$0.isWhitespace && $0 != "," && $0 != "_" }
    if digits.isEmpty { return .success(nil) }
    guard digits.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) }), let value = Int(digits) else {
      return .failure(.notANumber)
    }
    return AutomationRanges.tokenCap.contains(value) ? .success(value) : .failure(.outOfRange)
  }
}
