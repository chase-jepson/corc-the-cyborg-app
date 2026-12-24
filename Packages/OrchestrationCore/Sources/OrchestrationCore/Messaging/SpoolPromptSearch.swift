import AgentSignalsCore
import AgentStateCore
import CommandOSShell
import Foundation
import SessionAllocation
import SessionMessaging

/// Searches a recipient's own prompt records for one attempt (A11, F2 #5): launch recovery and Retry ask
/// before anything is typed again, so "not found" must be sure (review-f2 MF3).
///
/// - The agent's `signals.jsonl` and its rolled copy: each Claude `UserPromptSubmit` line carries the
///   markers its whole prompt held, the pasted body included (AgentSignalsCore reads the lines; it owns
///   the format).
/// - The generation's Claude transcripts (their paths are on the generation's hook lines; `/clear` starts
///   another, review-cx L-b): a USER record holding both markers. The hook drops an append that stalls, by
///   design, so a record can be there only. Read a line at a time, never whole (review-f2 N3).
/// - "Not found" only when the spool still holds the generation's lines from before the attempt and every
///   transcript was read; "preface only" only when the transcripts were read too (review-cx S1b). Lines
///   rolled away, no transcript, or one that can't be read is `unavailable`: nothing is typed again on a
///   guess.
/// - A Codex recipient writes no spool lines: its rollout, as its pane follows it now (`codexRollout`), is
///   searched the same way (review-cxw L6), with every other rollout its CLI holds open or held open since
///   the attempt, sub-agents' too (review-cx4 LOW-6, review-cx6: after a thread switch Codex keeps the
///   thread it left open at least 60 s, then closes it). With no rollout known — a generation Corc no
///   longer watches — the search is `unavailable`.
public struct SpoolPromptSearch: RecordedPromptSearching {
  /// A transcript larger than this is not read: the search is then `unavailable`.
  static let maximumTranscriptBytes = 512 * 1024 * 1024
  /// A transcript with a longer line is not read through: the search is then `unavailable`. A record of a
  /// prompt Corc typed is far shorter (bodies are capped at 16 KB), but only reading the line would
  /// prove that one isn't; a Claude record this long is rare (pasted images, at most).
  static let maximumTranscriptLineBytes = 64 * 1024 * 1024
  /// A generation's transcripts read at most, newest first (one more per `/clear`): with more, a search
  /// can find the record but never say "not found".
  static let maximumTranscripts = 8
  /// The rollouts a Codex search reads at most, sub-agents' included: with more, it is "unavailable".
  static let maximumRollouts = 8
  /// How long a Codex search may read, its rollouts together. They share `maximumTranscriptBytes` too.
  static let rolloutReadSeconds: TimeInterval = 30

  /// Hands each line of the transcript at `path` to `eachLine` until it returns false; false when the
  /// transcript could not be read through (missing, unreadable, too large).
  typealias TranscriptReader = (_ path: String, _ eachLine: (Data) -> Bool) -> Bool
  /// A Codex recipient's rollouts now, for an attempt at `since`; nil for a Claude recipient, or a generation
  /// Corc doesn't watch.
  public typealias RolloutLocator = @Sendable (AgentRef, _ since: Date) async -> CodexRollout?

  /// The rollout a Codex pane follows (`AgentPaneSignals.cliFilePath`), the rollouts its CLI tree holds open
  /// for writing now (`CodexConversationLocator.pathsOfOpenRollouts`, a process scan), and every one it held
  /// open since the attempt, closed ones included, or why the finder can't say
  /// (`CodexRolloutFinder.seenOpen(pane:since:)`).
  public struct CodexRollout: Sendable, Equatable {
    public let followed: String
    public let heldOpen: [String]
    public let seenOpen: CodexRolloutFinder.SeenOpen

    public init(followed: String, heldOpen: [String], seenOpen: CodexRolloutFinder.SeenOpen) {
      self.followed = followed
      self.heldOpen = heldOpen
      self.seenOpen = seenOpen
    }
  }

  public let layout: AgentDataLayout
  let codexRollout: RolloutLocator

  public init(layout: AgentDataLayout, codexRollout: @escaping RolloutLocator = { _, _ in nil }) {
    self.layout = layout
    self.codexRollout = codexRollout
  }

  public func search(for markers: DeliveryMarkers, recordedBy recipient: AgentRef, since: Date) async -> PromptSearchResult {
    if let rollout = await codexRollout(recipient, since) {
      // Up to `maximumRollouts` files, 512 MB together: read on a thread of their own.
      let result = await OwnThread.run {
        Self.searchRollouts(
          for: markers, since: since, rollout: rollout,
          budget: RolloutReadBudget(seconds: Self.rolloutReadSeconds, bytes: Self.maximumTranscriptBytes),
          sessionMeta: CodexConversationLocator.sessionMeta(atPath:)
        ) { path, eachLine in
          Self.readTranscript(path, eachLine)
        }
      }
      // A record found stands; anything else speaks only if Codex still holds the same files open after
      // the read (review-pol2 L-2).
      if case .found = result { return result }
      guard await codexRollout(recipient, since) == rollout else { return .unavailable(Self.rolloutMoved) }
      return result
    }
    let files = [layout.rolledSignalsFile(recipient.agentID), layout.signalsFile(recipient.agentID)]
    let spools = files.compactMap { try? Data(contentsOf: $0) }
    guard !spools.isEmpty else { return .unavailable(Self.noRecords) }
    return Self.search(for: markers, recordedBy: recipient, since: since, in: spools) { path, eachLine in
      Self.readTranscript(path, eachLine)
    }
  }

  static let noRecords = "Corc can't read this session's prompt records."
  static let rolledAway = "Corc no longer has this session's prompt records from when the message was typed."
  static let noTranscript = "Corc can't read this session's transcript."
  static let noRollout = "Corc can't read this session's Codex records."
  static let rolloutBegunSince = "This session's Codex records start after the message was typed."
  static let rolloutMoved = "Corc can't tell which Codex records this session writes now."
  /// Provisional words (Q88): the account's Codex may close a rollout before the finder sees it
  /// (`CodexRolloutFinder.SeenOpen.mayCloseUnseen`).
  static let rolloutsCloseUnseen =
    "Codex may close a log before Corc sees it (thread_unload_delay_secs is 12 s or less, or Corc "
    + "can't read it), so Corc can't rule the message out."
  /// Provisional words (Chase Q86): a paste that went into a sub-agent's thread the owner showed.
  static let recordInSubAgent = "The message went into a sub-agent's conversation, not this session's."
  static let turnRunning = "A turn is still running in this Codex session, so its records may not show the message yet."
  /// A turn that began this long before the attempt may still take it as a steer: Corc may not have
  /// read its start when it typed (review-pol2 L-1).
  static let turnStartMargin: TimeInterval = 2

  static func search(
    for markers: DeliveryMarkers, recordedBy recipient: AgentRef, since: Date, in spools: [Data],
    readTranscript: TranscriptReader
  ) -> PromptSearchResult {
    let earliest = since.addingTimeInterval(-0.001)
    let spool = SpoolFindings(markers: markers, recipient: recipient, since: earliest, spools: spools)
    if let found = spool.foundAt { return .found(at: found) }
    var prefaceAt = spool.prefaceAt
    // Newest first: after `/clear` the attempt's record may be in an earlier transcript (review-cx L-b).
    let paths = spool.transcriptPaths.reversed().prefix(maximumTranscripts)
    var isTranscriptRead = !paths.isEmpty && spool.transcriptPaths.count <= maximumTranscripts
    // Kept apart until every transcript was read: a preface-only record seen before a read failed proves
    // nothing — the whole record may come later (review-cx S1).
    var transcriptPrefaceAt: Date?
    for path in paths {
      let file = scan(path, for: markers, since: since, earliest: earliest, readFile: readTranscript) { line in
        guard case .userPrompt(let prompt) = ClaudeTranscriptParser.parse(line: line) else { return (nil, nil) }
        return (prompt.at, prompt.markers)
      }
      if let foundAt = file.foundAt { return .found(at: foundAt) }
      isTranscriptRead = isTranscriptRead && file.isRead
      if let at = file.prefaceAt { transcriptPrefaceAt = min(transcriptPrefaceAt ?? at, at) }
    }
    if isTranscriptRead { prefaceAt = prefaceAt ?? transcriptPrefaceAt }
    // "Preface only" needs every transcript read: one may hold the whole record (review-cx S1b).
    if let prefaceAt, isTranscriptRead { return .prefaceOnly(at: prefaceAt) }
    guard let oldest = spool.oldestLine, oldest <= earliest else { return .unavailable(rolledAway) }
    guard isTranscriptRead else { return .unavailable(noTranscript) }
    return .notFound
  }

  /// A Codex recipient's rollout (review-cxw L6): Codex writes no hook lines, so its own user records
  /// decide, read like a Claude transcript. "Not found" only once it was read through, it began at or
  /// before the attempt — a rollout begun since, another conversation, may not hold it — and every turn
  /// that started since (or just before, `turnStartMargin`) has ended: a message typed as a turn began
  /// lands as its steer, which Codex writes only at its next step (review-pol2 S-1). A record Codex wrote
  /// itself (a goal's objective may repeat the markers) counts only whole, never as a preface.
  static func searchRollout(
    for markers: DeliveryMarkers, since: Date, path: String, readRollout: TranscriptReader
  ) -> PromptSearchResult {
    let earliest = since.addingTimeInterval(-0.001)
    let turns = TurnsSince(earliest: earliest.addingTimeInterval(-turnStartMargin))
    let file = scan(path, for: markers, since: since, earliest: earliest, readFile: readRollout) { line in
      let parsed = CodexRolloutRecordParser.parse(line: line)
      turns.note(parsed)
      guard case .userMessage(let text, let isContextItem) = parsed.record else { return (parsed.at, nil) }
      let found = PromptMarkers.markers(in: text)
      if isContextItem, !found.contains(where: { BodyNonce($0) == markers.bodyNonce }) { return (parsed.at, nil) }
      return (parsed.at, found)
    }
    if let foundAt = file.foundAt { return .found(at: foundAt) }
    guard file.isRead else { return .unavailable(noRollout) }
    if let prefaceAt = file.prefaceAt { return .prefaceOnly(at: prefaceAt) }
    guard let firstAt = file.firstAt, firstAt <= earliest else { return .unavailable(rolloutBegunSince) }
    guard turns.areAllEnded else { return .unavailable(turnRunning) }
    return .notFound
  }

  /// Every rollout a Codex recipient's CLI holds open (review-cx4 LOW-6): Codex can move to another thread
  /// inside one process (`/new`, `/clear`, `/resume`, `/fork`), keeps the one it left open at least 60 s,
  /// and the pane follows the new one only seconds later (`CodexRolloutFinder`), so the attempt may be in
  /// either — or in one Codex closed since: every rollout seen open since the attempt is read too, from
  /// disk (review-cx6). The followed one must still be open (review-pol2 MF-1). When the finder can't say
  /// what was open since, the followed and held-open ones are still read: a record in a top-level one
  /// stands, and anything else is "unavailable" in words that name why — a Codex that may close a rollout
  /// unseen, or a watch with a break (review-flag1 SHOULD-2).
  /// A sub-agent's is read too (review-cx6 MUST-1): the owner can show its thread, and a paste then lands
  /// there — its record is no delivery to this session, so it makes the search "unavailable", in words that
  /// say so. A record in a top-level one stands. "Not found" and "preface only" only when every file is
  /// known for what it is and was read through by its own rules (`searchRollout`), within
  /// `maximumRollouts` and the `budget`.
  static func searchRollouts(
    for markers: DeliveryMarkers, since: Date, rollout: CodexRollout, budget: RolloutReadBudget,
    sessionMeta: (String) -> CodexSessionMeta?, readRollout: @escaping TranscriptReader
  ) -> PromptSearchResult {
    guard rollout.heldOpen.contains(rollout.followed) else { return .unavailable(rolloutMoved) }
    let (seenOpen, unseen) = seen(rollout.seenOpen)
    var paths = [rollout.followed]
    for path in rollout.heldOpen + seenOpen where !paths.contains(path) { paths.append(path) }
    guard paths.count <= maximumRollouts else { return .unavailable(rolloutMoved) }
    let bounded: TranscriptReader = { path, eachLine in
      var isCut = false
      let isRead = readRollout(path) { line in
        guard budget.spend(line) else {
          isCut = true
          return false
        }
        return eachLine(line)
      }
      return isRead && !isCut
    }
    var unavailable: String?
    var prefaceAt: Date?
    var isInSubAgent = false
    for path in paths {
      // The followed one is the pane's own thread; another whose `session_meta` can't be read may be the
      // thread the attempt went to.
      var isTopLevel = true
      if path != rollout.followed {
        guard let meta = sessionMeta(path) else {
          unavailable = unavailable ?? rolloutMoved
          continue
        }
        isTopLevel = CodexConversationLocator.isResumable(meta)
      }
      switch searchRollout(for: markers, since: since, path: path, readRollout: bounded) {
      case .found(let at):
        if isTopLevel { return .found(at: at) }
        isInSubAgent = true
      case .prefaceOnly(let at):
        if isTopLevel { prefaceAt = min(prefaceAt ?? at, at) } else { isInSubAgent = true }
      case .notFound: break
      case .unavailable(let reason): unavailable = unavailable ?? reason
      }
    }
    if isInSubAgent { return .unavailable(recordInSubAgent) }
    // A rollout may have come and gone unseen: nothing read rules the message out.
    if let unseen { return .unavailable(unseen) }
    if let unavailable { return .unavailable(unavailable) }
    return prefaceAt.map { .prefaceOnly(at: $0) } ?? .notFound
  }

  /// The rollouts seen open since the attempt, and — when the finder can't say — the words for why.
  private static func seen(_ seenOpen: CodexRolloutFinder.SeenOpen) -> (paths: [String], unseen: String?) {
    switch seenOpen {
    case .known(let paths): (paths, nil)
    case .unwatched: ([], rolloutMoved)
    case .mayCloseUnseen: ([], rolloutsCloseUnseen)
    }
  }

  /// What one search of a Codex recipient's rollouts may read: a read that runs past its time or its bytes
  /// stops there, not read through.
  final class RolloutReadBudget {
    private var bytesLeft: Int
    private let isOverdue: () -> Bool

    init(bytes: Int, isOverdue: @escaping () -> Bool) {
      bytesLeft = bytes
      self.isOverdue = isOverdue
    }

    /// `seconds` from now, on a clock that keeps counting in sleep.
    convenience init(seconds: TimeInterval, bytes: Int) {
      let deadline = ContinuousClock.now.advanced(by: .milliseconds(Int(seconds * 1000)))
      self.init(bytes: bytes) { ContinuousClock.now >= deadline }
    }

    /// Takes `line` from the budget; false once the budget is spent.
    func spend(_ line: Data) -> Bool {
      bytesLeft -= line.count + 1
      return bytesLeft >= 0 && !isOverdue()
    }
  }

  /// The Codex turns that started at or after the attempt, until each one's `task_complete` or
  /// `turn_aborted` (matched by turn id; a start with no id never ends here).
  private final class TurnsSince {
    let earliest: Date
    private var open: [String?] = []

    init(earliest: Date) { self.earliest = earliest }

    var areAllEnded: Bool { open.isEmpty }

    func note(_ line: CodexRolloutLine) {
      switch line.record {
      case .turnStarted(let id, _, _):
        if let at = line.at, at >= earliest { open.append(id) }
      case .turnCompleted(let completion):
        close(completion.turnID)
      case .turnAborted(let id):
        close(id)
      default:
        break
      }
    }

    private func close(_ id: String?) {
      guard let id, let index = open.firstIndex(of: id) else { return }
      open.remove(at: index)
    }
  }

  /// The transcript a line at a time (`TranscriptReader`), through one bounded buffer of `chunkBytes`.
  static func readTranscript(
    _ path: String, chunkBytes: Int = FileLineReader.chunkBytes, _ eachLine: (Data) -> Bool
  ) -> Bool {
    FileLineReader.forEachLine(
      inFileAt: path, maximumBytes: maximumTranscriptBytes, maximumLineBytes: maximumTranscriptLineBytes,
      chunkBytes: chunkBytes, eachLine) != .unreadable
  }

  /// One line's time, and the markers of the prompt record it holds; nil markers for any other line.
  typealias RecordReader = (Data) -> (at: Date?, markers: [String]?)

  /// What one transcript or rollout says of the attempt.
  struct FileFindings {
    var foundAt: Date?
    /// The first record at or after the attempt with the wire id alone.
    var prefaceAt: Date?
    /// The file's first timestamped line: what the file can speak for.
    var firstAt: Date?
    var isRead: Bool
  }

  /// Reads `path` until a record holds the attempt's markers, or to its end.
  static func scan(
    _ path: String, for markers: DeliveryMarkers, since: Date, earliest: Date, readFile: TranscriptReader,
    record: @escaping RecordReader
  ) -> FileFindings {
    var foundAt: Date?
    var prefaceAt: Date?
    var firstAt: Date?
    let isRead = readFile(path) { line in
      let (at, found) = record(line)
      if firstAt == nil { firstAt = at }
      guard let found, found.contains(where: { MessageWireID($0) == markers.wireID }) else { return true }
      // The nonce is this attempt's own: a record holding it is this attempt's, whatever its time.
      if found.contains(where: { BodyNonce($0) == markers.bodyNonce }) {
        foundAt = at ?? since
        return false
      }
      if let at, at >= earliest { prefaceAt = prefaceAt ?? at }
      return true
    }
    return FileFindings(foundAt: foundAt, prefaceAt: prefaceAt, firstAt: firstAt, isRead: isRead)
  }
}

/// What the spool says of one attempt, for the recipient's generation.
private struct SpoolFindings {
  var foundAt: Date?
  var prefaceAt: Date?
  /// The generation's oldest line still on disk: older lines may have been rolled away.
  var oldestLine: Date?
  /// The generation's transcripts, as its hook lines name them, oldest first (`/clear` starts another).
  var transcriptPaths: [String] = []

  init(markers: DeliveryMarkers, recipient: AgentRef, since: Date, spools: [Data]) {
    // The subscription only names a usage-limit hit, which a prompt search never reads.
    let reader = SignalSpoolReader(
      agent: recipient.agentID.description, generation: recipient.generation.rawValue,
      subscription: Subscription(provider: .claude, workspace: .personal))
    for spool in spools {
      for line in spool.split(separator: 0x0A) where !line.isEmpty {
        guard case .hook(let event) = reader.read(line: Data(line)) else { continue }
        oldestLine = min(oldestLine ?? event.at, event.at)
        if let path = event.transcriptPath, !transcriptPaths.contains(path) { transcriptPaths.append(path) }
        guard foundAt == nil, case .promptSubmitted(_, let found) = event.signal.kind, event.signal.at >= since,
          found.contains(where: { MessageWireID($0) == markers.wireID })
        else { continue }
        if found.contains(where: { BodyNonce($0) == markers.bodyNonce }) {
          foundAt = event.signal.at
        } else {
          prefaceAt = prefaceAt ?? event.signal.at
        }
      }
    }
  }
}
