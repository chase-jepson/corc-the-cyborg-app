import AgentSignalsCore
import Foundation
import SessionAllocation

/// Everything that must still name the same natural observation before a
/// delayed sample is read or its save callback completes.
public struct LimitScreenCaptureContext: Sendable, Equatable {
  public let monitor: ObjectIdentifier
  public let serviceEpoch: UUID
  public let account: Subscription
  public let machine: AgentInputStateMachine
  public let state: AgentInputState
  public let rolloutPath: String?
  public let threadFollow: Int

  public init(monitor: AnyObject, serviceEpoch: UUID, account: Subscription,
    machine: AgentInputStateMachine, state: AgentInputState, rolloutPath: String? = nil,
    threadFollow: Int = 0) {
    self.monitor = ObjectIdentifier(monitor)
    self.serviceEpoch = serviceEpoch
    self.account = account
    self.machine = machine
    self.state = state
    self.rolloutPath = rolloutPath
    self.threadFollow = threadFollow
  }

  /// A disk callback reports bytes gathered earlier. A later turn or owner key
  /// cannot change those bytes, but a new monitor or service must reject its token.
  public func sameRecorder(as other: Self) -> Bool {
    monitor == other.monitor && serviceEpoch == other.serviceEpoch && account == other.account
  }
}

/// The screen samples allowed by one natural report. Its first rows can predate
/// the limit drawing; only a later look with the same pane context selects rows.
/// A callback never reads the pane.
public struct LimitScreenCapturePlan: Sendable {
  public let request: LimitScreenRecordingRequest
  public let first: CodexLimitCapture.Look

  public init(request: LimitScreenRecordingRequest, first: CodexLimitCapture.Look) {
    self.request = request
    self.first = first
  }

  /// Called synchronously from the drain that carried the natural report.
  public static func begin(request: LimitScreenRecordingRequest, at: Date, screenIsCurrent: Bool = true,
    screen: () -> PaneScreen?) -> LimitScreenCapturePlan {
    LimitScreenCapturePlan(request: request,
      first: CodexLimitCapture.Look(name: "at-the-limit", at: at,
        screen: screenIsCurrent && !request.linesOnly ? screen() : nil))
  }

  public var needsSecondLook: Bool { !request.linesOnly }

  /// The recorder may still save the original limit lines after a new turn or
  /// owner key. Only the screen sample is lost. A new monitor or service cancels it.
  public func captureLater(at: Date, recorderIsCurrent: Bool, screenIsCurrent: Bool, screen: () -> PaneScreen?,
    cliVersion: String?, rolloutPath: String?, rolloutByteLimit: UInt64? = nil,
    rolloutSource: JSONLSourceBoundary? = nil, confirmedExit: Bool = false) -> CodexLimitCapture? {
    guard needsSecondLook, recorderIsCurrent else { return nil }
    return capture(second: CodexLimitCapture.Look(name: "a-moment-later", at: at,
      screen: screenIsCurrent ? screen() : nil),
      contextIsCurrent: true, cliVersion: cliVersion, rolloutPath: rolloutPath,
      rolloutByteLimit: rolloutByteLimit, rolloutSource: rolloutSource,
      confirmedExit: confirmedExit)
  }

  public func capture(
    second: CodexLimitCapture.Look?, contextIsCurrent: Bool, cliVersion: String?, rolloutPath: String?,
    rolloutByteLimit: UInt64? = nil, rolloutSource: JSONLSourceBoundary? = nil,
    confirmedExit: Bool = false
  ) -> CodexLimitCapture? {
    guard contextIsCurrent else { return nil }
    if request.linesOnly {
      return CodexLimitCapture(kind: request.kind, at: first.at, cliVersion: cliVersion,
        looks: [first], rolloutPath: rolloutPath, rolloutByteLimit: rolloutByteLimit,
        rolloutSource: rolloutSource)
    }
    guard let second else { return nil }
    // A failed turn owns its already frozen lines when a confirmed child exit
    // prevents the late look. An ordinary no-view retry still needs visible rows.
    if request.needsVisibleFirstLook && second.screen?.rows.isEmpty != false &&
      !request.preserveMetadata && !(request.source == .failedTurn && confirmedExit) {
      return nil
    }
    // The first rows can still be ordinary output at a typed failure. The later
    // look is the only screen selected for this physical episode; if its context
    // changed, the first look remains metadata-free lines-only evidence.
    let unselectedFirst = CodexLimitCapture.Look(name: first.name, at: first.at, screen: nil)
    return CodexLimitCapture(kind: request.kind, at: first.at, cliVersion: cliVersion,
      looks: [unselectedFirst, second], rolloutPath: rolloutPath, rolloutByteLimit: rolloutByteLimit,
      rolloutSource: rolloutSource)
  }
}

/// A drain is delivered after its entire signal batch has changed the pane.
/// A request for an earlier failure must not use the screen of a later turn.
public enum LimitScreenCaptureGate {
  public static func allowsImmediateRows(
    for request: LimitScreenRecordingRequest, events: [PaneSignalEvent], machine: AgentInputStateMachine
  ) -> Bool {
    guard let source = request.sourceEventIndex else {
      // A block learned from the pane's already folded state has no signal in
      // this drain. Only metadata may follow that observation.
      return !events.contains { invalidatesRows($0) }
    }
    guard events.indices.contains(source), case .signal(let signal) = events[source] else { return false }
    switch (request.source, request.kind, signal.kind) {
    case (.failedTurn, .otherFailure, .turnFailed): break
    case (.failedTurn, .usageLimit, .turnFailed(let failure)):
      guard case .usageLimit = failure.kind else { return false }
    case (.cleanEnd, .usageLimit, .turnEnded), (.cleanEnd, .usageLimit, .turnAborted),
      (.cleanEnd, .usageLimit, .limitReported): break
    default: return false
    }
    if let ownerAt = machine.lastUserInputAt, ownerAt >= signal.at { return false }
    return !events.dropFirst(source + 1).contains { event in
      if case .signal(let later) = event, case .limitReported(let detail) = later.kind,
        case .turnFailed(let failure) = signal.kind,
        case .usageLimit(let original) = failure.kind,
        detail.subscription == original.subscription, detail.window == original.window,
        detail.resetsAt == original.resetsAt {
        // The same turn supplied its limit detail after the failure. A start,
        // end, prompt, different limit, or thread switch still ends this look.
        return false
      }
      return invalidatesRows(event)
    }
  }

  private static func invalidatesRows(_ event: PaneSignalEvent) -> Bool {
    switch event {
    case .codexThreadSwitched, .codexRolloutReset, .codexGoalTurnStarted, .processExited, .prompt, .signal: return true
    case .statusLine, .turn, .stopReply: return false
    }
  }
}
