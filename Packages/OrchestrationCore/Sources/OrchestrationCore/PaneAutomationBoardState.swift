import Foundation
import enum SessionRotation.RotateAnywayClick

/// Which service published a banner, in priority order: the first source with a banner is the one a
/// cell shows (core-three plan F1 #3: limit > paused version > rotation > messages; I1b's input lock
/// before them all while it lasts). A usage limit beats everything else because nothing is typed into
/// a limit-blocked pane (A1); a paused version stops every write (A17); rotation (context full
/// included) beats a waiting message, which only waits.
public enum PaneAutomationSource: Int, CaseIterable, Comparable, Sendable {
  /// I1b: the pane's input is locked for a rotation's last step (I7). It shows only for those seconds,
  /// and says why the keys go nowhere, so it comes first.
  case inputLock
  /// F4 (limit watch) and F5's offers near or at a limit.
  case limit
  /// I1b: "Automation paused: …": why Corc types nothing into the pane.
  case pausedVersion
  /// F3 (rotation, context full) and F5's identity change after a handoff.
  case rotation
  /// F2: the loop guard's hold and failed deliveries.
  case messages

  public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// What a banner button does. The App's `AgentAutomationControlling` conformer carries each out.
public enum AutomationBannerAction: Sendable, Equatable {
  case rotateNow
  case notNow
  /// Waiting for background processes: stops the named processes, then rotates (PF13).
  case rotateAnyway
  case cancelRotation
  case showHandoff
  case tryAgain
  case showDetails
  case startFreshSession
  /// Hand off to another account (F5); the confirm says what goes to the other vendor (PF1).
  case handOffNow
  /// Focus the pane, nothing typed (a limit screen, A1).
  case showPane
  case keepDelivering
  case turnOnUsage
  case dismiss
}

/// One button on a banner.
public struct AutomationBannerButton: Sendable, Equatable {
  public let title: String
  public let action: AutomationBannerAction

  public init(_ title: String, action: AutomationBannerAction) {
    self.title = title
    self.action = action
  }
}

/// One banner a service publishes into a pane's slot. F1 draws the board's `primary(for:)` in the cell.
public struct PaneAutomationBanner: Sendable, Equatable {
  public enum Tone: Sendable, Equatable {
    case info
    case warning
    case problem
  }

  public let source: PaneAutomationSource
  /// One or two short sentences in the house plain-language style.
  public let text: String
  /// What the banner is about, for a surface that words it on its own (step 6 A0): its kind and the numbers its
  /// words fill in. Every builder states it; nothing reads it back from `text`.
  public let detail: PaneAutomationBannerDetail
  public let tone: Tone
  public let buttons: [AutomationBannerButton]
  /// When the banner goes by itself ("Rotated." shows 10 s); nil stays until its service clears it.
  public let expiresAt: Date?
  /// The banner asks the owner before a limit handoff may run — the sub-agents hold on a move a usage limit
  /// asked for (review-hold LOW 3). It shows before the limit banner: behind it, nothing would say why the move
  /// does not happen, or offer the override. Its slot stays its source's.
  public let showsBeforeLimit: Bool
  /// The banner says more than the paused-version banner it would stand behind: a rotation the toggle just stopped (CX8d). A cell shows one banner, so behind it the reason never showed. Its slot stays its source's.
  public let showsBeforePause: Bool
  /// What its Rotate Anyway answers (lane-mark13 item 4): the wait the banner named and its processes, by identity. The click carries it, so the coordinator passes or ends only
  /// those, and nothing when the wait changed under the click. nil on a banner with no Rotate Anyway.
  public let rotateAnywayClick: RotateAnywayClick?

  public init(
    source: PaneAutomationSource, text: String, detail: PaneAutomationBannerDetail, tone: Tone = .info,
    buttons: [AutomationBannerButton] = [], expiresAt: Date? = nil, showsBeforeLimit: Bool = false, showsBeforePause: Bool = false,
    rotateAnywayClick: RotateAnywayClick? = nil
  ) {
    self.source = source
    self.text = text
    self.detail = detail
    self.tone = tone
    self.buttons = buttons
    self.expiresAt = expiresAt
    self.showsBeforeLimit = showsBeforeLimit
    self.showsBeforePause = showsBeforePause
    self.rotateAnywayClick = rotateAnywayClick
  }

  /// The same banner with no button for `action`.
  public func withoutButton(_ action: AutomationBannerAction) -> PaneAutomationBanner {
    PaneAutomationBanner(
      source: source, text: text, detail: detail, tone: tone, buttons: buttons.filter { $0.action != action }, expiresAt: expiresAt,
      showsBeforeLimit: showsBeforeLimit, showsBeforePause: showsBeforePause, rotateAnywayClick: action == .rotateAnyway ? nil : rotateAnywayClick)
  }

  /// The same banner, its Rotate Anyway answering `click` (lane-mark13 item 4); a banner with no such button keeps none.
  public func answering(_ click: RotateAnywayClick?) -> PaneAutomationBanner {
    PaneAutomationBanner(
      source: source, text: text, detail: detail, tone: tone, buttons: buttons, expiresAt: expiresAt, showsBeforeLimit: showsBeforeLimit,
      showsBeforePause: showsBeforePause, rotateAnywayClick: buttons.contains { $0.action == .rotateAnyway } ? click : nil)
  }

  /// Where the banner stands among a pane's banners: its source's place, or just before the limit banner.
  var rank: Double {
    if showsBeforeLimit { return Double(PaneAutomationSource.limit.rawValue) - 0.5 }
    return showsBeforePause ? Double(PaneAutomationSource.pausedVersion.rawValue) - 0.5 : Double(source.rawValue)
  }
}

/// A short mark a service puts in an agent cell's header (core-three §4–§5): F2's `✉ 1` while messages
/// wait, F3's "Rotation held". F1 draws every badge of a pane, in source order, beside the context meter.
public struct PaneAutomationBadge: Sendable, Equatable {
  public let source: PaneAutomationSource
  /// A few characters: `✉ 1`.
  public let text: String
  /// The hover text: why, in a short sentence ("1 message waits: agent is working").
  public let help: String
  public let accessibilityLabel: String

  public init(source: PaneAutomationSource, text: String, help: String, accessibilityLabel: String? = nil) {
    self.source = source
    self.text = text
    self.help = help
    self.accessibilityLabel = accessibilityLabel ?? help
  }
}

/// A banner on the board, and which showing of its (pane, source) slot it is (step 6 A0). A banner ask's identity is
/// (pane, source, occurrence), by the rule on `PaneAutomationBoardState`.
public struct PaneAutomationBoardEntry: Sendable, Equatable {
  public let banner: PaneAutomationBanner
  /// 1 for the slot's first showing, one more for each new one.
  public let occurrence: Int
}

/// Every pane's banners, at most one per source (core-three advisory 11, A18a): services publish and
/// clear their own; a cell shows the highest-priority one that has not expired. Badges work the same
/// way, and a cell shows all of them. Value type: the App wraps it in an observable board on the main actor.
///
/// Each slot counts its showings (step 6 A0), and a banner ask's identity is (pane, source, occurrence). A publish
/// takes the slot's next occurrence when the banner in the slot is a new ask (`PaneAutomationBannerKind.isSameAsk`):
/// - a new kind or rotation state;
/// - a new rotation reason, only on a state whose words name it (due, rotating at the next pause, ask first);
/// - a new limit account, window, next step or Hand Off account; a new near-limit account, window or Hand Off
///   account; a new write pause or hooks-off note;
/// - a limit note that asks Chase to act, come or gone (the handoff didn't finish, the resume write failed);
/// - a new set of actions: Rotate Anyway at the safe point;
/// - a clear and a publish, the same words included: the owner may have answered the first.
/// It keeps the occurrence while only the numbers move: a percent, a count, a time, a reset, the processes or
/// dependents named, a limit note that only informs. `clearAll` drops a pane's counts, so only a pane gone for good
/// may take it: a pane that comes back would count from 1, and an old answer could match its new ask.
public struct PaneAutomationBoardState: Sendable, Equatable {
  private var entries: [UUID: [PaneAutomationSource: PaneAutomationBoardEntry]] = [:]
  /// Each slot's last occurrence, kept after a clear so the next showing takes the next number.
  private var occurrences: [UUID: [PaneAutomationSource: Int]] = [:]
  private var badges: [UUID: [PaneAutomationSource: PaneAutomationBadge]] = [:]

  public init() {}

  /// Puts `banner` in `pane`'s slot for its source, replacing that source's earlier one. The showing stays the
  /// same while the slot holds the same ask; otherwise it is the slot's next.
  public mutating func publish(_ banner: PaneAutomationBanner, pane: UUID) {
    let last = occurrences[pane]?[banner.source] ?? 0
    let isSameShowing = entries[pane]?[banner.source]?.banner.detail.kind.isSameAsk(as: banner.detail.kind) == true
    let occurrence = isSameShowing ? last : last + 1
    entries[pane, default: [:]][banner.source] = PaneAutomationBoardEntry(banner: banner, occurrence: occurrence)
    occurrences[pane, default: [:]][banner.source] = occurrence
  }

  public mutating func clear(_ source: PaneAutomationSource, pane: UUID) {
    entries[pane]?[source] = nil
    if entries[pane]?.isEmpty == true { entries[pane] = nil }
  }

  /// A pane that closed, or a successor that took its cell: its banners, their counts and its badges go.
  public mutating func clearAll(pane: UUID) {
    entries[pane] = nil
    occurrences[pane] = nil
    badges[pane] = nil
  }

  /// Puts `badge` in `pane`'s header for its source, replacing that source's earlier one.
  public mutating func publishBadge(_ badge: PaneAutomationBadge, pane: UUID) {
    badges[pane, default: [:]][badge.source] = badge
  }

  public mutating func clearBadge(_ source: PaneAutomationSource, pane: UUID) {
    badges[pane]?[source] = nil
    if badges[pane]?.isEmpty == true { badges[pane] = nil }
  }

  /// `pane`'s badges, in source order.
  public func badges(for pane: UUID) -> [PaneAutomationBadge] {
    (badges[pane] ?? [:]).values.sorted { $0.source < $1.source }
  }

  /// `pane`'s banners still showing at `now`, with their occurrences, highest priority first.
  public func entries(for pane: UUID, at now: Date) -> [PaneAutomationBoardEntry] {
    (entries[pane] ?? [:]).values
      .filter { entry in entry.banner.expiresAt.map { $0 > now } ?? true }
      .sorted { $0.banner.rank < $1.banner.rank }
  }

  /// `pane`'s banners still showing at `now`, highest priority first.
  public func banners(for pane: UUID, at now: Date) -> [PaneAutomationBanner] {
    entries(for: pane, at: now).map(\.banner)
  }

  /// The one banner `pane`'s cell shows at `now`.
  public func primary(for pane: UUID, at now: Date) -> PaneAutomationBanner? {
    banners(for: pane, at: now).first
  }
}
