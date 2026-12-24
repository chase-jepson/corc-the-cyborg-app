import Foundation
import OrchestrationCore

/// One ask in Corc's bubble (plan §4.4): who it is, Corc's words, its buttons and their routes, a size, and its cues.
/// Built from the existing state by `CorcAskFeed`; it holds nothing the state does not.
public struct CorcAsk: Sendable, Equatable {
  public let id: CorcAskID
  /// Where it stands in the bubble's order.
  public let kind: CorcAskKind
  /// Corc's words, filled from a template (`CorcAskWords`), never from a banner's text.
  public let words: String
  /// ✓ first, then ✗, then the other choices in the banner's order.
  public let buttons: [CorcAskButton]
  public let sound: CorcAskSoundCue
  public let animation: CorcAskAnimationCue

  /// Small for a ✓/✗ pair; large for three or more choices.
  public var size: CorcAskSize { buttons.count >= 3 ? .large : .small }

  init(
    id: CorcAskID, kind: CorcAskKind, words: String, buttons: [CorcAskButton],
    animation: CorcAskAnimationCue = .newAsk
  ) {
    self.id = id
    self.kind = kind
    self.words = words
    self.buttons = buttons
    self.sound = .newAsk
    self.animation = animation
  }

  /// The ✓ button.
  public var yes: CorcAskButton? { buttons.first { $0.role == .yes } }
  /// The ✗ button.
  public var no: CorcAskButton? { buttons.first { $0.role == .no } }
}

/// Which ask it is (plan §4.4, SHOULD-F: only fields that exist). An answer, a Later and a Dismiss are kept by this
/// identity, so a new one never inherits an old one's.
public enum CorcAskID: Sendable, Hashable {
  /// A banner: its pane, its board slot and which showing of the slot it is (step 6 A0). A change of numbers keeps
  /// it; a new kind, or a clear and a publish, makes the next occurrence.
  case banner(pane: UUID, source: PaneAutomationSource, occurrence: Int)
  case waiting(pane: UUID)
  case failedMessage(UUID)
  /// A message that is not confirmed, by its id.
  case uncertainMessage(UUID)
  /// Corc can't tell whether a Codex sub-agent in this pane ended, and a message waits there. By pane: the message may change, the ask doesn't.
  case codexSubAgentUnclear(pane: UUID)
  case playbookReview(AskPlaybookKey)
  /// There is one Playbooks state, so one ask.
  case playbookState
  /// There is one notice, so one ask.
  case notificationsOff
  case fileConflict(AskFileTab)
}

/// The bubble's order (plan §4.4): limit, context full, rotation, changed contract, messages, waiting, playbooks,
/// file conflicts, notifications off; then oldest first (`CorcAskBook.visible`).
public enum CorcAskKind: Int, Sendable, Comparable, CaseIterable {
  case limit
  case contextFull
  case rotation
  case changedContract
  case messages
  case waiting
  case playbooks
  case fileConflict
  case notificationsOff

  public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

public enum CorcAskSize: Sendable, Equatable {
  case small
  case large
}

/// One button: its part in the ask, Corc's label with a verb, and where a click goes.
public struct CorcAskButton: Sendable, Equatable {
  public enum Role: Sendable, Equatable {
    /// ✓: the answer the words ask for.
    case yes
    /// ✗: the banner's own "no" (Not Now, Do Nothing, Cancel), or Later or Dismiss.
    case no
    /// Another choice the banner offers (Show Handoff, Show Details, Turn On Usage, …).
    case other
  }

  public let role: Role
  public let label: String
  public let route: CorcAskRoute
}

/// The sound a new ask plays when Sounds is on (plan §4.10: a chirp, once per new ask).
public enum CorcAskSoundCue: Sendable, Equatable {
  case newAsk
}

/// What Corc does when the ask arrives (Chase's mapping, plan §4.6): `notification` for a new ask, `surprised` when
/// a usage limit hit or a pane is held (the changed-contract stop, the breaker). Named as the director's inputs.
public enum CorcAskAnimationCue: Sendable, Equatable {
  case newAsk
  case paneHeld
}
