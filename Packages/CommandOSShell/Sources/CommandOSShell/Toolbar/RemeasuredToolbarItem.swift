import SwiftUI

/// A toolbar item that is built anew whenever `key` changes, so the toolbar measures it again.
///
/// QA F7 (2026-09-30): the waiting item beside the title read "qa-al…" for "qa-alpha" in a capsule
/// exactly as wide as "qa-beta", the name it first showed: on screen, the toolbar kept a SwiftUI
/// item's first width after its label changed. It measures an item when it is added (the first name
/// always fit), so keying the item by its label gives each label a freshly measured item. (Off screen,
/// the toolbar did re-measure a changed label, so the stale width itself could not be reproduced
/// headless; `RemeasuredToolbarItemTests` pins the new item.)
public struct RemeasuredToolbarItem<Key: Hashable, Content: View>: ToolbarContent {
  private let key: Key
  private let placement: ToolbarItemPlacement
  private let content: () -> Content

  public init(key: Key, placement: ToolbarItemPlacement = .automatic, @ViewBuilder content: @escaping () -> Content) {
    self.key = key
    self.placement = placement
    self.content = content
  }

  public var body: some ToolbarContent {
    ForEach([key], id: \.self) { _ in
      ToolbarItem(placement: placement, content: content)
    }
  }
}
