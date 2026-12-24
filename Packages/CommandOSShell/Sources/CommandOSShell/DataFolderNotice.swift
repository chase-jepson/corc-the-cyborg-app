import Foundation

/// The one plain notice a launch shows about the data folder (plan §4.2, RN2 #5): when the folder did not move
/// although it should have (deferred, failed), or the disk holds a state the app does not repair (a conflict).
/// The words name the folders by their names in Application Support; `reveal` is what Show in Finder selects.
/// A move that ran, an earlier move, a fresh install and every Debug or snapshot row show nothing.
public struct DataFolderNotice: Equatable, Sendable {
  public let message: String
  /// The places Show in Finder selects; empty when the notice offers no Show in Finder (only Dismiss).
  public let reveal: [URL]

  public init(message: String, reveal: [URL] = []) {
    self.message = message
    self.reveal = reveal
  }

  /// The notice for `outcome` of a launch on `applicationSupport`; nil when the launch has nothing to say.
  public init?(outcome: DataFolderOutcome, applicationSupport: URL) {
    let old = CommandOSDataFolder.url(inApplicationSupport: applicationSupport)
    let new = CommandOSDataFolder.renamedURL(inApplicationSupport: applicationSupport)
    switch outcome.row {
    case .debugOverride, .snapshotRun, .debugWithoutMigrationRoot, .freshInstall, .alreadyMoved, .migrate:
      return nil
    case .deferred(let deferral):
      self.init(message: Self.words(deferral))
    case .conflict(let conflict):
      self.init(message: Self.words(conflict), reveal: Self.places(conflict, old: old, new: new))
    case .failed(let failure):
      self.init(message: Self.words(failure))
    }
  }

  private static let old = CommandOSDataFolder.oldFolderName
  private static let newName = CommandOSDataFolder.renamedFolderName

  private static func words(_ deferral: DataFolderDeferral) -> String {
    switch deferral {
    case .lockHeld, .otherAppRunning:
      "Another copy of Corc is open, so I did not move the data folder yet. Quit it. "
        + "I try again at the next start."
    case .lockCheckFailed, .lockNotChecked:
      "I could not check for another open copy, so I did not move the data folder yet. I try again at the next start."
    }
  }

  private static func words(_ conflict: DataFolderConflict) -> String {
    switch conflict {
    case .bothPresent:
      "I found two data folders, \(old) and \(newName). I moved nothing and kept using \(old). "
        + "Help ▸ Troubleshooting shows how to keep one."
    case .oldFolderAfterMove:
      // Never "remove the old one": after a restore by hand, the old name holds the live, newer data (review-rn2 S2a).
      "I found two data folders. \(newName) holds the record of the move, so I kept using it. I moved nothing. "
        + "Before you move either one, Help ▸ Troubleshooting shows how to check which one is newer."
    case .foreignLink, .oldIsNotAFolder:
      "\(old) is not a data folder I made. I left it alone and use \(newName). See Help ▸ Troubleshooting."
    case .linkWithoutNewFolder:
      "\(old) points to \(newName), but that folder is missing. I moved nothing. See Help ▸ Troubleshooting."
    case .newIsNotAFolder:
      "\(newName) is not a folder. I moved nothing. See Help ▸ Troubleshooting."
    }
  }

  private static func words(_ failure: DataFolderFailure) -> String {
    switch failure {
    case .renameFailed(let code):
      "I could not move the data folder (error \(code)). Your data is safe in \(old), and I use it for now. "
        + "I try again at the next start."
    case .couldNotInspect(_, let code):
      "I could not read where the data folder is (error \(code)). I moved nothing. I try again at the next start."
    }
  }

  /// What Show in Finder selects for a conflict: the names the words point at.
  private static func places(_ conflict: DataFolderConflict, old: URL, new: URL) -> [URL] {
    switch conflict {
    case .bothPresent, .oldFolderAfterMove: [old, new]
    case .foreignLink, .oldIsNotAFolder, .linkWithoutNewFolder: [old]
    case .newIsNotAFolder: [new]
    }
  }
}
