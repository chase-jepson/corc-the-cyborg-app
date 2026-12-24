import AgentSignalsCore
import Foundation

/// A message another agent sent that was delivered (recorded) but not acknowledged. At cutover it is
/// named in the kickoff — by id and sender only — and readable with `read_messages`, never typed again
/// (A11, I2).
public struct UnconfirmedMessage: Sendable, Equatable {
  /// The wire id (8+ hex).
  public let id: String
  /// The sending agent's display name.
  public let sender: String
  /// The message's first line, for the ledger's own lists. Never written into a kickoff or a built
  /// handoff: another agent wrote it (corc4's ruling).
  public let firstLine: String

  public init(id: String, sender: String, firstLine: String) {
    self.id = id
    self.sender = sender
    self.firstLine = firstLine
  }
}

/// The texts a rotation sends (S3 #5, §3.5, A7). The handoff request and "Continue" are prompt lines
/// typed as a preface with no body (I26), and meet S1's `PromptLine` rules: they start with
/// "Corc", carry a hex nonce of 8–64 characters (the recorded prompt must hold it, A11), fit one
/// line of at most 800 UTF-16 units, and no word starts with `/ ! # ? @`. The kickoff is the successor's
/// initial-prompt argument, never typed, so it needs no preface.
public enum RotationTemplates {
  /// One-line writes (§3.5).
  public static let lineLimit = 800
  /// Inline kickoff limit; over it the kickoff names the saved handoff file instead (§3.8).
  public static let kickoffLimitBytes = 32 * 1024
  /// The handoff cap (S3 #5): a longer handoff is never cut; the kickoff names its saved file.
  public static let handoffInlineLimitBytes = 24 * 1024
  static let messageCountLimit = 20

  /// The words are AgentSignalsCore's (`ReplyCapture`): the hook helper keeps the whole of a reply that holds
  /// one of these lines, so it must look for the very words asked for here.
  public static func handoffBegin(_ nonce: String) -> String { "\(ReplyCapture.handoffBeginWord) \(nonce)" }
  public static func handoffEnd(_ nonce: String) -> String { "\(ReplyCapture.handoffEndWord) \(nonce)" }
  public static func readyLine(_ nonce: String) -> String { "\(ReplyCapture.readyWord) \(nonce)" }

  /// What a READER accepts for each line, the new words and the old `COMMANDOS-…` ones (`CorcWords`): a
  /// predecessor or successor an older build started answers with the words it was asked for.
  static func handoffBeginLines(_ nonce: String) -> [String] { CorcWords.handoffBegin.accepted.map { "\($0) \(nonce)" } }
  static func handoffEndLines(_ nonce: String) -> [String] { CorcWords.handoffEnd.accepted.map { "\($0) \(nonce)" } }
  static func readyLines(_ nonce: String) -> [String] { CorcWords.ready.accepted.map { "\($0) \(nonce)" } }

  /// The handoff request: asks for the whole handoff in the final message, between nonce markers,
  /// ending with a STATUS line (R-C1b: the capture reads `Stop.last_assistant_message`). The words are
  /// AgentSignalsCore's, where the tests that read its echo in a capped box can drive them.
  public static func handoffRequest(nonce: String) -> String { RotationRequest.text(nonce: nonce) }

  /// Written into the successor after cutover when the handoff says `STATUS: working`.
  public static func continueLine(nonce: String) -> String {
    "\(CorcWords.rotation.current)\(nonce): Continue with the next step from the handoff."
  }

  /// The successor's kickoff: inline when the handoff fits its 24 KB cap and the kickoff fits 32 KB,
  /// else naming `handoffFile`. `messageTools`: whether the successor launches with Corc's message
  /// tools; without them the message list gives way to one line that says so (review-cx D2).
  /// The handoff — the agent's own reply or the Corc-built one — goes in cleaned by S1's
  /// `PromptSanitizer` (no ESC, C0, C1, DEL or format characters; a line that looks like Corc's
  /// gets a visible prefix) and framed by delimiters that carry the readiness nonce, which is made after
  /// the handoff is captured: the handoff can't close its own frame and write into the owner's prompt
  /// (review-f3 M5). A handoff the sanitizer refuses goes by its saved file.
  ///
  /// `stoppedProcesses`: what the 90 % mark stops when this session takes over, by `processNames`. Every fresh session reads its kickoff, whatever its handoff's STATUS says, so that's where it hears of them.
  /// `projectFolder`: where this session runs, named beside them when it is safe to (`safeFolder`).
  public static func kickoff(
    handoff: String, readinessNonce: String, unconfirmed: [UnconfirmedMessage], handoffFile: URL?,
    messageTools: Bool = true, stoppedProcesses: [String] = [], projectFolder: String? = nil
  ) -> String {
    let messages = (messageTools ? messageLines(unconfirmed) : "\n\n" + noMessageToolsLine) + stopLines(stoppedProcesses, folder: projectFolder)
    let cleaned = try? PromptSanitizer.sanitizeBody(handoff).get().text
    let inline = cleaned.map {
      kickoffText(body: inlineBody($0, nonce: readinessNonce), readinessNonce: readinessNonce, messages: messages)
    }
    if let inline, handoff.utf8.count <= handoffInlineLimitBytes, inline.utf8.count <= kickoffLimitBytes {
      return withoutNUL(inline)
    }
    guard let handoffFile else {
      return withoutNUL(inline ?? kickoffText(body: unreadable, readinessNonce: readinessNonce, messages: messages))
    }
    return withoutNUL(kickoffText(body: fileBody(handoffFile), readinessNonce: readinessNonce, messages: messages))
  }

  static let unreadable = "The earlier session's handoff couldn't be passed on."
  /// For a successor launched without Corc's message tools: a handoff the agent wrote may still
  /// name `read_messages` in its own words (review-f3b delta).
  public static let noMessageToolsLine = "This session has no Corc message tools."

  static func handoffStart(_ nonce: String) -> String { "--- Handoff \(nonce) ---" }
  static func handoffStop(_ nonce: String) -> String { "--- End of handoff \(nonce) ---" }

  private static func kickoffText(body: String, readinessNonce: String, messages: String) -> String {
    """
    Corc handoff: you are a fresh session taking over this agent's work from its earlier session.
    Read the handoff below. Do not start the work yet. When you have read it, reply with exactly \(readyLine(readinessNonce)) and nothing else.

    \(body)\(messages)
    """
  }

  private static func inlineBody(_ handoff: String, nonce: String) -> String {
    "\(handoffStart(nonce))\n\(handoff)\n\(handoffStop(nonce))"
  }

  private static func fileBody(_ file: URL) -> String {
    "The handoff is too long to include here. Read this file first: \(file.path)"
  }

  /// The kickoff is an argv prompt, which the CLI reads as its OWNER's own words: it names each message
  /// by its id and sender only, never a word another agent wrote (corc4's ruling; `firstLine` is never
  /// used), and the successor reads the messages themselves with `read_messages`.
  private static func messageLines(_ unconfirmed: [UnconfirmedMessage]) -> String {
    guard !unconfirmed.isEmpty else { return "" }
    return "\n\nMessages from other agents that the earlier session received but did not confirm. "
      + "Read them with the commandos read_messages tool:\n" + messageList(unconfirmed)
  }

  /// "- <id> from <sender>" per message, at most `messageCountLimit`, then "- and N more". The id is its
  /// leading run of ASCII letters and digits; the sender keeps only letters, digits, `·`, `-` and single
  /// spaces.
  static func messageList(_ unconfirmed: [UnconfirmedMessage]) -> String {
    let lines = unconfirmed.prefix(messageCountLimit).map { message in
      "- \(safeID(message.id)) from \(safe(message.sender, keeping: senderCharacter, limit: senderLimit))"
    }
    let more = unconfirmed.count > messageCountLimit ? ["- and \(unconfirmed.count - messageCountLimit) more"] : []
    return (lines + more).joined(separator: "\n")
  }

  // MARK: What the 90 % mark stops

  /// What a process is called in anything Corc writes: the longest a name gets, and how many a list names before "and N more".
  static let processNameLimit = 40
  static let processListLimit = 8
  /// The owner's one line has less room: a taller banner resizes the pane.
  static let bannerNameLimit = 24
  static let bannerListLimit = 3

  /// `operations`' names for a session or the owner to read. A process's name is outside data, and the kickoff reads as the owner's own words, so no name may carry words into it (corc4's ruling,
  /// review-holds finding 6). After the kickoff's own cleaning, a name keeps only ASCII letters, digits and `. _ - +`, with no spaces, as `PromptLine.safeSender` keeps only ASCII, and it is cut to
  /// `limit` UTF-16 units. One name once, and a job by its own name, not its shell's (`ProtectedOperation.shown`).
  ///
  /// `isCounting` (the owner's line, lane-mark16): a name that stands for more than one process says how many, as the CLI's own words do (`RotationWait.cliHelperNames`):
  /// "Python (2)". The kickoff's names never count: its words say "process" or "processes" by how many names it has.
  static func processNames(_ operations: [ProtectedOperation], limit: Int = processNameLimit, isCounting: Bool = false) -> [String] {
    var names: [String] = []
    var processes: [String: Set<ProtectedOperation.Identity>] = [:]
    for operation in ProtectedOperation.shown(operations) {
      let cleaned = (try? PromptSanitizer.sanitizeBody(operation.name).get().text) ?? ""
      let name = processName(cleaned, limit: limit)
      if processes[name] == nil { names.append(name) }
      processes[name, default: []].insert(operation.identity)
    }
    guard isCounting else { return names }
    return names.map { name in (processes[name]?.count ?? 1) > 1 ? "\(name) (\(processes[name]?.count ?? 1))" : name }
  }

  /// One name: every other character dropped, a space too, then cut to `limit` UTF-16 units; "a process" when nothing is left.
  static func processName(_ text: String, limit: Int) -> String {
    var kept = String.UnicodeScalarView()
    var units = 0
    for scalar in text.unicodeScalars where isProcessCharacter(scalar) {
      units += scalar.utf16.count
      guard units <= limit else { break }
      kept.append(scalar)
    }
    return kept.isEmpty ? "a process" : String(kept)
  }

  private static func isProcessCharacter(_ scalar: Unicode.Scalar) -> Bool {
    guard scalar.isASCII else { return false }
    return scalar.properties.isAlphabetic || ("0"..."9").contains(scalar) || scalar == "." || scalar == "_" || scalar == "-" || scalar == "+"
  }

  /// "npm, node and 2 more".
  static func processList(_ names: [String], limit: Int = processListLimit) -> String {
    let shown = names.prefix(limit).joined(separator: ", ")
    return names.count > limit ? "\(shown) and \(names.count - limit) more" : shown
  }

  /// The kickoff's words. None with nothing stopped: every other kickoff stays as it was. The kickoff goes before the switch, and the stop can still fail after it (an end that doesn't, an adopt
  /// refused), so the words hold either way: the fresh session checks before it starts one again (review-holds finding 8). Its check stays inside this project: told only to check, a fresh session
  /// searched the whole Mac's process list and found other sessions' processes (headed-89 U8). So the words name the folder, and say to leave every other process alone.
  /// One process gets the singular (lane-mark11 item 5): "The earlier session's background process was still running: Python. Corc tries to stop it when you take over."
  private static func stopLines(_ names: [String], folder: String?) -> String {
    guard !names.isEmpty else { return "" }
    let place = safeFolder(folder).map { " (in \($0))" } ?? ""
    let opening = names.count == 1
      ? "The earlier session's background process was still running: \(processList(names)). Corc tries to stop it when you take over. "
        + "Before you start it again"
      : "The earlier session's background processes were still running: \(processList(names)). Corc tries to stop them when you take over. "
        + "Before you start one again"
    return "\n\n\(opening), check only for this project's own processes\(place), and leave every other process alone."
  }

  /// The longest folder the kickoff names.
  static let folderLimit = 512

  /// `folder` as the kickoff may name it, or nil. A folder's name is the owner's, and it reaches a session's instructions: it must be an absolute path on one line, at most `folderLimit` UTF-16
  /// units, that the kickoff's own cleaning (`PromptSanitizer`) leaves as it is: no escape, control or format character. Any other folder is left out, and the words still hold.
  static func safeFolder(_ folder: String?) -> String? {
    guard let folder, folder.hasPrefix("/"), folder.utf16.count <= folderLimit, !folder.contains(where: \.isNewline),
      (try? PromptSanitizer.sanitizeBody(folder).get().text) == folder
    else { return nil }
    return folder
  }

  /// The owner's one line after a rotation whose retire stopped something: at the mark, with its percent; after Rotate Anyway passed a process, with none (lane-mark14).
  static func stoppedLine(percent: Int?, names: [String]) -> String {
    "\(heldLead(percent: percent)) Corc stopped \(processList(names, limit: bannerListLimit))."
  }

  /// "Rotated at 90%." at the mark, "Rotated." otherwise.
  static func heldLead(percent: Int?) -> String {
    percent.map { "Rotated at \($0)%." } ?? "Rotated."
  }

  /// lane-mark15 item 1: what the owner's line adds when retire held the old CLI for a `git` (stopped, or left running): it ends once that `git` does.
  public static let oldSessionWaitsForGit = "The old session ends once git finishes."

  static let idLimit = 24
  static let senderLimit = 60

  static func safeID(_ id: String) -> String {
    let run = id.unicodeScalars.prefix { $0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0)) }
    let kept = String(String.UnicodeScalarView(run.prefix(idLimit)))
    return kept.isEmpty ? "unknown" : kept
  }

  private static func senderCharacter(_ scalar: Unicode.Scalar) -> Bool {
    scalar.properties.isAlphabetic || scalar.properties.numericType != nil || scalar == "·" || scalar == "-" || scalar == " "
  }

  /// `text` with every other character (a newline included) made a space, runs of spaces made one, cut
  /// to `limit` characters; `otherwise` when nothing is left.
  static func safe(_ text: String, keeping isKept: (Unicode.Scalar) -> Bool, limit: Int, otherwise: String = "an unnamed agent") -> String {
    var kept = String.UnicodeScalarView()
    for scalar in text.unicodeScalars { kept.append(isKept(scalar) ? scalar : " ") }
    let words = String(kept).split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
    let cut = String(words.prefix(limit)).trimmingCharacters(in: .whitespaces)
    return cut.isEmpty ? otherwise : cut
  }

  /// The kickoff goes into argv, which can't carry a NUL byte (I1c strips them too).
  static func withoutNUL(_ text: String) -> String {
    text.replacingOccurrences(of: "\u{0}", with: "")
  }

  /// `text` cut to `limit` characters on one line, with "…" when cut.
  static func clipped(_ text: String, to limit: Int) -> String {
    let line = text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
    guard line.count > limit else { return line }
    return String(line.prefix(limit - 1)) + "…"
  }
}
