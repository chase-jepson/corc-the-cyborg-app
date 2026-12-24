import AppKit
import SwiftUI

/// The bubble's link buttons ("Show 3 more", "Show less", a Help topic, an ask's other choices), drawn by SwiftUI in
/// the bubble host. SwiftUI's own `.link` style is an AppKit button (SwiftUIAppKitButton) that takes the press itself,
/// so a press on it never reached `CorcBubbleHostingView`, and docked it raised the workspace window (Q1). This style
/// looks and reads the same: the label in the system link color, no underline, in the environment's font (SwiftUI
/// sizes a label with none by the control size, as `.link` does); a pointing hand on hover; a link for VoiceOver.
public struct CorcLinkButtonStyle: ButtonStyle {
  public init() {}

  /// The same modifier rule for the focused link's activation and Escape commands.
  static func acceptsFocusedLinkModifiers(_ modifiers: EventModifiers) -> Bool {
    modifiers.subtracting(.capsLock).isEmpty
  }

  public func makeBody(configuration: Configuration) -> some View {
    CorcLinkLabel(label: configuration.label, isPressed: configuration.isPressed)
  }
}

extension View {
  /// SwiftUI exposes a styled button as an AXLink, but keyboard focus in a nonactivating panel can leave
  /// Space and Return without the button's action. Handle only a key delivered to this focused link;
  /// pointer presses and AXPress continue through Button's normal action. Escape takes the question part's
  /// existing explicit close route.
  public func corcFocusedLinkKeys(activate: @escaping () -> Void, escape: @escaping () -> Void) -> some View {
    onKeyPress(keys: [.space, .return], phases: [.down]) { press in
      guard CorcLinkButtonStyle.acceptsFocusedLinkModifiers(press.modifiers) else { return .ignored }
      activate()
      return .handled
    }
    .onKeyPress(.escape, phases: [.down]) { press in
      guard CorcLinkButtonStyle.acceptsFocusedLinkModifiers(press.modifiers) else { return .ignored }
      escape()
      return .handled
    }
  }
}

private struct CorcLinkLabel: View {
  let label: ButtonStyleConfiguration.Label
  let isPressed: Bool

  var body: some View {
    label
      .foregroundStyle(Color(nsColor: .linkColor))
      // Dims while pressed, as AppKit's link button darkens; the whole label takes the press, gaps included.
      .opacity(isPressed ? 0.7 : 1)
      .contentShape(Rectangle())
      .modifier(CorcLinkPointer())
      // VoiceOver reads a link (AXLink), as for SwiftUI's `.link`; the label and the press stay.
      .accessibilityRemoveTraits(.isButton)
      .accessibilityAddTraits(.isLink)
  }
}

/// The pointing hand over a link, as SwiftUI's `.link` button shows. macOS 14 has no pointer style: the arrow stays.
private struct CorcLinkPointer: ViewModifier {
  func body(content: Content) -> some View {
    if #available(macOS 15, *) {
      content.pointerStyle(.link)
    } else {
      content
    }
  }
}
