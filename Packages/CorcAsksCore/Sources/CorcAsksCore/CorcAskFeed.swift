import Foundation
import OrchestrationCore

/// The asks Chase must answer, from one snapshot of the existing state (plan §4.4, T6). A pure function: it keeps
/// nothing, so the state stays the only source of truth. In the bubble's order by kind; asks of one kind keep the
/// snapshot's order (pane by pane, then each source's own order), and `CorcAskBook.visible` puts the oldest first.
///
/// Never an ask: a banner that only says where things stand (its kind gives nothing to decide — the rotation states
/// whose only button is Cancel, the input lock of a rotation's last step, Rotated, a limit lifted, a Relaunch that
/// would use a version); an ask that answers Chase's own click (no source carries one); a message that closed in an
/// earlier run.
public enum CorcAskFeed {
  public static func asks(from sources: AskSources) -> [CorcAsk] {
    var found: [CorcAsk] = sources.panes.flatMap { pane in
      pane.entries.compactMap { bannerAsk($0, pane: pane, timeText: sources.timeText) }
    }
    found += sources.failedMessages.filter { $0.closedThisRun && $0.sendAgain != .sent }.map(failedMessage)
    found += sources.uncertainMessages.map(uncertainMessage)
    found += sources.panes.compactMap(subAgentUnclear)
    found += sources.panes.filter(\.hasWaitingAlert).map(waiting)
    found += sources.playbooksNeedingReview.map(playbookReview)
    if sources.playbookUnreadableState != nil { found.append(playbookState) }
    found += fileConflicts(sources.fileConflicts)
    if sources.isNotificationsOffNoticeVisible { found.append(notificationsOff) }
    // One ask per identity: a pane listed twice, or two playbook rows with one key (a copy's group), give one.
    return unique(found, by: \.id).enumerated()
      .sorted { ($0.element.kind, $0.offset) < ($1.element.kind, $1.offset) }
      .map(\.element)
  }

  /// The identities of every banner on the board, ask or not: a click on any of them is answered by its live
  /// showing (`AskAnswer`), so its latch lasts while the showing does (`CorcAskBook`).
  static func bannerIDs(in sources: AskSources) -> Set<CorcAskID> {
    Set(sources.panes.flatMap { pane in pane.entries.map { bannerID($0, pane: pane.id) } })
  }

  /// The banner a banner ask's showing holds in `sources` now; nil for a gone showing or another kind of ask.
  static func liveBanner(of id: CorcAskID, in sources: AskSources) -> PaneAutomationBanner? {
    guard case .banner(let pane, let source, let occurrence) = id else { return nil }
    return sources.panes.first { $0.id == pane }?.entries
      .first { $0.banner.source == source && $0.occurrence == occurrence }?.banner
  }

  static func bannerID(_ entry: PaneAutomationBoardEntry, pane: UUID) -> CorcAskID {
    .banner(pane: pane, source: entry.banner.source, occurrence: entry.occurrence)
  }

  // MARK: The other sources

  private static func waiting(_ pane: AskPane) -> CorcAsk {
    CorcAsk(
      id: .waiting(pane: pane.id), kind: .waiting, words: CorcAskWords.Template.waiting.filled(["pane": pane.label]),
      buttons: [yes(.show, .focusPane(pane.id)), no(.later, .later)])
  }

  /// Failed or expired: ✓ Send again when it can go (Chase's Q-C ruling), with Show beside it; else ✓ Show.
  private static func failedMessage(_ message: AskFailedMessage) -> CorcAsk {
    let pane = ["pane": message.recipientName]
    guard message.sendAgain == .offered else {
      return CorcAsk(
        id: .failedMessage(message.id), kind: .messages, words: CorcAskWords.Template.failedMessage.filled(pane),
        buttons: [yes(.show, .openMessages(message: message.id)), no(.dismiss, .dismiss)])
    }
    return CorcAsk(
      id: .failedMessage(message.id), kind: .messages, words: CorcAskWords.Template.failedMessageSendAgain.filled(pane),
      buttons: [
        yes(.sendAgain, .resendMessage(message: message.id)), no(.dismiss, .dismiss),
        CorcAskButton(role: .other, label: CorcAskWords.Label.show.filled(), route: .openMessages(message: message.id)),
      ])
  }

  /// Not confirmed: Retry is the Messages list's own (A1 fix R7); Show opens the list at the message.
  private static func uncertainMessage(_ message: AskUncertainMessage) -> CorcAsk {
    CorcAsk(
      id: .uncertainMessage(message.id), kind: .messages,
      words: CorcAskWords.Template.uncertainMessage.filled(["pane": message.recipientName]),
      buttons: [
        yes(.retry, .retryMessage(message: message.id)), no(.later, .later),
        CorcAskButton(role: .other, label: CorcAskWords.Label.show.filled(), route: .openMessages(message: message.id)),
      ])
  }

  /// Deliver Now is the Messages list's own button: Show opens the list at the message (Chase, 2026-11-03: "Hold, one click sends").
  private static func subAgentUnclear(_ pane: AskPane) -> CorcAsk? {
    guard let message = pane.messageHeldForSubAgent else { return nil }
    return CorcAsk(
      id: .codexSubAgentUnclear(pane: pane.id), kind: .messages,
      words: CorcAskWords.Template.codexSubAgentUnclear.filled(["pane": pane.label]),
      buttons: [yes(.show, .openMessages(message: message)), no(.later, .later)])
  }

  private static func playbookReview(_ playbook: AskPlaybook) -> CorcAsk {
    CorcAsk(
      id: .playbookReview(playbook.key), kind: .playbooks,
      words: CorcAskWords.Template.playbookReview.filled(["playbook": playbook.displayName]),
      buttons: [yes(.review, .openPlaybook(playbook.key)), no(.later, .later)])
  }

  private static let playbookState = CorcAsk(
    id: .playbookState, kind: .playbooks, words: CorcAskWords.Template.playbookState.filled(),
    buttons: [yes(.show, .openPlaybooksBanner), no(.later, .later)])

  /// Qualify only real, distinct conflicts whose basenames collide. Duplicate readings of one tab do not
  /// make a collision. Debug samples stay in the feed but never affect real-name decisions.
  private static func fileConflicts(_ conflicts: [AskFileConflict]) -> [CorcAsk] {
    let distinct = unique(conflicts, by: \.tab)
    let real = distinct.filter { !$0.isSample }
    let groups = Dictionary(grouping: real, by: { $0.tab.fileURL.lastPathComponent })
    let labels = groups.filter { $0.value.count > 1 }.mapValues { projectLabels(for: $0.map(\.tab.projectID)) }
    return distinct.map { conflict in
      let basename = conflict.tab.fileURL.lastPathComponent
      guard !conflict.isSample, let projectLabel = labels[basename]?[conflict.tab.projectID] else {
        return fileConflict(conflict, name: basename)
      }
      let name = "\(projectLabel) — \(conflict.displayName)"
      return fileConflict(conflict, name: name)
    }
  }

  /// The shortest trailing root components that distinguish the projects with colliding file names.
  /// A unique folder name stays a folder name; equal folder names gain only as much parent context as needed.
  private static func projectLabels(for ids: [String]) -> [String: String] {
    let roots = unique(ids, by: { $0 })
    let components = Dictionary(uniqueKeysWithValues: roots.map { id in
      (id, URL(fileURLWithPath: id).standardizedFileURL.pathComponents.filter { $0 != "/" })
    })
    return Dictionary(uniqueKeysWithValues: roots.map { id in
      let own = components[id, default: []]
      guard !own.isEmpty else { return (id, "/") }
      let width = (1...own.count).first { count in
        let label = own.suffix(count).joined(separator: "/")
        return roots.allSatisfy { other in
          other == id || components[other, default: []].suffix(count).joined(separator: "/") != label
        }
      } ?? own.count
      return (id, own.suffix(width).joined(separator: "/"))
    })
  }

  private static func fileConflict(_ conflict: AskFileConflict, name: String) -> CorcAsk {
    CorcAsk(
      id: .fileConflict(conflict.tab), kind: .fileConflict,
      words: CorcAskWords.Template.fileConflict.filled(["file": name]),
      buttons: [yes(.show, .showFile(conflict.tab)), no(.later, .later)])
  }

  private static let notificationsOff = CorcAsk(
    id: .notificationsOff, kind: .notificationsOff, words: CorcAskWords.Template.notificationsOff.filled(),
    buttons: [yes(.open, .openNotificationSettings), no(.later, .later)])

  // MARK: Parts

  static func yes(_ label: CorcAskWords.Label, _ route: CorcAskRoute) -> CorcAskButton {
    CorcAskButton(role: .yes, label: label.filled(), route: route)
  }

  static func no(_ label: CorcAskWords.Label, _ route: CorcAskRoute) -> CorcAskButton {
    CorcAskButton(role: .no, label: label.filled(), route: route)
  }

  /// The first of each key, in order.
  private static func unique<Element, Key: Hashable>(_ elements: [Element], by key: (Element) -> Key) -> [Element] {
    var seen: Set<Key> = []
    return elements.filter { seen.insert(key($0)).inserted }
  }
}
