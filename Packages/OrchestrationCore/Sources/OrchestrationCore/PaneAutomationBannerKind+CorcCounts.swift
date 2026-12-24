import SessionRotation

/// What a pane's banner says about its context and its usage limit, for Corc's counts-only summary (step 6 U3).
/// Both read the banner's kind, never its words. A rotation due for a usage reason, the budget or the owner is
/// neither: saying "near full" for it would send a model chasing a context problem that does not exist.
extension PaneAutomationBannerKind {
  /// The pane's session is at a usage limit: the limit banner, a rotation hold that leads with the limit, or a
  /// rotation that is due or pending because the account hit its limit.
  public var isAtUsageLimit: Bool {
    switch self {
    case .limit: true
    case .rotation(let state, let reason): state.isAtLimit || (state.isDue && reason == .usageLimit)
    default: false
    }
  }

  /// The pane's context is full or near full: a context state of the rotation, or a rotation that is due or
  /// pending for the context (no reason reads as the context, as the asks feed's words read it).
  public var isContextNearFull: Bool {
    guard case .rotation(let state, let reason) = self else { return false }
    return state.isContextFull || (state.isDueOrPending && Self.isContextReason(reason))
  }

  private static func isContextReason(_ reason: RotationReason?) -> Bool {
    switch reason {
    case nil, .context?, .contextFull?, .tokens?, .compaction?: true
    case .budget?, .usageNear?, .usageLimit?, .owner?: false
    }
  }
}

extension RotationBannerState {
  /// A rotation that is due or pending: its reason says why.
  fileprivate var isDueOrPending: Bool {
    switch self {
    case .dueAtNextPause, .rotatingAtNextPause, .askFirst, .dependentsRunning(isContextFull: false): true
    default: false
    }
  }

  /// Due or pending, including the dependents hold of a full context: the reason still says why it is due.
  fileprivate var isDue: Bool {
    if case .dependentsRunning = self { return true }
    return isDueOrPending
  }

  /// A state that is about a full context, whatever the reason.
  fileprivate var isContextFull: Bool {
    switch self {
    case .contextFull, .contextFullFailed, .unsentInputInFullSession, .buildingHandoff,
      .dependentsRunning(isContextFull: true):
      true
    default: false
    }
  }

  /// A state that leads with the usage limit.
  fileprivate var isAtLimit: Bool {
    switch self {
    case .unsentInputAtLimit, .retryHold(_, isAtLimit: true): true
    default: false
    }
  }
}
