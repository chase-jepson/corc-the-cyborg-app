import Observation

/// Observation by key (review-f1 B8): a view that reads through `access(_:)` for one key redraws when
/// that key changes, never when another key does. A dictionary on an `@Observable` is ONE property to
/// Observation, so any pane's change redrew every grid cell that read any pane — up to 4 times a second
/// with 6–12 agents. Each key is its own key path (`\.[key]`), so the registrar tells only its readers.
@MainActor
public final class KeyedObservationRegistrar<Key: Hashable & Sendable>: Observable {
  private let registrar = ObservationRegistrar()

  public init() {}

  /// Inside a view's body (or `withObservationTracking`): the view is told when `key` changes.
  public func access(_ key: Key) {
    registrar.access(self, keyPath: \.[key])
  }

  /// `key` changed: only the readers of `key` are told.
  public func withMutation<T>(of key: Key, _ mutation: () throws -> T) rethrows -> T {
    try registrar.withMutation(of: self, keyPath: \.[key], mutation)
  }

  /// Each key's own key path; it holds nothing.
  private subscript(key: Key) -> Key { key }
}

/// Values by key, each observed on its own (`KeyedObservationRegistrar`): reading `self[key]` in a view's
/// body redraws that view when `key`'s value changes, never when another key's does. Setting an equal
/// value tells no one.
@MainActor
public final class KeyedObservable<Key: Hashable & Sendable, Value: Equatable> {
  private let observation = KeyedObservationRegistrar<Key>()
  private var values: [Key: Value] = [:]

  public init() {}

  /// `key`'s value, nil when it has none.
  public subscript(key: Key) -> Value? {
    observation.access(key)
    return values[key]
  }

  /// Sets `key`'s value, or removes it (nil). Only `key`'s readers are told, and only of a change.
  public func set(_ value: Value?, for key: Key) {
    guard values[key] != value else { return }
    observation.withMutation(of: key) { values[key] = value }
  }
}
