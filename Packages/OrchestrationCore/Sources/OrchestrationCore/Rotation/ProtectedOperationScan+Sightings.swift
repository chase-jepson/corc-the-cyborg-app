import Foundation
import SessionRotation

/// review-f3 round 3 N3: a background process holds a rotation only once two scans at least
/// `ProtectedOperation.heldAfter` apart saw it. `/bin/sh` execs a single command, so a status-line or hook
/// run shows under the CLI as its command (`node`), not as the hook shell the scan leaves out; held at
/// once, it delayed a rotation by a tick and flickered the banner. The git index lock holds at once.
///
/// A value type: `noting` returns the next sightings and what holds now. Times are the system uptime, so
/// a wall-clock step never ages a sighting. A process missing from a scan starts over when it shows again.
public struct ProtectedOperationSightings: Sendable, Equatable {
  private var firstSeen: [ProtectedOperation: TimeInterval] = [:]

  public init() {}

  public func noting(
    _ operations: [ProtectedOperation], atUptime now: TimeInterval
  ) -> (sightings: ProtectedOperationSightings, holding: [ProtectedOperation]) {
    var next = ProtectedOperationSightings()
    var holding: [ProtectedOperation] = []
    for operation in operations {
      guard operation.kind == .process else {
        holding.append(operation)
        continue
      }
      let first = firstSeen[operation] ?? now
      next.firstSeen[operation] = first
      if now - first >= ProtectedOperation.heldAfter { holding.append(operation) }
    }
    return (next, holding)
  }
}
