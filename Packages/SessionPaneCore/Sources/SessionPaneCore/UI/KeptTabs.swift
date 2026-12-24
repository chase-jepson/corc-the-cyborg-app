import SwiftUI

/// Shows one tab while keeping every tab built, so what a tab holds — a pick, a message, a launched
/// agent — survives switching away and back. A `switch` over the tabs would rebuild the tab shown
/// again (SwiftUI structural identity) and lose its state, and run its `onAppear` again (review
/// 2026-09-30, the Agents sheet). Each tab is told whether it is shown, to stop what only a shown tab
/// may do (hold a terminal, refresh a list). A hidden tab is also disabled, so its keyboard shortcuts
/// (Return launches an agent) never fire from another tab.
public struct KeptTabs<Tab: Hashable & CaseIterable, Content: View>: View where Tab.AllCases: RandomAccessCollection {
  private let selection: Tab
  private let content: (Tab, Bool) -> Content

  public init(selection: Tab, @ViewBuilder content: @escaping (_ tab: Tab, _ isShown: Bool) -> Content) {
    self.selection = selection
    self.content = content
  }

  public var body: some View {
    ZStack {
      ForEach(Array(Tab.allCases), id: \.self) { tab in
        let isShown = tab == selection
        content(tab, isShown)
          .opacity(isShown ? 1 : 0)
          .allowsHitTesting(isShown)
          .disabled(!isShown)
          .accessibilityHidden(!isShown)
      }
    }
  }
}
