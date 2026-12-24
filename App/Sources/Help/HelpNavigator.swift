import Foundation
import Observation

/// Which topic the Help window should show next. A `Window` scene cannot take a value, so Help ▸
/// Keyboard Shortcuts sets a request here, then opens (or fronts) the window, which honours it.
@MainActor
@Observable
final class HelpNavigator {
  static let shared = HelpNavigator()

  /// A request to show `topicID`; each call is a new request, so asking twice for one topic still
  /// reselects it after the user moved away.
  struct Request: Equatable {
    let topicID: String
    let id = UUID()
  }

  private(set) var request: Request?

  func show(topicID: String) {
    request = Request(topicID: topicID)
  }

  /// The pending request, cleared so a later ⌘? does not replay it.
  func takeRequest() -> Request? {
    defer { request = nil }
    return request
  }
}
