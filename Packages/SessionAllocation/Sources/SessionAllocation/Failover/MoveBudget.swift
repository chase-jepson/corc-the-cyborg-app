import Foundation

/// Why an automatic usage move may not start (gate A15).
public enum MoveBudgetRefusal: Sendable, Equatable {
  /// PF8: this agent already moved this many times in the last 24 hours.
  case dailyBound(used: Int, limit: Int)
  /// I16: this agent already rotated on its own this many times in the last hour.
  case hourlyBound(used: Int, limit: Int)
  /// The rotation would never run an automatic move now, and the caller says why (core-three F5,
  /// review-f5 S1): "Rotation is set to Ask first in Settings ▸ Automation". The owner's Hand Off stays.
  case held(String)

  public var text: String {
    switch self {
    case .dailyBound(let used, let limit):
      "This session already moved \(used) of \(limit) times today, so it waits."
    case .hourlyBound(let used, let limit):
      "This session already rotated \(used) of \(limit) times this hour, so it waits."
    case .held(let reason):
      "\(reason.hasSuffix(".") ? String(reason.dropLast()) : reason), so this session waits."
    }
  }
}

/// Whether one usage move (a limit failover or an early handoff) may start.
public enum MoveAllowance: Sendable, Equatable {
  case allowed
  case refused(MoveBudgetRefusal)
}

/// The per-agent bounds on usage moves (plan S4 #6 `MoveBudget`, gate A15, PF8, I23), so sessions do
/// not bounce between Claude and Codex across windows. Every past move counts; only an automatic move
/// is refused at a bound — a move the owner clicks is the owner's call. Windows roll (the last 24
/// hours, the last hour): no time zone. `MoveQueue` runs the allowed moves one at a time per target.
public struct MoveBudget: Sendable, Equatable {
  public let dailyMoves: Int
  public let hourlyAutomaticRotations: Int

  public init(
    dailyMoves: Int = LimitDefaults.dailyUsageMoves,
    hourlyAutomaticRotations: Int = LimitDefaults.hourlyAutomaticRotations
  ) {
    self.dailyMoves = dailyMoves
    self.hourlyAutomaticRotations = hourlyAutomaticRotations
  }

  /// - Parameters:
  ///   - usageMoves: when this agent moved for usage, owner moves included.
  ///   - automaticRotations: when this agent rotated on its own for any reason, usage moves included
  ///     (the lineage's I16 count).
  public func allowance(
    isAutomatic: Bool, usageMoves: [Date], automaticRotations: [Date], now: Date
  ) -> MoveAllowance {
    guard isAutomatic else { return .allowed }
    let today = usageMoves.filter { Self.isWithin(Self.day, of: now, $0) }.count
    if today >= dailyMoves { return .refused(.dailyBound(used: today, limit: dailyMoves)) }
    let thisHour = automaticRotations.filter { Self.isWithin(Self.hour, of: now, $0) }.count
    if thisHour >= hourlyAutomaticRotations {
      return .refused(.hourlyBound(used: thisHour, limit: hourlyAutomaticRotations))
    }
    return .allowed
  }

  private static let day: TimeInterval = 24 * 60 * 60
  private static let hour: TimeInterval = 60 * 60

  /// `date` lies in the `span` before `now`. A date after `now` (a clock set back) counts too: fail
  /// toward fewer moves.
  private static func isWithin(_ span: TimeInterval, of now: Date, _ date: Date) -> Bool {
    now.timeIntervalSince(date) < span
  }
}
