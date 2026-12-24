import CommandOSShell
import Foundation
import SessionAllocation
import TerminalCore

/// Where Sign In… finds an account's sign-in session (PP4 review N1). One runs per account at a time
/// (`AgentSignInSessions`), in the project it started in, and a project's grid shows only its own
/// sessions. So New Session's Sign In… for an account whose sign-in already runs in another project
/// asks what to do (Chase's R15, 2026-10-02), instead of adding it to a grid that drops it at once.
public enum SignInPanePlace: Sendable, Equatable {
  /// It runs in the asking project: show it there.
  case here
  /// It runs in another project: Chase chooses — go there, start a new one here, or cancel.
  case elsewhere(SignInElsewhere)

  /// `sessionProjectID`: the project the sign-in session runs in (its folder path). `projectName`: that
  /// project's title as the project menu shows it ("app — a" when two recents share a name), nil when it
  /// is no longer in recents — then its folder's name.
  public static func of(
    sessionProjectID: String, askingProjectID: String, provider: Provider, projectName: String?
  ) -> SignInPanePlace {
    guard sessionProjectID != askingProjectID else { return .here }
    let name = projectName ?? URL(fileURLWithPath: sessionProjectID).lastPathComponent
    return .elsewhere(SignInElsewhere(projectID: sessionProjectID, projectName: name, provider: provider))
  }
}

/// The alert for Sign In… in project B while that account's sign-in is open in project A (R15).
public struct SignInElsewhere: Sendable, Equatable {
  /// Project A: the folder path the open sign-in runs in.
  public let projectID: String
  public let projectName: String
  public let provider: Provider

  public init(projectID: String, projectName: String, provider: Provider) {
    self.projectID = projectID
    self.projectName = projectName
    self.provider = provider
  }

  /// "A Claude sign-in is already open in “A”."
  public var title: String {
    "A \(provider.displayName) sign-in is already open in “\(projectName)”."
  }

  public var message: String {
    "Starting a new sign-in here closes that one first."
  }

  /// "Go to “A”".
  public var goToTitle: String {
    "Go to “\(projectName)”"
  }

  public static let startNewTitle = "Start a New Sign-In Here"

  /// Said when the old sign-in did not stop, so no new one started: two logins must never race on the
  /// credential files.
  public var didNotStopMessage: String {
    "The old \(provider.displayName) sign-in in “\(projectName)” didn't stop, so no new one started."
  }

  /// How "Go to" reaches project A: select it while it is in recents; otherwise open its folder again,
  /// which puts it back in recents — its grid still shows the sign-in session (R15).
  public func destination(recents: [ProjectContext]) -> SignInDestination {
    recents.contains { $0.id == projectID }
      ? .select(projectID) : .reopen(URL(fileURLWithPath: projectID, isDirectory: true))
  }
}

/// Where "Go to" takes Chase.
public enum SignInDestination: Sendable, Equatable {
  case select(ProjectContext.ID)
  case reopen(URL)
}

/// "Start a New Sign-In Here" (R15): the old sign-in session ends first, and the new one starts only
/// when the old one's processes are all gone — two logins must never race on the credential files.
public enum SignInReplacement {
  /// `report`: the old pane's teardown, or nil when it was no longer registered (nothing to stop). A
  /// refusal is a process teardown would not signal because it is not the pane's own (a stranger or a
  /// recycled pid): not a login.
  public static func mayStartNew(after report: TeardownReport?) -> Bool {
    report?.survivors.isEmpty ?? true
  }

  /// When processes outlived the teardown, the account stays held — no new sign-in for it — while any
  /// of them still runs (review-ask LOW-3). `survivors`: their identities, read right after the
  /// teardown. `live` reads a pid's identity now; nil means gone. A pid that now names another process
  /// (another start time) counts as gone, so a recycled pid never holds the account for good.
  public static func isStillHeld(by survivors: [ProcessIdentity], live: (pid_t) -> ProcessIdentity?) -> Bool {
    survivors.contains { survivor in live(survivor.pid).map(survivor.isSameProcess(as:)) ?? false }
  }
}
