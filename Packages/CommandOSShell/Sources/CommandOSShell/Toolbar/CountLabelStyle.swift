import SwiftUI

/// A toolbar button's label that draws its icon and a count, while the toolbar item keeps `title` as
/// its name: `CountLabel("Worktrees", systemImage: …, count: n)`. Give the count to VoiceOver with
/// `.accessibilityValue` on the button.
///
/// QA F6 (2026-09-30): VoiceOver read the Worktrees button as "0". The toolbar names an item after its
/// label's title (Customize Toolbar), and the title was the count; `.accessibilityLabel` on the button
/// does not reach the toolbar item. Here the title stays the name and the count is only drawn.
///
/// QA pass 4 LOW-1: the overflow menu and Text Only still read "0", and so did the button VoiceOver
/// reads. Those do not use the item's name: they take the first Text the label draws, which was the
/// count. Now the overflow menu and Text Only read "Worktrees (3)" and VoiceOver reads "Worktrees".
public struct CountLabel: View {
  let title: String
  let systemImage: String
  let count: Int

  public init(_ title: String, systemImage: String, count: Int) {
    self.title = title
    self.systemImage = systemImage
    self.count = count
  }

  public var body: some View {
    Label(title, systemImage: systemImage)
      .labelStyle(CountLabelStyle(count: count, textTitle: "\(title) (\(count))"))
  }
}

/// `CountLabel`'s style: the icon and the count, with the title kept as the name.
struct CountLabelStyle: LabelStyle {
  /// `.titleAndIcon`'s gap between the icon and the text in a toolbar, so the item keeps its width.
  static let spacing: CGFloat = 7

  let count: Int
  /// What the overflow menu and Text Only show: "Worktrees (3)".
  let textTitle: String

  func makeBody(configuration: Configuration) -> some View {
    HStack(spacing: Self.spacing) {
      configuration.icon
      Text(count, format: .number)
        .monospacedDigit()
    }
    // The toolbar names the overflow menu item and the Text Only button after the first Text the
    // label draws, and a background draws first (measured on macOS 27). This one takes no room and
    // shows nothing. A `.hidden()` Text is not drawn, so it would not count.
    .background {
      Text(verbatim: textTitle)
        .opacity(0)
        .frame(width: 0)
        .clipped()
    }
    // VoiceOver reads the title, not the drawn count; the button's value gives the count.
    .accessibilityRepresentation { configuration.title }
  }
}
