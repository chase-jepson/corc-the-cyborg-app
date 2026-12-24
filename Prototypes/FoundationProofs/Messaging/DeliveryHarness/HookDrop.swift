import Foundation

/// Parses a harness-owned hook drop file into `HookSignal`s. The drop file is append-only, one record
/// per line: `event<TAB>sessionID<TAB>ISO-8601`. Parsing is TOLERANT — a malformed or partial line is
/// SKIPPED, never fatal (A1-1 fail-open: a corrupt drop record must degrade the ladder to a lower
/// layer, never crash boundary detection).
public enum HookDropParser {
  public static func parse(_ text: String) -> [HookSignal] {
    // A fresh formatter per call keeps this concurrency-safe (ISO8601DateFormatter is not Sendable, so
    // it is never held as shared static state) — a Task 4 Swift 6 strict-concurrency gotcha.
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]

    var signals: [HookSignal] = []
    for rawLine in text.split(separator: "\n", omittingEmptySubsequences: true) {
      let columns = rawLine.split(separator: "\t", omittingEmptySubsequences: false)
      guard columns.count == 3 else { continue }
      guard let event = HookSignal.Event(rawValue: String(columns[0])) else { continue }
      let sessionID = String(columns[1])
      guard !sessionID.isEmpty else { continue }
      guard let timestamp = formatter.date(from: String(columns[2])) else { continue }
      signals.append(HookSignal(event: event, sessionID: sessionID, timestamp: timestamp))
    }
    return signals
  }
}

/// Anchored session correlation for a per-cell recipient (B2 day-2 fix). The hook drop is append-only and,
/// even per-cell, could carry a leftover record; more importantly a per-ACCOUNT drop accumulates PRIOR
/// runs' SessionStart/Stop records. A recipient's readiness + session-id correlation must therefore anchor
/// to a SessionStart AT OR AFTER this cell's recipient-LAUNCH instant — a stale prior-run SessionStart must
/// NOT satisfy readiness, and `freshSessionID` must NEVER pick one. Mirrors the busy DONE>task-start
/// freshness anchor. Pure — offline-provable. (The live caller floors the launch instant to the whole
/// second because the hook timestamps are whole-second ISO-8601, so a same-second SessionStart still
/// qualifies.)
public enum HookDropSignals {
  /// The newest SessionStart at or after `notBefore` — this cell's OWN fresh session — or nil if none is
  /// fresh (readiness must keep waiting; a stale-only drop yields nil).
  public static func freshSessionID(_ signals: [HookSignal], notBefore: Date) -> String? {
    // MUTATION POINT (B2-day2-anchor): the `>= notBefore` freshness anchor. Dropping it (accepting ANY
    // SessionStart) re-introduces the day-2 bug — readiness satisfied by a stale prior-run record and the
    // observer correlated to a stale session id, so a second cell degrades to process-backstop.
    let fresh = signals.filter { $0.event == .sessionStart && $0.timestamp >= notBefore }
    let newest = fresh.max { $0.timestamp < $1.timestamp }
    return newest?.sessionID
  }

  /// True once a SessionStart at or after `notBefore` exists — this cell's recipient has actually started.
  public static func hasFreshSessionStart(_ signals: [HookSignal], notBefore: Date) -> Bool {
    freshSessionID(signals, notBefore: notBefore) != nil
  }

  /// File-backed readiness for the cross-session self-pair recipient: true once its OWN SessionStart (at or
  /// after `notBefore`, the recipient-LAUNCH anchor) is recorded in the hook drop. A missing or unreadable
  /// drop → not ready (never a crash). The anchor is what stops a stale prior-run SessionStart in a
  /// per-account drop (`signals.tsv` accumulates across runs) from FALSELY satisfying readiness — the same
  /// latent day-2 bug the prompt-boundary path already fixed, now extended to the cross-session path.
  ///
  /// MUTATION POINT (xsession-anchor): dropping the anchor (accepting ANY recorded SessionStart) re-creates
  /// the un-anchored `hookDropHasSessionStart` behavior — a stale-only drop then falsely reports ready.
  public static func recipientHasStarted(hookDropPath: String, notBefore: Date) -> Bool {
    hasFreshSessionStart(
      HookDropParser.parse((try? String(contentsOfFile: hookDropPath, encoding: .utf8)) ?? ""),
      notBefore: notBefore)
  }
}
