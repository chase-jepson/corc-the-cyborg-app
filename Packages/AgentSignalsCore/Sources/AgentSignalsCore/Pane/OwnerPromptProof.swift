import Foundation

/// Proves that a prompt was the owner's own (core-three §16 "Prompt origin"; SessionMessaging's
/// `PromptOrigin.owner`, which alone starts the loop guard over). Proven only when the submission
/// consumed the owner's own typed Enter (`PromptSubmission.userEnterAt`) and the owner typed a key,
/// pasted or dropped in the pane before that Enter — after the previous submission and after
/// Corc's last write into the pane. The keystroke tap never sees terminal replies, focus or mouse
/// reports, or the injector's own writes (it writes past the tap), so none of them can prove anything.
/// Anything not proven is not the owner's (fail closed: the loop guard only stays stricter).
struct OwnerPromptProof: Sendable, Equatable {
  /// The newest key, paste or drop times, oldest first.
  private var inputs: [Date] = []
  private var lastAutomationWriteAt: Date?
  private var lastSubmissionAt: Date?

  static let inputLimit = 64

  /// A key, paste or drop in the pane (not an Enter).
  mutating func userInput(at time: Date) {
    inputs.append(time)
    inputs.sort()
    if inputs.count > Self.inputLimit { inputs.removeFirst(inputs.count - Self.inputLimit) }
  }

  /// Corc is about to write into the pane.
  mutating func automationWrite(at time: Date) {
    lastAutomationWriteAt = max(time, lastAutomationWriteAt ?? time)
  }

  /// Whether `submission` is proven the owner's. Every submission moves the floor.
  mutating func isOwners(_ submission: PromptSubmission) -> Bool {
    let floor = [lastSubmissionAt, lastAutomationWriteAt].compactMap { $0 }.max()
    lastSubmissionAt = max(submission.at, lastSubmissionAt ?? submission.at)
    guard let enter = submission.userEnterAt else { return false }
    if let floor, enter <= floor { return false }
    return inputs.contains { input in input < enter && floor.map { input > $0 } ?? true }
  }
}
