import Foundation

/// Each open tab's `EditorViewState`, kept by its project's workspace while the app runs — never across
/// a relaunch. An immutable value, like `EditorTabs`: every operation returns a new one.
public struct EditorViewStates: Equatable, Sendable {
  private var states: [URL: EditorViewState]

  public init() {
    states = [:]
  }

  private init(states: [URL: EditorViewState]) {
    self.states = states
  }

  /// Where the tab for `url` was left, if it was shown before.
  public subscript(url: URL) -> EditorViewState? {
    states[url]
  }

  /// Keeps `state` for the tab for `url`.
  public func remembering(_ state: EditorViewState, for url: URL) -> EditorViewStates {
    var next = states
    next[url] = state
    return EditorViewStates(states: next)
  }

  /// Keeps only the states of `urls`, the open tabs: a closed tab's state goes with it.
  public func keepingOnly(_ urls: [URL]) -> EditorViewStates {
    let open = Set(urls)
    return EditorViewStates(states: states.filter { open.contains($0.key) })
  }

  /// Follows a rename or move of `old` — a file, or a folder holding open files — to `new`, as
  /// `EditorTabs.retargeting` moves their tabs.
  public func retargeting(movedFrom old: URL, to new: URL) -> EditorViewStates {
    var next: [URL: EditorViewState] = [:]
    for (url, state) in states {
      next[MovedURL.url(url, movedFrom: old, to: new) ?? url] = state
    }
    return EditorViewStates(states: next)
  }
}
