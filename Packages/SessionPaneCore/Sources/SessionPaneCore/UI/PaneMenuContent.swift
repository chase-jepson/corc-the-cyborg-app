import SwiftUI

/// An item of an agent pane's menu (core-three §4 "Pane menu"), in the order the menu shows them.
public enum PaneMenuCommand: CaseIterable, Hashable, Sendable {
  case rotateNow
  /// Opens Rotate To… (another account or provider).
  case rotateTo
  case showHandoff
  case history
  /// "Don't Rotate This Session": a checked item.
  case rotationOptOut

  public var title: String {
    switch self {
    case .rotateNow: "Rotate Now"
    case .rotateTo: "Rotate To…"
    case .showHandoff: "Show Handoff"
    case .history: "History"
    case .rotationOptOut: "Don't Rotate This Session"
    }
  }
}

/// One item as the menu shows it now: why it is off, if it is, and whether it is checked.
public struct PaneMenuEntry: Hashable, Sendable {
  public let command: PaneMenuCommand
  /// Why the item is off (shown under its title and as its tooltip); nil while it can run.
  public let unavailableReason: String?
  /// Don't Rotate This Session's check mark.
  public let isChecked: Bool

  public init(_ command: PaneMenuCommand, unavailableReason: String? = nil, isChecked: Bool = false) {
    self.command = command
    self.unavailableReason = unavailableReason
    self.isChecked = isChecked
  }
}

/// The items of an agent pane's menu — the header's pane menu and its context menu show the same ones.
/// Rotation first, then what Corc kept, then the opt-out, with a separator between the groups. An
/// item that can't run now is off and says why under its title (and in its tooltip), so the menu never
/// offers a click that does nothing. Don't Rotate This Session reports the value its check mark turns to,
/// so a click always sets what the menu showed it would (review-f1 B12). The items are read when the menu
/// builds them — when it opens — never when its cell draws: each read asks the services (review-f1 B8).
/// Tested through `NSHostingMenu` in `PaneMenuContentTests`.
public struct PaneMenuContent: View {
  private let entries: () -> [PaneMenuEntry]
  private let onChoose: (PaneMenuCommand) -> Void
  private let onRotationOptOut: (Bool) -> Void

  /// `entries`: read only when the menu builds its items. `onChoose`: every item but the opt-out.
  /// `onRotationOptOut`: the opt-out's new value.
  public init(
    entries: @escaping () -> [PaneMenuEntry], onChoose: @escaping (PaneMenuCommand) -> Void,
    onRotationOptOut: @escaping (Bool) -> Void
  ) {
    self.entries = entries
    self.onChoose = onChoose
    self.onRotationOptOut = onRotationOptOut
  }

  public init(
    _ entries: [PaneMenuEntry], onChoose: @escaping (PaneMenuCommand) -> Void,
    onRotationOptOut: @escaping (Bool) -> Void
  ) {
    self.init(entries: { entries }, onChoose: onChoose, onRotationOptOut: onRotationOptOut)
  }

  public var body: some View {
    let entries = entries()
    group([.rotateNow, .rotateTo], of: entries)
    Divider()
    group([.showHandoff, .history], of: entries)
    Divider()
    group([.rotationOptOut], of: entries)
  }

  @ViewBuilder
  private func group(_ commands: [PaneMenuCommand], of entries: [PaneMenuEntry]) -> some View {
    ForEach(entries.filter { commands.contains($0.command) }, id: \.command) { entry in
      item(entry)
    }
  }

  @ViewBuilder
  private func item(_ entry: PaneMenuEntry) -> some View {
    if entry.command == .rotationOptOut {
      Toggle(entry.command.title, isOn: Binding(get: { entry.isChecked }, set: { onRotationOptOut($0) }))
        .disabled(entry.unavailableReason != nil)
        .help(entry.unavailableReason ?? "")
    } else {
      Button {
        onChoose(entry.command)
      } label: {
        Text(entry.command.title)
        // A second Text is the item's subtitle in a macOS menu.
        if let reason = entry.unavailableReason {
          Text(reason)
        }
      }
      .disabled(entry.unavailableReason != nil)
      .help(entry.unavailableReason ?? "")
    }
  }
}
