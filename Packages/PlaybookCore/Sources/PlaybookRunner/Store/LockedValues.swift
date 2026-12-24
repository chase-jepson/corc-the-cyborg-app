import Foundation

/// A value set from a `@Sendable` closure and read after it ran.
final class Box<Value: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: Value?

  var value: Value? { lock.withLock { stored } }
  func set(_ value: Value) { lock.withLock { stored = value } }
}

/// How many run records a store read (`PlaybookRunStore.recordReads`).
final class RecordReadCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var stored = 0

  var count: Int { lock.withLock { stored } }
  func add() { lock.withLock { stored += 1 } }
}

final class Flag: @unchecked Sendable {
  private let lock = NSLock()
  private var stored = false

  var value: Bool { lock.withLock { stored } }
  func set(_ value: Bool) { lock.withLock { stored = value } }
}
