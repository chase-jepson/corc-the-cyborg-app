import CommandOSShell
import Foundation
import PlaybookRunner
import SessionAllocation

/// Corc's typed answers, one question at a time (plan §4.5; items 7 and 10). A new question stops the
/// one in flight first and starts only once its process is gone; `cancel()` (the bubble closed) stops
/// it; `cancelAndWait()` (the app quits) stops it and returns once the CLI is gone. A stop is SIGTERM,
/// the grace, then the SIGKILL sweep, so `claude -p` can remove its own session file and socket.
public actor CorcAnswerService {
  private let engine: CorcAnswerEngine
  private let current = CorcCurrentCall()
  /// Tests only: runs right after the call's task ended, before the cancel check (review L1).
  private let afterCall: (@Sendable () async -> Void)?

  /// The live service: the bundled Help, Corc's pinned Codex lists, the seam behind the audit gate.
  public init(help: CorcHelp) {
    self.init(
      engine: CorcAnswerEngine(
        help: help, limits: .standard, codexLists: CorcCodexToolList.pinned,
        codexListFolders: CorcCodexToolList.defaultSearchFolders, fence: .live, process: BoundedProcess()))
  }

  init(engine: CorcAnswerEngine, afterCall: (@Sendable () async -> Void)? = nil) {
    self.engine = engine
    self.afterCall = afterCall
  }

  /// Answers `question` from the live state the App passes: the accounts (the choice), the counts (the
  /// only state the prompt carries) and the places (the work-folder check and the environment).
  public func answer(
    _ question: CorcQuestion, accounts: [CorcAccount], counts: CorcCounts, places: CorcPlaces
  ) async -> CorcAnswer {
    let call = CorcCall()
    let previous = current.replace(with: call)
    previous?.cancel()
    let engine = engine
    let task = Task {
      await previous?.finished()
      guard !call.isCancelled else { return CorcAnswer.cancelled }
      let answer = await engine.answer(
        question, accounts: accounts, counts: counts, places: places, control: call.control)
      return call.isCancelled ? CorcAnswer.cancelled : answer
    }
    call.attach(task)
    let answer = await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      call.cancel()
    }
    await afterCall?()
    current.clear(call)
    // A cancel can land after the task ended (review L1): it still wins.
    return call.isCancelled ? .cancelled : answer
  }

  /// The bubble closed: the question in flight ends as `.cancelled`.
  public nonisolated func cancel() {
    current.call?.cancel()
  }

  /// The app quits: stops the question in flight and returns once its CLI is gone.
  public nonisolated func cancelAndWait() async {
    let call = current.call
    call?.cancel()
    await call?.finished()
  }
}

/// The question in flight, readable from `cancel()` without the actor.
final class CorcCurrentCall: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: CorcCall?

  var call: CorcCall? { lock.withLock { stored } }

  func replace(with call: CorcCall) -> CorcCall? {
    lock.withLock {
      let previous = stored
      stored = call
      return previous
    }
  }

  func clear(_ call: CorcCall) {
    lock.withLock { if stored === call { stored = nil } }
  }
}

/// One question's call: its process control, its cancelled mark and its task.
final class CorcCall: @unchecked Sendable {
  let control = BoundedProcessControl()
  private let lock = NSLock()
  private var cancelled = false
  private var task: Task<CorcAnswer, Never>?

  var isCancelled: Bool { lock.withLock { cancelled } }

  /// SIGTERM to the tree, then SIGKILL after the grace (`BoundedProcessControl.stop`).
  func cancel() {
    lock.withLock { cancelled = true }
    control.stop()
  }

  func attach(_ task: Task<CorcAnswer, Never>) {
    lock.withLock { self.task = task }
  }

  /// Returns once the call's processes are gone and reaped.
  func finished() async {
    _ = await lock.withLock { task }?.value
  }
}

/// One question, start to end, with no state of its own.
struct CorcAnswerEngine: Sendable {
  let help: CorcHelp
  let limits: CorcCallLimits
  let codexLists: [CorcCodexToolList]
  let codexListFolders: [URL]
  let fence: CorcCodexFenceAccess
  let process: BoundedProcess

  func answer(
    _ question: CorcQuestion, accounts: [CorcAccount], counts: CorcCounts, places: CorcPlaces,
    control: BoundedProcessControl
  ) async -> CorcAnswer {
    let lookup = help.lookupTopics(question.text)
    let choice = CorcAccountChoice.choose(accounts, isCodexOpen: fence.isOpen())
    if case .none(let reason) = choice { return .helpPages(reason, topicIDs: lookup) }
    guard let work = try? CorcWorkFolder.prepare(places) else { return .failed(topicIDs: lookup) }
    let provider: Provider
    let outcome: CorcLegOutcome
    switch choice {
    case .claude(let account):
      provider = .claude
      outcome = await CorcClaudeLeg.run(
        account, message: CorcPrompt.message(question: question, help: help, counts: counts), work: work,
        places: places, limits: limits, control: control, process: process)
    case .codex(let account):
      provider = .codex
      outcome = await CorcCodexLeg.run(
        account, input: CorcPrompt.codexInput(question: question, help: help, counts: counts), work: work,
        places: places, limits: limits, control: control, process: process, lists: codexLists,
        listFolders: codexListFolders, fence: fence)
    case .none(let reason):
      return .helpPages(reason, topicIDs: lookup)
    }
    switch outcome {
    case .reply(let raw):
      guard let reply = CorcReplyParser.parse(raw, catalog: help.catalog, fallbackTopics: lookup) else {
        return .failed(topicIDs: lookup)
      }
      return .answered(reply, by: provider)
    case .signedOut: return .signedOut(provider, topicIDs: lookup)
    case .failed: return .failed(topicIDs: lookup)
    case .lookup(let reason): return .helpPages(reason, topicIDs: lookup)
    }
  }
}
