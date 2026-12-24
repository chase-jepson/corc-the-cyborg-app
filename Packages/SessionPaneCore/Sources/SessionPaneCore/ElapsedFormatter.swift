/// Pure "time since launch" text for a cell header: `42s`, `12m`, `1h 05m`.
public enum ElapsedFormatter {
  public static func string(nanoseconds: UInt64) -> String {
    let seconds = nanoseconds / 1_000_000_000
    if seconds < 60 { return "\(seconds)s" }
    let minutes = seconds / 60
    if minutes < 60 { return "\(minutes)m" }
    let remainder = minutes % 60
    return "\(minutes / 60)h \(remainder < 10 ? "0" : "")\(remainder)m"
  }
}
