import SessionAllocation
import SessionPaneCore
import SwiftUI
import ThemeCoreSwiftUI

/// A Relaunch's popover (Chase's R23, 2026-10-02), on the Relaunch button of an exited grid cell or of a
/// Previous sessions row. While the agent's account is known not ready: New Session's ask
/// (`ProviderAskView`: the fix first, "Use <other>" second), then what "Use <other>" does here — a new
/// conversation, as a conversation belongs to one CLI — and why a click could not switch (R13). Once
/// newer facts no longer say the account is not ready, the popover stays and says what they read —
/// "… is ready now." or "Corc can't tell if … is ready now." — with Relaunch as its default button
/// (corc MED-2, review-relaunch2 MED-1): it never closes under the user, so a Return meant for it never
/// reaches a terminal. A popover, not a strip in the cell: it fits any cell, never resizes the terminal,
/// and its default button takes Return only inside the popover, or from its sheet while the popover
/// shows — the Agents sheet keeps the key window (`PopoverReturnRelay`). Popovers are the system's in
/// every theme (themes A14.1): only system colors here, and `RelaunchAskPresenter` keeps the content's
/// off it.
struct RelaunchAskView: View {
  let shown: RelaunchAskShown
  /// The Settings default now: no checkbox when the other provider already is it (R14).
  let currentDefault: Provider
  /// False while the folder a sign-in session starts in is missing.
  let canSignIn: Bool
  /// False while the session's own Relaunch — the cell's or the row's — is off: the popover's Relaunch
  /// keeps its gates (review-relaunch2 LOW-1).
  let canRelaunch: Bool
  /// The popover's Relaunch help tag, as the session's own Relaunch says it: why it is off, or "Resume
  /// this conversation".
  let relaunchHelp: String
  /// The exited session ran in an Own copy: "Use <other>" makes a new one.
  let isOwnCopy: Bool
  /// The account "Use <other>" starts on when it is on the other side (personal ↔ work), named in the
  /// note (corc LOW-4); nil otherwise.
  let otherSideAccount: Workspace?
  /// Why the last "Use <other>" click did not start a session (R13).
  let switchFailure: String?
  /// The ask's "Make <other> my default" box, kept by the owner's prompt for this session's popover
  /// (`RelaunchProviderPrompt.makesDefault`): the ask's view is built anew each time it comes back.
  @Binding var makesDefault: Bool
  let onFix: () -> Void
  let onSwitch: (_ makeDefault: Bool) -> Void
  /// "Ready now"'s or "can't tell"'s Relaunch.
  let onRelaunch: () -> Void

  /// Wide enough for "Use Codex" and its checkbox on one line.
  private static let width: CGFloat = 320

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      switch shown {
      case .ask(let ask):
        ProviderAskView(
          ask: ask, currentDefault: currentDefault, canSignIn: canSignIn,
          switchHelp: ask.relaunchSwitchHelp(inOwnCopy: isOwnCopy, otherSideAccount: otherSideAccount),
          makesDefault: $makesDefault, onFix: onFix, onSwitch: onSwitch)
        ForEach(lines(ask)) { line in
          Text(line.text)
            .font(CockpitStyle.metadata)
            .foregroundStyle(line.isWarning ? AnyShapeStyle(SystemRoleStyle(.errorText)) : AnyShapeStyle(.secondary))
            .fixedSize(horizontal: false, vertical: true)
        }
      case .readyNow(let line), .cannotTell(let line):
        relaunchNow(line)
      }
    }
    .padding()
    .frame(width: Self.width)
  }

  /// "Claude is ready now." or "Corc can't tell if Claude is ready now.", and Relaunch as the
  /// default button: Return relaunches, Esc closes. One structure for both, so a flip between them only
  /// changes the line and its symbol.
  private func relaunchNow(_ line: String) -> some View {
    GroupBox {
      VStack(alignment: .leading, spacing: 8) {
        Label {
          Text(line)
            .fixedSize(horizontal: false, vertical: true)
        } icon: {
          Image(systemName: isReadyNow ? "checkmark.circle" : "questionmark.circle")
        }
        .font(CockpitStyle.metadata)

        // From the Agents sheet, Return runs it through the relay (BUG-3).
        Button("Relaunch", action: onRelaunch)
          .buttonStyle(.borderedProminent)
          .keyboardShortcut(.defaultAction)
          .popoverReturnAction(onRelaunch)
          .disabled(!canRelaunch)
          .help(relaunchHelp)
      }
      .controlSize(.small)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  /// The account reads ready; otherwise Corc can't tell.
  private var isReadyNow: Bool {
    if case .readyNow = shown { return true }
    return false
  }

  /// What "Use <other>" does on a Relaunch, then why it last did not switch.
  private func lines(_ ask: LaunchProviderAsk) -> [Line] {
    [
      ask.relaunchSwitchNote(inOwnCopy: isOwnCopy, otherSideAccount: otherSideAccount)
        .map { Line(text: $0, isWarning: false) },
      switchFailure.map { Line(text: $0, isWarning: true) },
    ].compactMap { $0 }
  }

  private struct Line: Identifiable {
    let text: String
    let isWarning: Bool
    var id: String { text }
  }
}
