import AppKit
import SwiftUI

/// One recent project in the window title's project menu (`ProjectMenu` in the App): checked while it
/// is open, with its mark's dots beside the name (`ProjectMenuMark`).
///
/// QA pass 5 B2: the dots' accessibility label became the open menu item's title, so VoiceOver read
/// "Unsaved changes" or "An agent is waiting on you" and never the project. The item is named by the
/// project alone now; the dots are hidden from VoiceOver, and what they mean is the item's help — its
/// tooltip, which VoiceOver reads after the name.
public struct ProjectMenuRow: View {
  private let title: String
  private let mark: ProjectMenuMark?
  @Binding private var isOn: Bool

  public init(title: String, mark: ProjectMenuMark?, isOn: Binding<Bool>) {
    self.title = title
    self.mark = mark
    _isOn = isOn
  }

  public var body: some View {
    // Checked, not a checkmark icon: macOS 27 hides symbol images in menus.
    Toggle(isOn: $isOn) {
      if let mark {
        // A drawn image, so it shows (macOS 27 hides menu icons by default).
        Label {
          Text(title)
        } icon: {
          Image(nsImage: mark.image)
            .accessibilityHidden(true)
        }
        .labelStyle(.titleAndIcon)
      } else {
        Text(title)
      }
    }
    .help(mark?.help ?? "")
  }
}

extension ProjectMenuMark {
  /// The mark as a menu item image: system's Waiting orange in every theme (a menu is the system's,
  /// themes plan A14.1) while agents wait, then the secondary label gray — the editor tab's unsaved
  /// dot — while its tabs hold unsaved edits. Drawn, not a template, so the menu keeps the colors;
  /// drawn at display time, so the gray follows light and dark.
  public var image: NSImage {
    let colors = (waitingAgents > 0 ? [NSColor.systemOrange] : []) + (hasUnsavedEdits ? [NSColor.secondaryLabelColor] : [])
    let diameter = Self.dotDiameter
    let spacing = Self.dotSpacing
    let width = CGFloat(colors.count) * diameter + CGFloat(max(colors.count - 1, 0)) * spacing
    let image = NSImage(size: NSSize(width: width, height: diameter), flipped: false) { _ in
      for (index, color) in colors.enumerated() {
        color.setFill()
        let x = CGFloat(index) * (diameter + spacing)
        NSBezierPath(ovalIn: NSRect(x: x, y: 0, width: diameter, height: diameter)).fill()
      }
      return true
    }
    image.isTemplate = false
    return image
  }

  private static let dotDiameter: CGFloat = 8
  private static let dotSpacing: CGFloat = 4
}
