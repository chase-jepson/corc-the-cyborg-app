import CommandOSShell
import Foundation

/// What the launch sweep needs after a crash to find the audit CLI's processes that left its process
/// group (PP3, O5, A4): the environment tag every process of the run starts with, and each
/// descendant the run's tree watch recorded, with its start time. `run.json` has it before the CLI
/// runs, and gets it again each time the watch records new descendants.
public struct RunProcessTree: Codable, Equatable, Sendable {
  /// `run.json` keeps at most this many descendants. Short-lived ones (Claude's `rg` per search) would
  /// fill it, so gone ones make room first: a gone process can't be killed, and its pid and start
  /// time never name a process again.
  public static let descendantLimit = 256

  /// `COMMANDOS_AUDIT_RUN`'s value in the CLI's environment (`AuditEnvironment.runTagVariable`): a
  /// fresh UUID per run, so no other run's process and no stranger carries it.
  public let environmentTag: String
  /// In the order the watch recorded them.
  public internal(set) var descendants: [ProcessStartIdentity]
  /// Descendants the watch recorded that `run.json` could not keep: `descendantLimit` still present
  /// ones were on record already. Not 0 means the record is not the whole tree.
  public internal(set) var unrecordedDescendants: Int

  public init(environmentTag: String) {
    self.environmentTag = environmentTag
    descendants = []
    unrecordedDescendants = 0
  }

  /// The tag as the sweep may look for it: `NAME=value`, and only for a value that is a UUID — a
  /// damaged or hand-edited `run.json` must not send it after any other process.
  public var environmentEntry: String? {
    guard UUID(uuidString: environmentTag) != nil else { return nil }
    return "\(AuditEnvironment.runTagVariable)=\(environmentTag)"
  }

  /// With `found` added, each process once. At the limit, recorded ones no longer present are dropped
  /// first; what still does not fit is counted in `unrecordedDescendants`.
  func recording(
    _ found: [ProcessStartIdentity], isPresent: (ProcessStartIdentity) -> Bool = { $0.isStillPresent }
  ) -> RunProcessTree {
    var tree = self
    var new: [ProcessStartIdentity] = []
    for candidate in found where !(tree.descendants + new).contains(where: { $0.isSameProcess(as: candidate) }) {
      new.append(candidate)
    }
    guard !new.isEmpty else { return self }
    if tree.descendants.count + new.count > Self.descendantLimit {
      tree.descendants = tree.descendants.filter(isPresent)
    }
    let room = max(0, Self.descendantLimit - tree.descendants.count)
    tree.descendants += new.prefix(room)
    tree.unrecordedDescendants += max(0, new.count - room)
    return tree
  }
}
