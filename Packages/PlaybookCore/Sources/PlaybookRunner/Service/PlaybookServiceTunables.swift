import Foundation

/// The Playbooks service's own numbers (plan §3.10, A9), one line each. The guard's limits and the
/// audit model are `PlaybookTunables` (PlaybookCore).
public enum PlaybookServiceTunables {
  /// The scheduler looks for due slots this often (§3.10).
  public static let tickInterval: TimeInterval = 60
  /// Between two ticks, wall time ran this much further than awake time (`CLOCK_UPTIME_RAW` stops
  /// while the Mac sleeps): it slept, so a slot missed meanwhile waits the catch-up delay (D7), even
  /// when the wake notice comes after the tick. App Nap stretches ticks but not this gap.
  public static let sleepGap: TimeInterval = 60
  /// The library scan repeats this often while Corc is open (§3.10).
  public static let scanInterval: TimeInterval = 15 * 60
  /// PB-b: a scheduled run whose usage turns off or unreadable mid-run keeps running to its time limit
  /// (false) or stops like a usage stop (true). Chase 2026-10-01: keep running.
  public static let stopsMidRunWhenUsageUnknown = false
  /// Quit (O2): SIGTERM, then SIGKILL this long after it if the audit CLI still runs.
  public static let quitGrace: TimeInterval = 0.5
}
