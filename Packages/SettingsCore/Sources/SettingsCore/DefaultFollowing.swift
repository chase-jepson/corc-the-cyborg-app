/// A form value that starts on a Settings default and follows it until Chase picks one; after that it
/// keeps the pick (owner ruling 2026-09-30: New Session keeps the last pick).
public struct DefaultFollowing<Value: Equatable & Sendable>: Equatable, Sendable {
  public private(set) var value: Value
  /// Chase set this value since it was created or last reset.
  public private(set) var isPicked = false

  public init(default value: Value) {
    self.value = value
  }

  /// Chase set it: from now on the default no longer moves it.
  public mutating func pick(_ value: Value) {
    self.value = value
    isPicked = true
  }

  /// The Settings default changed: follow it, unless Chase already picked a value.
  public mutating func defaultChanged(to value: Value) {
    guard !isPicked else { return }
    self.value = value
  }

  /// Code replaced the value (a provider change takes that provider's default model): it follows the
  /// default again.
  public mutating func reset(to value: Value) {
    self.value = value
    isPicked = false
  }
}
