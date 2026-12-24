import Foundation

/// Every word Corc's asks say (plan §4.4's table as the draft; voice guide "Light": plain words only, no toad touch
/// in an ask). Each is a template whose `{name}` slots the feed fills from the banner's detail or a source's facts,
/// never from a banner's text. Every one is provisional until Chase reviews it (CT-208 on). The voice checks read
/// the templates, never the filled words: a pane may be called "shop".
public enum CorcAskWords {
  /// The bubble's sentences.
  public enum Template: String, Sendable, CaseIterable {
    // Rotation due, or Rotation set to Ask first: the words name the reason, as the banner's lead does.
    case rotationDueContextPercent = "Pane \"{pane}\" is almost full ({percent}%). Rotate it to a fresh session now?"
    case rotationDueContext = "Pane \"{pane}\" is almost full. Rotate it to a fresh session now?"
    case rotationDueTokens = "Pane \"{pane}\" passed its token cap. Rotate it to a fresh session now?"
    case rotationDueBudget = "Pane \"{pane}\" has run for a long time. Rotate it to a fresh session now?"
    case rotationDueCompaction = "Pane \"{pane}\" compacted its context on its own. Rotate it to a fresh session now?"
    case rotationDueUsageNear = "Pane \"{pane}\" is near its usage limit. Rotate it to a fresh session now?"
    case rotationDueUsageLimit = "Pane \"{pane}\" hit its usage limit. Rotate it to a fresh session now?"
    case rotationDueOwner = "You asked for a fresh session in pane \"{pane}\". Rotate it now?"
    case rotationDueContextFull = "Pane \"{pane}\" is full. Rotate it to a fresh session now?"
    case rotationAtNextPause = "Pane \"{pane}\" rotates at the next pause. Rotate it now?"
    // Holds that need Chase. The reason is not in these words (it is not part of the ask, A0's delta LOW-1).
    case rotationDependents = "Pane \"{pane}\" has work running: {work}. Rotating ends it. Rotate anyway?"
    case rotationDependentsFull = "Pane \"{pane}\" is full. It has work running: {work}. Rotating ends it. Rotate anyway?"
    case dependentsUnnamed = "sub-agents or other tasks"
    case rotationBackgroundProcesses =
      "Pane \"{pane}\" has background processes running: {processes}. Rotate anyway and stop them?"
    // The same for one process (lane-mark10 item 8, headed-mark2 M3).
    case rotationBackgroundProcess = "Pane \"{pane}\" has a background process running: {processes}. Rotate anyway and stop it?"
    case retryHold = "Pane \"{pane}\" keeps working on its own, so its rotation is paused. Try again?"
    // The same hold, in the banner's reason (lane-mark6 item 8b, headed-mark: the banner named the processes, and the bubble said the pane works on its own).
    case retryHoldGoal = "Codex keeps working on a goal in pane \"{pane}\", so its rotation is paused. Try again?"
    case retryHoldBackgroundTasks = "Claude keeps starting turns on its own in pane \"{pane}\", so its rotation is paused. Try again?"
    case retryHoldKeptWorking = "Pane \"{pane}\" kept working after its handoff, so its rotation is paused. Try again?"
    case retryHoldProcesses =
      "Background processes keep starting in pane \"{pane}\" during the handoff ({processes}), so its rotation is paused. Try again?"
    case retryHoldCLIOwn = "The CLI in pane \"{pane}\" kept running {processes} past my wait, so its rotation is paused. Try again?"
    case retryHoldWork = "New work keeps starting in pane \"{pane}\" during the handoff ({work}), so its rotation is paused. Try again?"
    case retryHoldAtLimit =
      "Pane \"{pane}\" hit its usage limit and keeps working on its own. Its rotation is paused. Try again?"
    // A full context.
    case contextFull = "Pane \"{pane}\" is full. It can't take more input. Start a fresh session?"
    case contextFullFailed = "Pane \"{pane}\" is full. Its fresh session did not start. Start one again?"
    case fullUnsentDraft = "Pane \"{pane}\" is full. It has text you did not send. Send it, then start fresh."
    case fullUnseenEnter =
      "Pane \"{pane}\" is full. I could not see your last Enter send a prompt. Send your next prompt, then start fresh."
    // Stopped by Chase's own input, and failures.
    case limitUnsentDraft =
      "Pane \"{pane}\" is at its usage limit. It has text you did not send. Send it, then try again."
    case limitUnseenEnter =
      "Pane \"{pane}\" is at its usage limit. I could not see your last Enter send a prompt. Send your next prompt, then try again."
    case stoppedByTyping = "You typed in pane \"{pane}\", so its rotation stopped. Try it again?"
    case stoppedByUnsentDraft = "Pane \"{pane}\" has text you did not send, so its rotation stopped. Send it, then try again."
    case stoppedByUnseenEnter =
      "I could not see your last Enter in pane \"{pane}\" send a prompt, so its rotation stopped. Send your next prompt, then try again."
    case rotationFailed = "The rotation of pane \"{pane}\" did not finish. The pane keeps working. Try again?"
    case rotationFailedTwice = "The rotation of pane \"{pane}\" failed twice in a row. The pane keeps working. Try again?"
    case rotationFailedSessionEnded =
      "The rotation of pane \"{pane}\" did not finish. Its session ended during the handoff."
    case lockedUntilRestart =
      "Pane \"{pane}\" is locked until you restart Corc. Its handoff did not finish. Show it?"
    // A usage limit: the headline, a note that asks Chase to act, then what happens next.
    case limitHeadline = "{account} hit its {window} limit in pane \"{pane}\"."
    case limitShouldContinue = "It should continue {reset}."
    case limitResumes = "It resumes {reset}."
    case limitResets = "The limit resets {reset}."
    case limitResetUnknown = "The reset time is unknown."
    case limitResetPassed = "It was due to reset {reset}."
    case limitHandingOff = "Handing it off to {target}."
    case limitHandOffFailed = "The handoff did not finish."
    case limitTypedContinueFailed = "I did not type \"continue\" there. Continue in the pane after the reset."
    case limitContinueGaveUp = "I stopped waiting to type \"continue\" there. Continue it yourself."
    case limitGoalResumeFailed = "I did not type \"/goal resume\" there. Type it in the pane after the reset."
    case limitReturnWithheld = "I stopped before sending Return for \"{line}\". Check the input box for text I may have left there."
    case limitReturnUnconfirmed = "I could not confirm whether \"{line}\" started a turn. Check the pane and its input box before trying again."
    case limitGoalResumeGaveUp = "I stopped waiting to type \"/goal resume\" there. Type it yourself."
    case limitScreen = "{account} is waiting at its limit screen in pane \"{pane}\". Choose in the pane."
    case limitDidNotContinue = "{account} did not continue on its own in pane \"{pane}\". Check the pane and choose there."
    case resetAt = "at {time}"
    case resetOn = "on {date}"
    case lastTurnFailed = "The last turn in pane \"{pane}\" ended with an error. Type there to retry. Show it?"
    case nearLimit = "{account} is near its {window} limit. Hand pane \"{pane}\" off to {target} now?"
    // The same, while its Hand Off can't run: the fact, then why (Chase 11-07: "Say why, in both").
    case nearLimitHandOffOff = "{account} is near its {window} limit in pane \"{pane}\"."
    case handOffCantRun = "Hand Off to {target} can't run: {why}."
    // Automation paused.
    case contractChanged =
      "{provider} changed something I read in pane \"{pane}\". I stopped typing there until a fix ships. You can still type in it."
    // Messages.
    case messageLoop = "Pane \"{pane}\" got {count} message turns in a row without you. Keep delivering messages?"
    case messageLoopUncounted = "Pane \"{pane}\" got many message turns in a row without you. Keep delivering messages?"
    case breaker = "I could not confirm my last input in pane \"{pane}\". Check it?"
    case failedMessage = "A message to pane \"{pane}\" did not get through. Show it in Messages?"
    /// The same, when Send Again can go (Chase's Q-C ruling, 2026-10-27).
    case failedMessageSendAgain = "A message to pane \"{pane}\" did not get through. Send it again?"
    case uncertainMessage = "A message to pane \"{pane}\" is not confirmed. Send it again?"
    case codexSubAgentUnclear = "I can't tell whether a Codex sub-agent in pane \"{pane}\" ended, so its messages wait. Deliver Now sends one anyway. Show it?"
    // The rest.
    case waiting = "Pane \"{pane}\" is waiting for you. Show it?"
    case playbookReview = "Playbook \"{playbook}\" changed. Review it?"
    case playbookState = "Playbooks can't read their saved state. Move it aside and start fresh?"
    case notificationsOff = "macOS notifications are off for Corc the Cyborg. Open Settings?"
    case fileConflict = "\"{file}\" changed on disk while you had edits. Show it?"
    /// What the bubble says when a click finds the ask gone, a new showing, or the button gone (`AskAnswer`).
    case askChanged = "That ask changed."

    /// The template with each `{name}` slot filled.
    func filled(_ values: [String: String] = [:]) -> String { CorcAskWords.fill(rawValue, values) }
  }

  /// The buttons' labels: each has a plain verb (voice guide "Buttons"), or is one of the guide's own ✗ words.
  public enum Label: String, Sendable, CaseIterable {
    case rotate = "Rotate"
    case rotateNow = "Rotate now"
    case rotateAnyway = "Rotate anyway"
    case cancelRotation = "Cancel rotation"
    case startFresh = "Start fresh"
    case tryAgain = "Try again"
    case showHandoff = "Show handoff"
    case showDetails = "Show details"
    case showPane = "Show pane"
    case handOff = "Hand off"
    case handOffTo = "Hand off to {target}"
    case turnOnUsage = "Turn on usage"
    case doNothing = "Do nothing"
    case keepDelivering = "Keep delivering"
    case retry = "Retry"
    case sendAgain = "Send again"
    case show = "Show"
    case review = "Review"
    case open = "Open"
    case notNow = "Not now"
    case later = "Later"
    case dismiss = "Dismiss"

    func filled(_ values: [String: String] = [:]) -> String { CorcAskWords.fill(rawValue, values) }
  }

  /// Each `{name}` slot of `template` replaced by its value, in one pass: a value is never read as a slot, so a pane
  /// named "{percent}" stays as it is. A slot with no value stays as written.
  static func fill(_ template: String, _ values: [String: String]) -> String {
    var filled = ""
    var rest = template[...]
    while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
      filled += rest[..<open]
      let slot = rest[open...close]
      filled += values[String(slot.dropFirst().dropLast())] ?? String(slot)
      rest = rest[rest.index(after: close)...]
    }
    return filled + rest
  }
}
