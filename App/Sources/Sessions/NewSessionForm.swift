import SessionAllocation
import SettingsCore
import SwiftUI
import ThemeCoreSwiftUI

/// The New Session popover's content: what the always-on Sessions bar used to hold, stacked in one
/// labelled column — Shell or Agent, then the command, or the provider, account, model and where the
/// agent works. It owns no state: `ProjectSessionsView` keeps every value, so a closed popover
/// reopens as it was left, and the launch rules (defaults, advice pre-selection, P1/P7) are the bar's.
struct NewSessionForm: View {
  /// A line under the fields: why Launch is off, why "Use Codex" did not switch (R13), the routing
  /// advice, or the at-limit warning.
  struct Note: Identifiable {
    let text: String
    let isWarning: Bool
    var id: String { text }
  }

  @Binding var kind: LaunchKind
  @Binding var commandName: String
  @Binding var provider: Provider
  /// The accounts this Mac has for `provider`.
  let accounts: [Workspace]
  @Binding var account: Workspace?
  /// The account's menu title, with its usage badge ("Personal · 58% left").
  let accountTitle: (Workspace) -> String
  @Binding var model: String
  @Binding var location: LaunchLocation
  let isFolderOccupied: Bool
  @Binding var copyName: String
  /// What the form says about its provider when it is known not ready (R11): the ask, or nothing.
  let providerStart: LaunchProviderStart
  /// The Settings default provider: the ask offers no "Make … my default" for the one that already is.
  let defaultProvider: Provider
  /// False while the project's folder is missing (review LOW-2): a note says why.
  let canSignIn: Bool
  /// The ask's primary action: sign in, or open the install or setup page.
  let onFix: () -> Void
  /// The ask's "Use <other>", with its "Make <other> my default" checkbox (R14).
  let onStartOnOther: (_ makeDefault: Bool) -> Void
  let notes: [Note]
  let canLaunch: Bool
  let onLaunch: () -> Void

  /// The agent controls show the ask (R11).
  private var isAsking: Bool { kind == .agent && providerStart.isAsk }

  private var launchButton: some View {
    Button("Launch", action: onLaunch)
      .buttonStyle(.borderedProminent)
      .disabled(!canLaunch)
  }

  /// Wide enough for an account title with its badge; the popover never resizes as fields change.
  static let width: CGFloat = 380

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Picker("Kind", selection: $kind) {
        ForEach(LaunchKind.allCases) { kind in
          Text(kind.label).tag(kind)
        }
      }
      .pickerStyle(.segmented)
      .labelsHidden()

      Form {
        switch kind {
        case .shell:
          TextField("Command", text: $commandName)
            .borderedTextFieldStyle()
        case .agent:
          agentFields
        }
      }
      .formStyle(.columns)

      if kind == .agent, case .ask(let ask) = providerStart {
        ProviderAskView(
          ask: ask, currentDefault: defaultProvider, canSignIn: canSignIn, onFix: onFix, onSwitch: onStartOnOther)
      }

      ForEach(notes) { note in
        Text(note.text)
          .font(CockpitStyle.metadata)
          // System colors, not theme roles: a popover is system-owned in every theme (themes plan A14.1).
          .foregroundStyle(note.isWarning ? AnyShapeStyle(SystemRoleStyle(.errorText)) : AnyShapeStyle(.secondary))
          .fixedSize(horizontal: false, vertical: true)
      }

      HStack {
        Spacer()
        // While the ask shows, its fix is the one default button (review-ask MED a), and Launch is off.
        // Two branches, not a computed shortcut: the shortcut lint takes literal keys only.
        if isAsking {
          launchButton
        } else {
          launchButton.keyboardShortcut(.defaultAction)
        }
      }
    }
    .padding()
    .frame(width: Self.width)
  }

  @ViewBuilder
  private var agentFields: some View {
    Picker("Provider", selection: $provider) {
      Text("Claude").tag(Provider.claude)
      Text("Codex").tag(Provider.codex)
    }
    .pickerStyle(.segmented)

    // Only accounts that exist on this Mac — never a Work account on a personal-only Mac.
    Picker("Account", selection: $account) {
      ForEach(accounts, id: \.self) { account in
        Text(accountTitle(account)).tag(Optional(account))
      }
    }
    .pickerStyle(.menu)

    TextField("Model", text: $model)
      .borderedTextFieldStyle()

    Picker("Where", selection: $location) {
      ForEach(LaunchLocation.allCases) { place in
        Text(place.label).tag(place)
      }
    }
    .pickerStyle(.segmented)
    .help(isFolderOccupied ? "Another agent is working in this folder" : "Where the agent works")

    if location == .ownCopy {
      TextField("Name", text: $copyName, prompt: Text("Optional"))
        .borderedTextFieldStyle()
        .help("Names the copy's cos/ branch and folder")
      // P8: say plainly what an Own copy does and does not bring along.
      Text("A clean checkout of this folder's last commit on a new cos/ branch. "
        + "Uncommitted and ignored files (like .env or node_modules) aren't copied.")
        .font(CockpitStyle.metadata)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}
