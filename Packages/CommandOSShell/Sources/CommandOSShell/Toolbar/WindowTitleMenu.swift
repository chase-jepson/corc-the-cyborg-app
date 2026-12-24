import SwiftUI

/// The window title as a menu: the title over its subtitle, in the system title's fonts, with a small
/// chevron; a click opens `content`. Pair it with `windowTitleMenuReplacesTitle()`.
///
/// QA F5 (2026-09-30): clicking the project name never opened the project menu. macOS builds nothing
/// for `toolbarTitleMenu` in a window that is not a document's: Apple documents that menu for iOS and
/// iPadOS only, and a probe of a macOS 27 title bar found the same views, items and accessibility
/// actions with and without it (no menu, no button, no press). So this item stands in for the system
/// title, which `windowTitleMenuReplacesTitle()` hides; the window keeps its title for the Window menu,
/// Mission Control and VoiceOver's window name.
///
/// Each title is its own toolbar item (`RemeasuredToolbarItem`), so a longer name after a switch is
/// measured afresh. The system title also filled the width between the leading and trailing items;
/// `TrailingToolbarItems` does that now, from the split view's detail column. This item brings no
/// flexible space of its own (`TrailingToolbarItems` says why it must not).
@available(macOS 26, *)
public struct WindowTitleMenu<MenuContent: View>: ToolbarContent {
  private let title: String
  private let subtitle: String
  private let help: String
  private let content: () -> MenuContent

  public init(title: String, subtitle: String, help: String, @ViewBuilder content: @escaping () -> MenuContent) {
    self.title = title
    self.subtitle = subtitle
    self.help = help
    self.content = content
  }

  public var body: some ToolbarContent {
    if #available(macOS 26.1, *) {
      // The last item to move into the overflow menu, with New Session.
      item.visibilityPriority(.high)
    } else {
      item
    }
  }

  private var item: some ToolbarContent {
    RemeasuredToolbarItem(key: [title, subtitle], placement: .navigation) {
      // The toolbar's own menu style: its overflow form keeps the items as a submenu. The label's title
      // is the item's name (VoiceOver, the overflow menu, Text Only).
      Menu(content: content) {
        Label(title, systemImage: "chevron.down")
      }
      .labelStyle(WindowTitleLabelStyle(subtitle: subtitle))
      .menuIndicator(.hidden)
      // VoiceOver: a menu button named by the project (review L1: `.accessibilityLabel` on the styled
      // menu gave the node no label, so the folder in its value could be read alone).
      .accessibilityRepresentation { Menu(title, content: content) }
      .accessibilityValue(subtitle)
      .help(help)
    }
    // No capsule: it reads as the title, not a button.
    .sharedBackgroundVisibility(.hidden)
  }
}

extension View {
  /// Hides the system title where `WindowTitleMenu` stands in for it (macOS 26 and later). Before
  /// that the system title stays, and no title menu shows. The window keeps its `navigationTitle`.
  @ViewBuilder
  public func windowTitleMenuReplacesTitle() -> some View {
    if #available(macOS 26, *) {
      toolbar(removing: .title)
    } else {
      self
    }
  }
}

/// The system title's look: the title in the headline font (bold 13 pt, as the title bar's), the
/// subtitle under it in the subheadline font (11 pt) and secondary color; both dim in an inactive
/// window. A very long name or folder is cut in the middle at `maximumWidth`: a toolbar item cannot
/// shrink the way the system title did.
struct WindowTitleLabelStyle: LabelStyle {
  static let maximumWidth: CGFloat = 280

  let subtitle: String

  func makeBody(configuration: Configuration) -> some View {
    WindowTitleLabel(title: configuration.title, icon: configuration.icon, subtitle: subtitle)
  }
}

private struct WindowTitleLabel: View {
  let title: LabelStyleConfiguration.Title
  let icon: LabelStyleConfiguration.Icon
  let subtitle: String
  @Environment(\.appearsActive) private var appearsActive

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 4) {
        title
          .font(.headline)
        icon
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
          .accessibilityHidden(true)
      }
      // No project open: the title alone, as the system draws a window with no subtitle.
      if !subtitle.isEmpty {
        Text(subtitle)
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }
    }
    .lineLimit(1)
    .truncationMode(.middle)
    .frame(maxWidth: WindowTitleLabelStyle.maximumWidth, alignment: .leading)
    .foregroundStyle(appearsActive ? .primary : .tertiary)
  }
}
