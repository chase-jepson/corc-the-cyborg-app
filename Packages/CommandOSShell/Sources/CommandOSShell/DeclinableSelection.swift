import SwiftUI

/// A List selection its owner may decline — leaving a project with unsaved tabs asks first, and Cancel
/// keeps the project. A List's table highlights the clicked row BEFORE SwiftUI asks the owner, so when
/// the owner declines, its value never changes, SwiftUI has nothing to push back, and the highlight
/// stays on a row that is not open. This keeps its own copy of what the List shows and, after a
/// declined request, puts the owner's value back into it: a real change, which SwiftUI applies to the
/// table.
public struct DeclinableSelection<ID: Hashable, Content: View>: View {
  private let current: () -> ID?
  private let request: (ID?) -> Void
  private let content: (Binding<ID?>) -> Content
  /// What the List shows: the owner's value, except between a request and the owner's answer.
  @State private var shown: ID?

  /// `current` reads the owner's value; `request` asks the owner to change it (it may decline).
  public init(
    current: @escaping () -> ID?, request: @escaping (ID?) -> Void,
    @ViewBuilder content: @escaping (Binding<ID?>) -> Content
  ) {
    self.current = current
    self.request = request
    self.content = content
    _shown = State(initialValue: current())
  }

  public var body: some View {
    content(Binding(get: { shown }, set: { requested in
      shown = requested
      request(requested)
      guard current() != requested else { return }
      // On the next turn, not now: setting it back in the same turn nets out to no change, and SwiftUI
      // would leave the table on the declined row.
      Task { @MainActor in shown = current() }
    }))
    // Open Project, Remove from Recents and the launch pick change the owner's value directly.
    .onChange(of: current()) { _, value in shown = value }
  }
}
