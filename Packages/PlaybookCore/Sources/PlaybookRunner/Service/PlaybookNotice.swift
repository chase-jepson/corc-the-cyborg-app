import Foundation
import PlaybookCore

/// A playbook result notification (plan D2): only for a run worth one — new or reopened findings,
/// unreadable findings, a fence breach, a failure, a stop for usage, a self-pause. A quiet run, a stop
/// by Chase and a skipped slot post nothing. Its identifier names the run, so a click opens it (O2).
public struct PlaybookNotice: Equatable, Sendable {
  public let identifier: String
  public let title: String
  public let body: String

  /// nil when D2 says the run is quiet. `PlaybookRunRecord.isUnread` is D2's answer, set when the run
  /// ended; a run already shown (read) posts nothing either.
  public static func make(for record: PlaybookRunRecord) -> PlaybookNotice? {
    guard let outcome = record.outcome, record.isUnread else { return nil }
    let name = PlainTextLine.cleaned(record.playbookName ?? record.playbook.id)
    return PlaybookNotice(
      identifier: PlaybookNoticeID.make(key: record.playbook, runID: record.runID),
      title: "\(name): \(outcome.shortText)", body: outcome.detailText(record.fenceFacts) + pausedText(record, outcome))
  }

  /// What a self-pause asks of Chase. After a model not found the way back is Fix → Approve Changes →
  /// Resume: the new name puts the playbook in Needs review, where Resume is off (R18).
  private static func pausedText(_ record: PlaybookRunRecord, _ outcome: PlaybookRunOutcome) -> String {
    guard record.pausedItself else { return "" }
    if case .modelNotFound = outcome.result, !outcome.isFenceBreach {
      return " The playbook paused itself: after you fix the name, approve the change in Playbooks, then resume it."
    }
    return " The playbook paused itself: resume it in Playbooks."
  }
}

/// The run a notification names, in its request identifier (O2): `commandos.playbook.run:` plus the
/// key and run id as base64 JSON. Anything else reads as no run.
public enum PlaybookNoticeID {
  static let prefix = "commandos.playbook.run:"

  private struct Payload: Codable {
    let repository: String
    let projectSubpath: String
    let id: String
    let runID: String
  }

  public static func make(key: PlaybookKey, runID: String) -> String {
    let payload = Payload(repository: key.repository, projectSubpath: key.projectSubpath, id: key.id, runID: runID)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data = (try? encoder.encode(payload)) ?? Data()
    return prefix + data.base64EncodedString()
  }

  /// The playbook and run id; nil for an identifier this did not make, or one that names no valid run.
  public static func parse(_ identifier: String) -> (key: PlaybookKey, runID: String)? {
    guard identifier.hasPrefix(prefix), let data = Data(base64Encoded: String(identifier.dropFirst(prefix.count))),
      let payload = try? JSONDecoder().decode(Payload.self, from: data),
      PlaybookRunStore.isRunID(payload.runID), PlaybookID.problem(payload.id) == nil
    else { return nil }
    return (PlaybookKey(repository: payload.repository, projectSubpath: payload.projectSubpath, id: payload.id), payload.runID)
  }
}
