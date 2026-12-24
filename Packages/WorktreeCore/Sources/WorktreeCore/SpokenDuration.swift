import Foundation

extension Duration {
  /// "1 second", "120 seconds", "0.2 seconds" — for messages shown to the user.
  var spokenSeconds: String {
    let (seconds, attoseconds) = components
    let value = Double(seconds) + Double(attoseconds) / 1e18
    let number = value == value.rounded() ? String(Int(value)) : String(format: "%g", value)
    return number + (value == 1 ? " second" : " seconds")
  }
}
