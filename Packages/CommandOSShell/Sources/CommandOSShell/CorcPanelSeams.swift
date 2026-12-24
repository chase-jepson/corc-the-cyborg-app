import Foundation

/// Corc's integration seams, part 1: the floating panel and what feeds the avatar director (step 6 I0 and I0b,
/// plan §4.6 and §4.7). Protocols only: the shell names no Corc package, and takes no new dependency. The App's
/// `CorcServices` (App/Sources/Corc/) holds one conformer for each seam; a U-lane replaces the conformer's
/// body in its own folder and never edits `AppModel.swift`.
///
/// U1's `CorcPanelService` conforms to ALL the protocols of this file. U2 and U3 receive it as the typealias
/// that names only the inputs they call (`CorcAskPanelInputs`, `CorcAnswerPanelInputs`), so a lane cannot
/// reach a method that belongs to another lane. U1 maps each method onto one `CorcInput` of the director; a
/// method here carries no `CorcInput`, because the shell does not know the avatar package.

/// U1 fills this (`App/Sources/Corc/Panel/`): the one `NSPanel` with the avatar and, beside it, the bubble.
/// Nothing is created before `start()`, and a snapshot run never calls it.
@MainActor
public protocol CorcPanelHosting: AnyObject {
  /// After launch: build the panel if Settings ▸ Corc ▸ Show Corc is on. Idempotent.
  func start()
  /// At quit: `stopAnimation()`, then close the panel. Waits for nothing else. Never call it from
  /// `applicationWillTerminate` and wait on it: the quit goes through `CorcServices.beginQuit(then:)`, which
  /// bounds the wait and never blocks the main thread.
  func stop() async
}

/// The two inputs the avatar director needs from the rest of the app (Chase's CT-200 ruling of 2026-10-27:
/// Corc stays awake while any ask waits; typing in any pane counts as activity). U1's panel conformer maps
/// them onto `CorcInput`:
/// - `paneActivity()` sends `.ownerActive` (resets the 10-minute sleep clock; plays nothing; does not wake
///   a sleeping Corc).
/// - `asksWaiting(_:)` with a count above zero keeps the sleep clock reset on each director tick, so Corc
///   never falls asleep while an ask waits. While Corc sleeps and the count is above zero, U1 sends `.wake`
///   (hover or click wakes it the same way). The wake is tied to this count, not to a cue, so EVERY ask kind
///   is covered: limits, the breaker and a changed contract reach Corc as `paneHeld()`, the rest as `newAsk()`.
///
/// The director's `.newAsk` and `.paneHeld` do not wake a sleeping Corc, and `begin` replaces the playing
/// one-shot and clears its queue, so `.wake` followed by a cue in the same turn cuts the wake. Rule for U1:
/// when `asksWaiting(n > 0)`, `newAsk()` or `paneHeld()` arrives while Corc sleeps (or while the wake plays),
/// send `.wake` first and send the cue's own input only after `.animationEnded("settle")`, never in the same
/// turn. U2 calls `asksWaiting` before the cues of one snapshot.
///
/// Callers: U2's asks service calls `asksWaiting` after every snapshot, with the number of asks the book
/// shows. `paneActivity()` needs no caller in the panes: U1's conformer watches key presses in every app
/// window with one local event monitor (`WindowInputWatch` shows the pattern), so no terminal file changes.
@MainActor
public protocol CorcActivityReceiving: AnyObject {
  /// The owner pressed a key in any pane or window of the app (corc's default after CT-200(b); a click alone
  /// is not activity).
  func paneActivity()
  /// How many asks wait for the owner right now (after the book's Later, Dismiss and answered).
  func asksWaiting(_ count: Int)
}

/// The director cues U2's asks service sends (plan §4.6 mapping rows), one method per cue. U1 fills each.
@MainActor
public protocol CorcAskCues: AnyObject {
  /// One or more asks the book had not shown before appeared (once per snapshot, never per ask), other than
  /// held panes. While Corc sleeps U1 wakes it first and sends `.newAsk` after `.animationEnded("settle")`
  /// (see `CorcActivityReceiving`).
  func newAsk()
  /// The owner answered an ask, in the bubble or in the banner (`.askAnswered`).
  func askAnswered()
  /// A pane stopped on a changed contract, the breaker, or a usage limit (`.paneHeld`). Wakes a sleeping Corc
  /// the same way `newAsk()` does: wake first, the cue after `.animationEnded("settle")`.
  func paneHeld()
  /// A rotation finished (`.rotationFinished`).
  func rotationFinished()
}

/// The director cues U3's typed questions send (plan §4.6), one method per cue. U1 fills each.
@MainActor
public protocol CorcAnswerCues: AnyObject {
  /// The owner started typing in, or clicked into, the question field (`.userEngaged`). U3 sends it for the field
  /// only; U1 sends `.userEngaged` itself for a click on Corc (the avatar), not through this method.
  func userEngaged()
  /// The owner left the question field (`.userDisengaged`).
  func userDisengaged()
  /// Corc is searching Help (`true`) or has stopped (`false`) (`.helpSearching`).
  func helpSearching(_ isSearching: Bool)
  /// A model call started (`.modelWaitStarted`).
  func modelWaitStarted()
  /// An answer is on screen (`.answerAppeared`); the director plays `talking` for about 0.4 s per 10 words.
  func answerAppeared(wordCount: Int)
  /// The question could not be answered, or the call failed (`.cannotAnswer`).
  func cannotAnswer()
}

/// Key focus (plan §4.7): the panel is non-activating and takes key focus only while its text field is in use,
/// so typing never leaves a pane by surprise. U1 fills both methods.
@MainActor
public protocol CorcKeyFocusing: AnyObject {
  /// U3's question field is in use: make the panel the key window.
  func takeKeyFocus()
  /// The field lost its editor. A Tab traversal may still be moving focus within the bubble.
  func questionFieldBlurred()
  /// The question part closed, or U2 is about to open a sheet, a window or an app-modal alert: give key back to the
  /// window that had it. Floating with another app in front and no other window of ours that could take key, the
  /// panel goes out and back in instead, so that app takes its keys back. Calling it when the panel is not key does
  /// nothing.
  func resignKeyFocus()
}

/// Bringing the workspace window back (plan §4.7): U1 floats Corc when the window is closed, and a closed SwiftUI
/// window reopens only through an `openWindow` that U1's own Corc commands hold. U2's routes that need the main
/// window call this first. U1 fills it.
@MainActor
public protocol CorcWorkspaceWindowShowing: AnyObject {
  /// Deminiaturize the workspace window, or reopen it when closed, then order it front.
  func showWorkspaceWindow()
}

/// What U2's asks service holds of the panel.
public typealias CorcAskPanelInputs =
  CorcActivityReceiving & CorcAskCues & CorcKeyFocusing & CorcWorkspaceWindowShowing
/// What U3's answers service holds of the panel.
public typealias CorcAnswerPanelInputs = CorcAnswerCues & CorcKeyFocusing
