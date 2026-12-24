import Foundation

/// Decides what each write from a pane's terminal view does before it reaches the PTY (core-three
/// I1b #2, #4, #6). The App's `PaneTerminalCoordinator` asks it for every write SwiftTerm sends:
///
/// - **The keystroke tap** (A10): every write is classified (`PaneInputClassifier`), so the signals
///   service counts the user's own keys, pastes and Enters — never focus reports, mouse reports or
///   query answers.
/// - **The input lock** (I7): while a rotation's predecessor is `paused`, the user's keys, pastes,
///   Enters and mouse reports are dropped. Focus reports and query answers still go through: the CLI
///   may be waiting for one.
/// - **Answers while fed** (review-i1b B6): a write the view makes while it is fed a frame is its answer
///   to a query in that frame, whatever its bytes look like, and the paste state is left as it was.
/// - **Replay at adopt** (delta #10, I28): an adopted successor's queries were answered while it was
///   staged (its headless terminal). When its view replays that output, SwiftTerm answers each query
///   again, so every write the view makes while it is fed a replayed frame (`FirstAttachReplay` tags
///   them) is dropped. Feeding is synchronous and SwiftTerm answers from inside it, so nothing but those
///   answers can be sent in that window.
///
/// A value type; the coordinator keeps one per pane, on the main thread.
public struct PaneInputRouter: Sendable, Equatable {
  public enum Route: Sendable, Equatable {
    /// Write the bytes to the PTY.
    case forward(PaneInputKind)
    /// The pane's input is locked: the user's own input is dropped.
    case dropLocked(PaneInputKind)
    /// A query answer the view made while it replayed output whose queries were answered already.
    case dropReplayAnswer

    public var isForwarded: Bool {
      if case .forward = self { return true }
      return false
    }
  }

  private var classifier = PaneInputClassifier()
  private var isFeeding = false
  private var isFeedingAnsweredFrame = false
  public private(set) var isLocked = false

  public init() {}

  public mutating func setLocked(_ locked: Bool) {
    isLocked = locked
  }

  /// Call right before feeding a frame to the view, and `didFeed()` right after. `isAnswered`: the
  /// frame's queries were answered already (a replayed frame of an adopted successor), so the view's
  /// own answers to it are dropped.
  public mutating func willFeed(isAnswered: Bool) {
    isFeeding = true
    isFeedingAnsweredFrame = isAnswered
  }

  public mutating func didFeed() {
    isFeeding = false
    isFeedingAnsweredFrame = false
  }

  /// A user paste's start went through and its end has not.
  public var isInPaste: Bool { classifier.isInPaste }

  /// `time`: when the view sent the write; it bounds Claude's Ctrl-X chord (`PaneInputClassifier.chordSendSeconds`).
  public mutating func route(_ bytes: Data, at time: Date = Date()) -> Route {
    if isFeedingAnsweredFrame { return .dropReplayAnswer }
    // SwiftTerm answers a query from inside `feed`, and nothing else writes then: the terminal's answer,
    // never a key or a paste's text, even inside an open paste (review-i1b B6).
    // Such an answer never reaches the classifier, so it leaves a Ctrl-X chord as it was: harmless, Claude's chord
    // resolver reads no key in a terminal's answer (lane-sendnow).
    if isFeeding { return .forward(.terminalReply) }
    let chordBefore = classifier.chord
    let kind = classifier.classify(bytes, at: time)
    if isLocked, kind.isDroppedByInputLock {
      // Claude never sees a dropped write (review-sendnow LOW-1).
      classifier.undoDropped(chordBefore: chordBefore)
      return .dropLocked(kind)
    }
    return .forward(kind)
  }
}
