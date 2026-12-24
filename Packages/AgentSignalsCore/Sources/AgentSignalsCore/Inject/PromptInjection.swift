import Foundation
import SessionAllocation

/// The bytes of one automation write into a pane (§3.5, A3, I17, I26, S1 #8), in order:
///
/// - write 1a: the `PromptLine` as its own bracketed paste (`ESC[200~ … ESC[201~`) — never raw
///   keystrokes, which dialogs read as answers (digits answer the survey, letters move Codex
///   selections, `@` opens file completion; Enter at Codex's trust prompt trusts the folder and saves
///   that to the owner's config, C0b-6). Send it only when
///   `injectionVerdict(for:checkpoint: .beforePaste…)` allows;
/// - write 1b: the framed `PromptBody` as a second bracketed paste — only from `BodyGuard`, after the
///   line's echo showed;
/// - write 2: one CR, `enterDelay` later — only from `EnterGuard`.
///
/// The body and the CR are capabilities: their bytes are not public, so no caller can write them
/// without passing their guard (I17 by type). There is no plan without a line first.
public struct PromptInjection: Sendable, Equatable {
  public static let pasteStart = Data([0x1B, 0x5B, 0x32, 0x30, 0x30, 0x7E])  // ESC [ 2 0 0 ~
  public static let pasteEnd = Data([0x1B, 0x5B, 0x32, 0x30, 0x31, 0x7E])  // ESC [ 2 0 1 ~
  /// Write 2. Internal: only `EnterGuard` hands it out.
  static let carriageReturn = Data([0x0D])
  /// C0: a paste + Enter 0.4 s later starts a Claude turn.
  public static let enterDelay: TimeInterval = 0.4
  /// How a CLI draws `body` collapsed, which hides the body's nonce: Claude `[Pasted text #N +L lines]`
  /// (C0; matched by its start); Codex `[Pasted Content N chars]` with N the body's Unicode scalars, as
  /// Rust counts characters — right after the preface with no space (C0b-4), matched whole, so another
  /// paste's placeholder never counts (review-cxw S2).
  public static func collapsedPasteEcho(for provider: Provider, body: PromptBody) -> String {
    switch provider {
    case .claude: "[Pasted text #"
    case .codex: codexPlaceholder(of: body.text)
    }
  }

  /// The longest paste Codex draws inline, in Unicode scalars: past it, its placeholder (R6, `docs/evidence/codex-0161-reprobe-2026-10-08.md`; the same on 0.164.0).
  static let codexInlinePasteLimit = 1000

  /// `[Pasted Content N chars]`, with N the text's Unicode scalars.
  static func codexPlaceholder(of text: String) -> String {
    "[Pasted Content \(text.unicodeScalars.count) chars]"
  }

  public let line: PromptLine
  public let body: PromptBody?
  /// Write 1a.
  public let lineWrite: Data
  /// Write 1b. Internal: only `BodyGuard` hands it out.
  let bodyWrite: Data?

  /// A write of one line and no body (the handoff request, "Continue").
  public init(line: PromptLine) {
    self.init(line: line, framedBody: nil)
  }

  /// A write of a preface line and a framed body. Their markers must differ: "delivered" needs both
  /// in the recipient's record (review #4d).
  public static func make(line: PromptLine, body: PromptBody) -> Result<PromptInjection, PromptLineError> {
    guard body.nonce != line.marker else { return .failure(.sameMarkerTwice) }
    return .success(PromptInjection(line: line, framedBody: body))
  }

  private init(line: PromptLine, framedBody: PromptBody?) {
    let paste = { (text: String) in Self.pasteStart + Data(text.utf8) + Self.pasteEnd }
    self.line = line
    self.body = framedBody
    lineWrite = paste(line.text)
    bodyWrite = framedBody.map { paste($0.text) }
  }

  /// This injection typed after the owner's draft (Deliver Now over a draft): the line's paste starts with
  /// a line break, so the message begins on its own line and never runs into the draft. It stays ONE prompt:
  /// the break is inside the bracketed paste, so it is a line break and never a submit. With no draft, use
  /// the injection as it is.
  public func startingOnItsOwnLine() -> PromptInjection {
    PromptInjection(
      line: line, body: body, lineWrite: Self.pasteStart + Data("\n".utf8) + Data(line.text.utf8) + Self.pasteEnd,
      bodyWrite: bodyWrite)
  }

  private init(line: PromptLine, body: PromptBody?, lineWrite: Data, bodyWrite: Data?) {
    self.line = line
    self.body = body
    self.lineWrite = lineWrite
    self.bodyWrite = bodyWrite
  }

  /// A Codex recipient: the body's paste starts with a line break, so the body's start line never runs on
  /// after the preface (Codex stores two pastes with no break between them; Claude shows a line break there
  /// by itself, so its bytes stay as they are). The break is inside the bracketed paste, never a Return.
  /// A body that Codex draws as a placeholder (past `codexInlinePasteLimit` with the break) is left as it
  /// is: the placeholder hides the seam, and its count stays the body's own.
  public func startingBodyOnItsOwnLine() -> PromptInjection {
    guard let body, body.text.unicodeScalars.count + 1 <= Self.codexInlinePasteLimit else { return self }
    return PromptInjection(
      line: line, body: body, lineWrite: lineWrite,
      bodyWrite: Self.pasteStart + Data("\n".utf8) + Data(body.text.utf8) + Self.pasteEnd)
  }

  /// What the recipient's own prompt record must hold for the write to count as delivered (A11,
  /// review #4d): the line's marker, and the body's nonce when there is a body.
  public var recordMarkers: [String] { [line.marker] + (body.map { [$0.nonce] } ?? []) }
}

/// Where a paste's echo is looked for: the pane's visible text since a mark, without whitespace
/// (the pane wraps lines) and case.
enum PasteEcho {
  static func flattened(_ text: String) -> String {
    String(text.filter { !$0.isWhitespace }).lowercased()
  }

  /// The line's marker shows.
  static func lineShown(_ injection: PromptInjection, in shown: String) -> Bool {
    flattened(shown).contains(flattened(injection.line.marker))
  }

  /// After the LAST place the line's marker shows, the body's placeholder — `provider`'s own (C0b
  /// delta 1) — or its nonce shows (review #4c): a placeholder drawn before the preface (a redraw, an
  /// older paste) does not count.
  static func bodyShown(_ injection: PromptInjection, provider: Provider, in shown: String) -> Bool {
    guard let body = injection.body else { return true }
    let text = flattened(shown)
    guard let marker = text.range(of: flattened(injection.line.marker), options: .backwards) else { return false }
    let after = text[marker.upperBound...]
    return after.contains(flattened(PromptInjection.collapsedPasteEcho(for: provider, body: body)))
      || after.contains(flattened(body.nonce))
  }
}
