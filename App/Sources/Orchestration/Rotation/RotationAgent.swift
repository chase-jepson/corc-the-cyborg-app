import AgentStateCore
import Foundation
import SessionRotation

/// One agent's rotation in the App (core-three F3): its `RotationCoordinator`, fed in order through one
/// pipeline — observations, pane activity (A9), Chase's Rotate To and the owner's commands — so a turn
/// start never overtakes the observation before it. Statuses come back numbered, and only a newer one is
/// applied.
@MainActor
final class RotationAgent {
  enum Input: Sendable {
    case observe(RotationObservation)
    case activity(AgentActivity, AgentRef)
    /// The owner's toggle went off for this agent's pane (`RotationCoordinator.typingWentOff`).
    case typingWentOff
    /// Rotate To, or F5's Hand Off: the owner's move, with its reason (`.owner`, or a usage limit's).
    case rotate(RotationTarget, HandoffOrigin, RotationReason)
    /// F5 stopped its automatic move: a run of the move's reason, before cutover, rolls back with the
    /// rollback (review-f5d S-c); the coordinator checks the reason (L-a). The pipeline never waits for that
    /// run to end: the record a stopped run waits for comes next in this pipeline (review-rot2 LOW-1).
    case interrupt(RotationRollback, ifRunning: RotationReason)
    /// F5 stopped the owner's move it sent: only that move's request and run stop; a newer owner request
    /// goes on (review-f5d round 3 LOW-2).
    case withdraw(RotationTarget, RotationReason)
    /// A banner button or Rotate Now, applied when it is sent (review-f3 B4).
    case command(OwnerCommand)
    /// Rotate Anyway on the pane's banner, with what that banner named (lane-mark13 item 4).
    case rotateAnyway(RotateAnywayClick?)
    /// Dismiss on a Done banner that kept a note (`RotationCoordinator.dismissDone`).
    case dismissDone
  }

  let agentID: AgentID
  let coordinator: RotationCoordinator
  /// The generation the agent's lineage names active, as this run last read it: the one observed, the
  /// one whose pane shows the banner.
  var activeGeneration: Generation
  private(set) var status = RotationStatus.nominal
  private var appliedSequence = 0
  /// When the status turned `rotated` (the Done banner's 10 s).
  var rotatedAt: Date?
  private let inputs: AsyncStream<Input>.Continuation
  private let pipeline: Task<Void, Never>

  init(agentID: AgentID, activeGeneration: Generation, environment: (@escaping RotationEnvironment.StatusSink) -> RotationEnvironment) {
    self.agentID = agentID
    self.activeGeneration = activeGeneration
    let sequencer = StatusSequencer()
    let relay = StatusRelay()
    let (stream, continuation) = AsyncStream<Input>.makeStream()
    inputs = continuation
    let coordinator = RotationCoordinator(
      agent: agentID,
      environment: environment { status in
        let sequence = sequencer.next()
        Task { @MainActor in relay.agent?.received(status, sequence: sequence) }
      })
    self.coordinator = coordinator
    pipeline = Task {
      for await input in stream {
        switch input {
        case .observe(let observation): await coordinator.observe(observation)
        case .activity(let activity, let agent): await coordinator.activity(activity, of: agent)
        case .typingWentOff: await coordinator.typingWentOff()
        case .rotate(let target, let origin, let reason):
          await coordinator.rotate(to: target.account, model: target.model, reason: reason, handoff: origin)
        case .interrupt(let rollback, let reason): await coordinator.interruptWithoutWaiting(rollback, ifRunning: reason)
        case .withdraw(let target, let reason): await coordinator.withdraw(to: target, reason: reason)
        case .command(let command): await coordinator.command(command)
        case .rotateAnyway(let clicked): await coordinator.rotateAnyway(clicked)
        case .dismissDone: await coordinator.dismissDone()
        }
      }
    }
    relay.agent = self
  }

  /// Called with each status the coordinator publishes, newest last.
  var onStatus: ((RotationStatus, _ previous: RotationStatus) -> Void)?

  func send(_ input: Input) {
    inputs.yield(input)
  }

  func stop() {
    inputs.finish()
    pipeline.cancel()
  }

  private func received(_ status: RotationStatus, sequence: Int) {
    guard sequence > appliedSequence else { return }
    appliedSequence = sequence
    let previous = self.status
    self.status = status
    if status.phase == .rotated, previous.phase != .rotated { rotatedAt = Date() }
    onStatus?(status, previous)
  }
}

extension RotationEnvironment {
  typealias StatusSink = @Sendable (RotationStatus) -> Void
}

/// Where a status goes once it reaches the main actor; weak, so a stopped agent is let go.
private final class StatusRelay: @unchecked Sendable {
  @MainActor weak var agent: RotationAgent?
}

/// Numbers the statuses in the order the coordinator publishes them (it publishes on its own actor, so
/// the order is its).
private final class StatusSequencer: @unchecked Sendable {
  private let lock = NSLock()
  private var last = 0

  func next() -> Int {
    lock.withLock {
      last += 1
      return last
    }
  }
}
