import SessionAllocation
import SessionPaneCore
import SwiftUI

/// The one ask a launch form shows when its provider is known not ready (Chase's R11–R14, 2026-10-02):
/// why, then the fix that provider needs as the primary action ("Sign In to Claude…", "Install Claude…",
/// "Set Up Claude…") — the form's one default button while the ask shows (review-ask MED a) — then "Use
/// Codex" as the secondary action with its "Make Codex my default" checkbox,
/// while Codex can take the session. Nothing is chosen for Chase: the form stays on its provider until
/// Chase picks. A "Use Codex" click that cannot switch says why in the line the form shows under the ask
/// (R13), in that form's colors.
struct ProviderAskView: View {
  let ask: LaunchProviderAsk
  /// The Settings default now: no checkbox when the other provider already is it.
  let currentDefault: Provider
  /// False while the project's folder is missing: a sign-in session starts in it, so it could not start
  /// (review LOW-2). The form says why. An install or setup page opens either way.
  var canSignIn = true
  /// The help tag of "Use <other>"; nil for a launch form's ("Start this session on Codex"). A Relaunch's
  /// says it starts a new session (R23).
  var switchHelp: String?
  /// The checkbox's state when the owner keeps it: a Relaunch's popover keeps it for its session
  /// (`RelaunchProviderPrompt.makesDefault`), as it builds this view anew each time the ask comes back
  /// after "can't tell" or "ready now" (review-relaunch2 r3 NIT). nil keeps it here.
  var makesDefault: Binding<Bool>?
  let onFix: () -> Void
  /// Called with the checkbox's state (R14).
  let onSwitch: (_ makeDefault: Bool) -> Void

  /// Unchecked each time the ask appears: one session only, unless Chase checks it (R14).
  @State private var makesDefaultHere = false

  /// The checkbox's state: the owner's, or this view's own.
  private var makesDefaultChoice: Binding<Bool> {
    makesDefault ?? $makesDefaultHere
  }

  var body: some View {
    GroupBox {
      VStack(alignment: .leading, spacing: 8) {
        Label {
          Text(ask.message)
            .fixedSize(horizontal: false, vertical: true)
        } icon: {
          Image(systemName: "exclamationmark.circle")
        }
        .font(CockpitStyle.metadata)

        // In a Relaunch's popover on the Agents sheet, Return runs it through the relay (BUG-3).
        Button(ask.fixTitle, action: onFix)
          .buttonStyle(.borderedProminent)
          .keyboardShortcut(.defaultAction)
          .popoverReturnAction(onFix)
          .help(ask.fixHelp)
          .disabled(ask.fix == .signIn && !canSignIn)

        if let switchTitle = ask.switchTitle, let other = ask.switchTo {
          HStack(spacing: 8) {
            Button(switchTitle) { onSwitch(makesDefaultChoice.wrappedValue) }
              .help(switchHelp ?? "Start this session on \(other.displayName)")
            if let makeDefaultTitle = ask.makeDefaultTitle(currentDefault: currentDefault) {
              Toggle(makeDefaultTitle, isOn: makesDefaultChoice)
                .toggleStyle(.checkbox)
                .help("Also make \(other.displayName) your preferred provider in Settings ▸ Agents")
            }
          }
        }
      }
      .controlSize(.small)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}
