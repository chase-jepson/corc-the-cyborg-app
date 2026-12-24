import CommandOSShell
import Foundation
import Observation

/// What one question needs from the live app, read FRESH for that question (CorcAnswerCore README, contract step 3).
public struct CorcAskInputs: Sendable {
  public let accounts: [CorcAccount]
  public let counts: CorcCounts
  public let places: CorcPlaces
  /// The grid position ("pane 2") to the pane's label: put back into the SHOWN answer only, never into a prompt.
  public let paneNames: [Int: String]

  public init(accounts: [CorcAccount], counts: CorcCounts, places: CorcPlaces, paneNames: [Int: String]) {
    self.accounts = accounts
    self.counts = counts
    self.places = places
    self.paneNames = paneNames
  }
}

/// The two steps of a question that touch the rest of the app. `CorcLiveQuestionRunner` is the live one.
@MainActor
public protocol CorcQuestionRunning: AnyObject {
  /// Reads the accounts, the counts and the places.
  func prepare() async -> CorcAskInputs
  /// One model call (or the local Help lookup) through K1's answer core.
  func answer(_ question: CorcQuestion, with inputs: CorcAskInputs) async -> CorcAnswer
  /// False in a snapshot run: nothing of Corc starts, so a question reads no state and makes no call.
  var isLive: Bool { get }
  /// The folder that holds a `.git` at or above the work folder (no call could start there), or nil.
  func gitRepositoryFolder(_ inputs: CorcAskInputs) -> String?
  /// The bubble closed: stop the call in flight.
  func cancel()
}

/// The words and buttons of one answer, ready to show (plain text only).
public struct CorcShownAnswer: Equatable, Sendable {
  public let lines: [String]
  public let topicIDs: [String]

  public init(lines: [String], topicIDs: [String]) {
    self.lines = lines
    self.topicIDs = topicIDs
  }

  public var wordCount: Int { lines.joined(separator: " ").split(whereSeparator: \.isWhitespace).count }
}

/// The question field and the answer under it (plan §4.5, U3). The flow is: the field → the live state is read
/// (Corc "searches Help": `helpSearching`) → K1 answers (`modelWaitStarted`) → the answer is shown
/// (`answerAppeared`, or `cannotAnswer`). Only the NEWEST question may show: a result for an older one is dropped
/// (a late answer must not replace a newer question's words).
@MainActor
@Observable
public final class CorcQuestionFlow {
  public enum Phase: Equatable {
    case idle
    case waiting
    case shown(CorcShownAnswer)
  }

  /// The words Corc shows when a Git repository holds its data folder (corc's call, review-u3 SHOULD-3). `folder` is
  /// the folder that holds the `.git`; the home folder shows as `~`. Shown only, never sent to a model.
  public static func insideGitRepositoryWords(folder: String, home: String) -> [String] {
    [
      "I can't answer while my data folder is inside a Git repository: \(shownPath(folder, home: home)).",
      "I answer again once that folder is no longer a Git repository.",
    ]
  }

  static func shownPath(_ folder: String, home: String) -> String {
    let home = URL(fileURLWithPath: home).resolvingSymlinksInPath().path
    guard !home.isEmpty, home != "/" else { return folder }
    if folder == home { return "~" }
    return folder.hasPrefix(home + "/") ? "~" + folder.dropFirst(home.count) : folder
  }
  /// The Help page that names the data folder.
  public static let dataFolderTopicID = "data-locations"

  public var draft = ""
  /// Uncommitted IME text belongs only to AppKit. It keeps the question part open without becoming a question.
  public private(set) var hasPendingComposition = false
  public private(set) var phase: Phase = .idle
  /// The bubble's click and deactivation rules read this before deciding whether an idle part may close.
  public var isTypingOrWaiting: Bool { !draft.isEmpty || hasPendingComposition || phase == .waiting }

  @ObservationIgnored private var newest = 0
  @ObservationIgnored private var isEngaged = false
  @ObservationIgnored private let runner: any CorcQuestionRunning
  @ObservationIgnored private let cues: any CorcAnswerPanelInputs
  @ObservationIgnored private let playAnswerReady: @MainActor () -> Void
  @ObservationIgnored private let playCallFailed: @MainActor () -> Void
  /// Whether a Help topic id is in the bundled catalog (the git words add `dataFolderTopicID` only if it is).
  @ObservationIgnored private let hasTopic: (String) -> Bool

  public init(
    runner: any CorcQuestionRunning, cues: any CorcAnswerPanelInputs, hasTopic: @escaping (String) -> Bool,
    playAnswerReady: @escaping @MainActor () -> Void, playCallFailed: @escaping @MainActor () -> Void
  ) {
    self.runner = runner
    self.cues = cues
    self.hasTopic = hasTopic
    self.playAnswerReady = playAnswerReady
    self.playCallFailed = playCallFailed
  }

  // MARK: The field

  /// The field gained or lost focus. `userEngaged` is sent for the field only (U1 sends it for a click on Corc).
  public func fieldFocusChanged(_ isFocused: Bool) {
    if isFocused {
      cues.takeKeyFocus()
      engage()
    } else {
      cues.questionFieldBlurred()
      disengage()
    }
  }

  /// The owner typed: engaged, even when the focus change came first.
  public func draftChanged() {
    if !draft.isEmpty { engage() }
  }

  public func compositionChanged(_ isComposing: Bool) {
    guard hasPendingComposition != isComposing else { return }
    hasPendingComposition = isComposing
    if isComposing { engage() }
  }

  private func engage() {
    guard !isEngaged else { return }
    isEngaged = true
    cues.userEngaged()
  }

  private func disengage() {
    guard isEngaged else { return }
    isEngaged = false
    cues.userDisengaged()
  }

  // MARK: A question

  /// Sends the typed text: nothing for an empty field. A question in flight is replaced.
  @discardableResult public func submit() -> Bool {
    guard runner.isLive, let question = CorcQuestion(draft) else { return false }
    draft = ""
    hasPendingComposition = false
    // The next question the owner types engages again (`listening` while typing it): rest now, so the cues pair.
    disengage()
    newest += 1
    let number = newest
    phase = .waiting
    cues.helpSearching(true)
    Task { [weak self] in await self?.run(question, number: number) }
    return true
  }

  private func run(_ question: CorcQuestion, number: Int) async {
    let inputs = await runner.prepare()
    guard number == newest else { return }
    cues.helpSearching(false)
    cues.modelWaitStarted()
    let answer = await runner.answer(question, with: inputs)
    guard number == newest else { return }
    show(answer, inputs: inputs)
  }

  private func show(_ answer: CorcAnswer, inputs: CorcAskInputs) {
    if case .cancelled = answer {
      phase = .idle
      return
    }
    let shown = shape(answer, inputs: inputs)
    phase = .shown(shown)
    switch answer {
    case .answered:
      cues.answerAppeared(wordCount: shown.wordCount)
      playAnswerReady()
    case .failed:
      cues.cannotAnswer()
      playCallFailed()
    case .helpPages, .signedOut, .cancelled:
      cues.cannotAnswer()
    }
  }

  /// The bubble closed: the question in flight ends and nothing shows. One `cannotAnswer` ends the director's
  /// "thinking" (no cue leaves it otherwise).
  public func close() {
    let wasWaiting = phase == .waiting
    newest += 1
    runner.cancel()
    phase = .idle
    hasPendingComposition = false
    if wasWaiting { cues.cannotAnswer() }
    // The field leaves the screen with its focus, and SwiftUI sends no focus change for a view that goes away:
    // give the key back and rest here.
    // Unconditional: the seam makes it a no-op when the panel is not key, and the panel can be key with the field
    // never in use (a press on an ask button).
    cues.resignKeyFocus()
    disengage()
  }

  // MARK: The words

  private func shape(_ answer: CorcAnswer, inputs: CorcAskInputs) -> CorcShownAnswer {
    switch answer {
    case .answered(let reply, _):
      return CorcShownAnswer(
        lines: [CorcPaneNames.swapped(reply.text, names: inputs.paneNames)], topicIDs: reply.topicIDs)
    case .failed(let ids):
      guard let folder = runner.gitRepositoryFolder(inputs) else {
        return CorcShownAnswer(lines: answer.words, topicIDs: ids)
      }
      let rest = ids.filter { $0 != Self.dataFolderTopicID }
      let topics = hasTopic(Self.dataFolderTopicID) ? [Self.dataFolderTopicID] + rest : rest
      return CorcShownAnswer(
        lines: Self.insideGitRepositoryWords(folder: folder, home: inputs.places.homeFolder.path),
        topicIDs: Array(topics.prefix(CorcReplyParser.maximumTopics)))
    case .helpPages, .signedOut, .cancelled:
      return CorcShownAnswer(lines: answer.words, topicIDs: answer.topicIDs)
    }
  }
}

/// Whole percents for a usage fraction (CorcAnswerCore README, `counts.usage`): rounded, nil for a number that is
/// not finite.
public enum CorcUsagePercent {
  public static func whole(_ fraction: Double) -> Int? {
    fraction.isFinite ? Int((fraction * 100).rounded()) : nil
  }
}
