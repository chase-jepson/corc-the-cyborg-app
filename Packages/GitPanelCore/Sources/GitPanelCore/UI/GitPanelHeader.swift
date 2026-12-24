import SwiftUI

/// A menu that lays out as its SwiftUI label: natural width while it fits, and a long title
/// middle-truncates instead of widening its row. A `.borderlessButton` menu is an AppKit pop-up that
/// fills whatever width it is offered; the Git header gave it `.fixedSize()`, so a long `cos/…` name
/// could never shrink and pushed the whole Git column past its rail.
///
/// VoiceOver reads it as one menu: named `accessibilityName` with the title as its value ("Branch,
/// main"), or named by the title. The icon and the chevron are decoration (QA P2-2: they read "Divide"
/// and "Go Down", as buttons of their own).
public struct ShrinkingMenu<Items: View>: View {
  private let title: String
  private let systemImage: String?
  private let accessibilityName: String?
  private let items: Items

  public init(
    _ title: String, systemImage: String? = nil, accessibilityName: String? = nil, @ViewBuilder items: () -> Items
  ) {
    self.title = title
    self.systemImage = systemImage
    self.accessibilityName = accessibilityName
    self.items = items()
  }

  public var body: some View {
    Menu {
      items
    } label: {
      HStack(spacing: 3) {
        if let systemImage {
          Image(systemName: systemImage)
            .accessibilityHidden(true)
        }
        Text(title)
          .lineLimit(1)
          .truncationMode(.middle)
        Image(systemName: "chevron.down")
          .imageScale(.small)
          .foregroundStyle(.secondary)
          .accessibilityHidden(true)
      }
    }
    .menuStyle(.button)
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
    .accessibilityRepresentation {
      Menu(accessibilityName ?? title) { items }
    }
    .accessibilityValue(accessibilityName == nil ? "" : title)
  }
}

/// "Showing: <folder> ▾" — which folder the Git panel works in.
public struct GitLocationRow<Items: View>: View {
  private let title: String
  private let items: Items

  public init(_ title: String, @ViewBuilder items: () -> Items) {
    self.title = title
    self.items = items()
  }

  public var body: some View {
    HStack(spacing: 4) {
      // The menu carries the word for VoiceOver ("Showing, <folder>").
      Text("Showing:")
        .foregroundStyle(.secondary)
        .fixedSize()
        .accessibilityHidden(true)
      ShrinkingMenu(title, accessibilityName: "Showing") { items }
    }
  }
}

/// The Git panel's header — layout only: an optional `location` row (a `GitLocationRow`), then the
/// `branch` menu, the ahead/behind counts, and the `trailing` buttons. Only `ShrinkingMenu`s take the
/// leftover width, so the header fits the Git rail whatever the branch or copy is called
/// (`GitPanelHeaderLayoutTests`). It lives here rather than in the app so that fit is tested.
public struct GitPanelHeader<Location: View, Branch: View, Trailing: View>: View {
  private let ahead: Int
  private let behind: Int
  private let location: Location
  private let branch: Branch
  private let trailing: Trailing

  /// The least gap between the last leading item (the branch, or the counts) and the trailing buttons.
  /// (A generic type cannot store a static.)
  private static var minimumGapBeforeTrailing: CGFloat { 6 }

  public init(
    ahead: Int, behind: Int,
    @ViewBuilder location: () -> Location,
    @ViewBuilder branch: () -> Branch,
    @ViewBuilder trailing: () -> Trailing
  ) {
    self.ahead = ahead
    self.behind = behind
    self.location = location()
    self.branch = branch()
    self.trailing = trailing()
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      location
      HStack {
        branch
        Group {
          if ahead > 0 {
            Label("\(ahead)", systemImage: "arrow.up")
          }
          if behind > 0 {
            Label("\(behind)", systemImage: "arrow.down")
          }
        }
        // Non-interactive fine print (the app's CockpitStyle.finePrint).
        .font(.caption)
        .fixedSize()
        .anchorPreference(key: GitPanelHeaderLeadingItems.self, value: .bounds) { [$0] }
        // A long branch shrinks up to here, so its ▾ never touches Refresh.
        Spacer(minLength: Self.minimumGapBeforeTrailing)
        trailing
      }
    }
    .padding(8)
  }
}

/// The bounds of the branch row's leading items. The header reports its counts; nothing in the app
/// reads them. `GitPanelHeaderLayoutTests` adds the branch's and measures the gap before Refresh.
struct GitPanelHeaderLeadingItems: PreferenceKey {
  static let defaultValue: [Anchor<CGRect>] = []
  static func reduce(value: inout [Anchor<CGRect>], nextValue: () -> [Anchor<CGRect>]) {
    value.append(contentsOf: nextValue())
  }
}
