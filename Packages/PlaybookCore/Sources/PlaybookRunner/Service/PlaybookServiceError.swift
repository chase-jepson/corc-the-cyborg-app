import Foundation
import PlaybookCore

/// Why a Playbooks control did nothing. The window shows `localizedDescription`, so every case says
/// it in plain words.
public enum PlaybookServiceError: LocalizedError, Equatable, Sendable {
  /// Another Corc holds the scheduler lock (A7): this one runs and changes nothing.
  case schedulerElsewhere
  /// The last scan did not list this playbook.
  case notListed
  /// Listed, but it cannot run, and why.
  case cannotRun(String)
  /// Running or waiting to run already: one run at a time, never queued twice.
  case alreadyQueued
  /// A store or file error, described.
  case failed(String)

  public var errorDescription: String? {
    switch self {
    case .schedulerElsewhere:
      "Another copy of Corc runs the playbooks, so this one changes nothing. Use that one, or quit it and try again."
    case .notListed: "This playbook is not in the list any more. The list was refreshed."
    case .cannotRun(let reason): reason
    case .alreadyQueued: "This playbook is already running or waiting to run."
    case .failed(let reason): reason
    }
  }

  /// Any error as one the window can show.
  public static func wrapping(_ error: Error) -> PlaybookServiceError {
    if let error = error as? PlaybookServiceError { return error }
    return .failed(PlaybookRun.describe(error))
  }
}
