import Foundation

/// How deeply JSON nests, found by a flat byte scan before any decode. Every JSON decoder here (and
/// AgentSignalsCore's) recurses once per level, and a helper thread's stack is finite: input nested
/// past `maximum` is refused unread — the hook and the status line spool it as unreadable, the MCP
/// server and the bridge answer a parse error — so no input can overflow a stack.
public enum JSONDepth {
  /// Far deeper than any hook, status-line or tool payload C0 saw (under 10).
  public static let maximum = 64

  /// True when `data` opens more than `limit` arrays or objects at once. Brackets inside strings
  /// don't count; the bytes need not be valid JSON.
  public static func exceeds(_ data: Data, limit: Int = maximum) -> Bool {
    var depth = 0
    var isInString = false
    var isEscaped = false
    for byte in data {
      if isInString {
        if isEscaped {
          isEscaped = false
        } else if byte == UInt8(ascii: "\\") {
          isEscaped = true
        } else if byte == UInt8(ascii: "\"") {
          isInString = false
        }
        continue
      }
      switch byte {
      case UInt8(ascii: "\""): isInString = true
      case UInt8(ascii: "["), UInt8(ascii: "{"):
        depth += 1
        if depth > limit { return true }
      case UInt8(ascii: "]"), UInt8(ascii: "}"): depth = max(0, depth - 1)
      default: break
      }
    }
    return false
  }
}
