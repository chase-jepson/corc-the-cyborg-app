import Foundation
import Observation

/// Where an agent launched from the New Session popover runs (P1): in the project folder itself, or
/// in its own copy of the repository (a new `cos/…` worktree).
enum LaunchLocation: String, CaseIterable, Identifiable {
  case yourFolder
  case ownCopy

  var id: String { rawValue }

  var label: String {
    switch self {
    case .yourFolder: "Your folder"
    case .ownCopy: "Own copy"
    }
  }

  /// P1: Own copy only when another agent is already live in the folder; the user's pick wins.
  static func resolved(choice: LaunchLocation?, isFolderOccupied: Bool) -> LaunchLocation {
    choice ?? (isFolderOccupied ? .ownCopy : .yourFolder)
  }
}

/// The in-flight part of an Own-copy launch, shown beside the disabled Launch button. A class so the
/// creator's `onQueued` callback (called off the main thread) can hop back and update it.
@MainActor
@Observable
final class OwnCopyLaunchState {
  enum Phase: Equatable {
    case idle
    case creating
    /// Another copy of the same repository is still being made; this one is next.
    case queued
  }

  private(set) var phase: Phase = .idle

  var isBusy: Bool { phase != .idle }

  var statusText: String? {
    switch phase {
    case .idle: nil
    case .creating: "Creating copy…"
    case .queued: "Waiting for another copy to finish…"
    }
  }

  func begin() { phase = .creating }
  func finish() { phase = .idle }

  /// Safe to call from any thread.
  nonisolated func markQueued() {
    Task { @MainActor in
      if self.phase == .creating { self.phase = .queued }
    }
  }
}

/// The in-flight part of an agent launch in the project's folder (review-kickoff LOW-4). It runs off the main thread
/// (K1c, `AgentLauncher.launch`) and is up in milliseconds; until it is up or has failed, Launch is off, and one still
/// starting after `slowAfter` says so beside it.
@MainActor
@Observable
final class FolderLaunchState {
  static let slowAfter: Duration = .milliseconds(500)
  static let slowText = "Starting agent…"

  private(set) var isBusy = false
  private(set) var isSlow = false
  /// Which launch a pending "slow" mark belongs to: a later one never takes an earlier one's.
  private var launch = 0

  var statusText: String? { isSlow ? Self.slowText : nil }

  func begin() {
    launch += 1
    isBusy = true
    isSlow = false
    let started = launch
    Task { [weak self] in
      try? await Task.sleep(for: Self.slowAfter)
      guard let self, self.launch == started, self.isBusy else { return }
      self.isSlow = true
    }
  }

  func finish() {
    isBusy = false
    isSlow = false
  }
}
