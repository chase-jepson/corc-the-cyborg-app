import SwiftUI
import ThemeCoreSwiftUI

/// One banner button: its title and, while its action can't run, why (core-three F1 #3, F4: a Hand Off
/// before F5 is built shows off with "Not available yet.", never a click that does nothing).
public struct SessionCellBannerButton: Hashable, Sendable, ExpressibleByStringLiteral {
  public let title: String
  /// Why the button is off (its tooltip); nil while it can run.
  public let unavailableReason: String?

  public init(_ title: String, unavailableReason: String? = nil) {
    self.title = title
    self.unavailableReason = unavailableReason
  }

  public init(stringLiteral title: String) {
    self.init(title)
  }
}

/// The one automation banner an agent cell shows, as plain words (core-three §4–§6, F1 #3): the App
/// maps the board's `primary(for:)` into it, so a cell never shows two.
public struct SessionCellBannerContent: Hashable, Sendable {
  public enum Tone: Hashable, Sendable {
    case info
    case warning
    case problem
  }

  public let text: String
  public let tone: Tone
  /// The buttons, in order; a click reports the index.
  public let buttons: [SessionCellBannerButton]

  public init(text: String, tone: Tone, buttons: [SessionCellBannerButton]) {
    self.text = text
    self.tone = tone
    self.buttons = buttons
  }
}

public enum SessionCellBannerMetrics {
  /// The banner's text wraps to this many lines at most; the tooltip holds the rest. It keeps a banner
  /// from eating a short cell's terminal.
  public static let lineLimit = 3
}

/// Which form a banner shows, read by the layout tests.
enum SessionCellBannerForm: Equatable {
  case full
  case compact
}

/// An agent cell's automation banner, between its header and its terminal — layout only, tested in
/// `SessionCellBannerLayoutTests` and `SessionCellStackLayoutTests`. While the words and the buttons fit
/// on one row they share it; otherwise the words wrap and the buttons go below them, side by side or, in
/// the narrowest cell, one over another. Every button stays inside the cell. `isCompact` (a cell too
/// short for the full form, `SessionCellStack`): one line, the full words in the tooltip, the first button,
/// and the others in a "…" menu.
///
/// Its colors are measured pairs (`ThemeContrast`): text on the subtle fill (info), text on the
/// missing-folder tint (warning), error text on the Git error tint (a problem).
public struct SessionCellBanner: View {
  private static var spacing: CGFloat { 6 }

  private let content: SessionCellBannerContent
  private let isCompact: Bool
  private let onButton: (Int) -> Void

  public init(_ content: SessionCellBannerContent, isCompact: Bool = false, onButton: @escaping (Int) -> Void) {
    self.content = content
    self.isCompact = isCompact
    self.onButton = onButton
  }

  public var body: some View {
    form
      .font(.caption)
      .controlSize(.small)
      .padding(.horizontal, 6)
      .padding(.vertical, 4)
      // Never wider than the cell.
      .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
      .background(fill)
      .accessibilityElement(children: .contain)
  }

  @ViewBuilder
  private var form: some View {
    if isCompact {
      compact
        .preference(key: SessionCellBannerFormKey.self, value: .compact)
    } else {
      full
        .preference(key: SessionCellBannerFormKey.self, value: .full)
    }
  }

  private var full: some View {
    ViewThatFits(in: .horizontal) {
      HStack(alignment: .firstTextBaseline, spacing: Self.spacing) {
        message.fixedSize()
        Spacer(minLength: 0)
        buttonRow
      }
      VStack(alignment: .leading, spacing: 4) {
        message
          .lineLimit(SessionCellBannerMetrics.lineLimit)
          .fixedSize(horizontal: false, vertical: true)
        ViewThatFits(in: .horizontal) {
          buttonRow
          // One over another; a title wider than the cell is cut, its tooltip whole.
          VStack(alignment: .leading, spacing: 4) { buttons(Array(content.buttons.indices), isFixed: false) }
        }
      }
    }
  }

  /// One line: the words cut short (whole in the tooltip), the first button, the rest in a menu.
  private var compact: some View {
    HStack(spacing: Self.spacing) {
      message
        .lineLimit(1)
        .truncationMode(.tail)
        .frame(maxWidth: .infinity, alignment: .leading)
      buttons(Array(content.buttons.indices.prefix(1)), isFixed: false)
        .layoutPriority(1)
      if content.buttons.count > 1 {
        Menu {
          SessionCellBannerMoreItems(content.buttons, onButton: onButton)
        } label: {
          Image(systemName: "ellipsis")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More actions")
        .accessibilityLabel("More Actions")
      }
    }
  }

  private var message: some View {
    HStack(alignment: .firstTextBaseline, spacing: 4) {
      Image(systemName: symbol)
        .accessibilityHidden(true)
      Text(content.text)
    }
    .foregroundStyle(textStyle)
    .help(content.text)
  }

  private var buttonRow: some View {
    HStack(spacing: Self.spacing) { buttons(Array(content.buttons.indices), isFixed: true) }
      .fixedSize()
  }

  /// `isFixed`: each button at its own width; otherwise one may shrink, cutting its title. A button whose
  /// action can't run is off, and its tooltip says why.
  private func buttons(_ indices: [Int], isFixed: Bool) -> some View {
    ForEach(indices, id: \.self) { index in
      let button = content.buttons[index]
      Button(action: { onButton(index) }) {
        Text(button.title).lineLimit(1).truncationMode(.tail)
      }
      .fixedSize(horizontal: isFixed, vertical: false)
      .disabled(button.unavailableReason != nil)
      .help(button.unavailableReason ?? button.title)
      .anchorPreference(key: SessionCellBannerButtonBoundsKey.self, value: .bounds) { [$0] }
    }
  }

  private var symbol: String {
    switch content.tone {
    case .info: "info.circle"
    case .warning: "exclamationmark.triangle"
    case .problem: "exclamationmark.circle"
    }
  }

  private var fill: ThemeRoleStyle {
    switch content.tone {
    case .info: ThemeRoleStyle(.subtleFill)
    case .warning: ThemeRoleStyle(.missingFolderTint)
    case .problem: ThemeRoleStyle(.gitErrorTint)
    }
  }

  private var textStyle: ThemeRoleStyle {
    ThemeRoleStyle(content.tone == .problem ? .errorText : .text)
  }
}

/// The compact banner's "…" menu: every button after the first, in order, each off while its action can't
/// run, with the reason as its tooltip. A click reports the button's index among all of the banner's.
/// Tested through `NSHostingMenu` in `SessionCellBannerMoreItemsTests`.
struct SessionCellBannerMoreItems: View {
  private let buttons: [SessionCellBannerButton]
  private let onButton: (Int) -> Void

  init(_ buttons: [SessionCellBannerButton], onButton: @escaping (Int) -> Void) {
    self.buttons = buttons
    self.onButton = onButton
  }

  var body: some View {
    ForEach(Array(buttons.indices.dropFirst()), id: \.self) { index in
      let button = buttons[index]
      Button(button.title) { onButton(index) }
        .disabled(button.unavailableReason != nil)
        .help(button.unavailableReason ?? "")
    }
  }
}

/// Every banner button's bounds, read by the layout test.
struct SessionCellBannerButtonBoundsKey: PreferenceKey {
  static var defaultValue: [Anchor<CGRect>] { [] }

  static func reduce(value: inout [Anchor<CGRect>], nextValue: () -> [Anchor<CGRect>]) {
    value += nextValue()
  }
}

/// The form the banner shows (nil without a banner), read by the layout tests.
struct SessionCellBannerFormKey: PreferenceKey {
  static var defaultValue: SessionCellBannerForm? { nil }

  static func reduce(value: inout SessionCellBannerForm?, nextValue: () -> SessionCellBannerForm?) {
    value = value ?? nextValue()
  }
}
