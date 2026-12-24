import CommandOSShell
import SessionAllocation
import SettingsCore
import SwiftUI
import ThemeCoreSwiftUI
import UsageCore

/// Settings ▸ Agents: the provider and models a launch picker starts on, what Corc found on this
/// Mac at launch (A10), and each account's readiness (provider parity §5.3). A changed default applies
/// to pickers opened after it, and to a picker whose provider is switched after it.
struct AgentsSettingsTab: View {
  @Environment(AppModel.self) private var model
  /// The Claude picker (A11): haiku / sonnet / opus, or Custom (free text).
  @State private var claudePicker = ModelPicker.claude
  /// The model fields' drafts (S1): saved on Return, when the field or the window loses focus, or when
  /// the tab closes — and only when valid.
  @State private var claudeDraft = SettingTextDraft(field: .claudeModel, baseline: "")
  @State private var codexDraft = SettingTextDraft(field: .codexModel, baseline: "")
  /// The Codex picker (PP7): the account's models from Codex's own list, or Custom (free text).
  @State private var codexPicker = ModelPicker(presets: CodexModelCatalog.builtIn)
  /// Every name in that list, hidden ones too (R17); nil until it is read, or when it can't be.
  @State private var codexListedNames: Set<String>?
  @FocusState private var focusedField: SettingTextField?
  /// Picking Custom puts typing in that model's field. AppKit moves it there (`FocusRequestTarget`), not
  /// a `focusedField` request: a SwiftUI request made as its field appears can land on another
  /// responder (QA pass 7 BUG-A). `focusedField` still follows the field, so leaving it saves it.
  @State private var claudeFieldFocus = FocusRequest()
  @State private var codexFieldFocus = FocusRequest()

  var body: some View {
    @Bindable var settings = model.settings
    Form {
      Section {
        // The same stored key as before (`defaultProvider`): only the label changed (§5.3).
        Picker("Preferred provider", selection: $settings.defaultProvider) {
          Text("Claude").tag(Provider.claude)
          Text("Codex").tag(Provider.codex)
        }
        .pickerStyle(.segmented)

        Picker("Default Claude model", selection: claudeChoice) {
          ForEach(claudePicker.presets, id: \.self) { name in
            Text(name).tag(ModelChoice.preset(name))
          }
          Divider()
          Text("Custom").tag(ModelChoice.custom)
        }
        if claudePicker.choice(saved: settings.claudeModel) == .custom {
          TextField("Claude model name", text: $claudeDraft.text, prompt: Text("Model name"))
            .focused($focusedField, equals: .claudeModel)
            .onSubmit { commit(.claudeModel) }
            .focusTarget(claudeFieldFocus)
          if let refusal = claudeDraft.refusal(inUse: settings.claudeModel) {
            SettingsNote(text: refusal, isError: true)
          }
        }

        Picker("Default Codex model", selection: codexChoice) {
          ForEach(codexPicker.presets, id: \.self) { slug in
            Text(slug).tag(ModelChoice.preset(slug))
          }
          Divider()
          Text("Custom").tag(ModelChoice.custom)
        }
        if codexPicker.choice(saved: settings.codexModel) == .custom {
          TextField("Codex model name", text: $codexDraft.text, prompt: Text(SettingDefaults.codexModel))
            .focused($focusedField, equals: .codexModel)
            .onSubmit { commit(.codexModel) }
            .focusTarget(codexFieldFocus)
          if let refusal = codexDraft.refusal(inUse: settings.codexModel) {
            SettingsNote(text: refusal, isError: true)
          } else if let warning = codexDraft.warning {
            SettingsNote(text: warning, isError: false)
          } else if let note = codexDraft.listNote(listedNames: codexListedNames) {
            // R17: a fact, not a warning — plain text in the secondary color. The name is saved anyway.
            Text(note)
              .font(.caption)
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
      } header: {
        Text("Launch Defaults")
      } footer: {
        Text(
          "New Session and the Agents… sheet start on these, and switching provider there picks that "
            + "provider's model. When the provider there isn't ready, they offer its fix, and the other "
            + "provider when that one is ready. Relaunch keeps the model a session started with.")
      }

      Section("Command-Line Tools") {
        ForEach(Provider.allCases, id: \.self) { provider in
          LabeledContent(provider == .claude ? "claude" : "codex") {
            DetectedValue(
              text: AgentToolchainConfiguration.executablePath(for: provider).map(Self.abbreviated) ?? "Not found",
              isFound: AgentToolchainConfiguration.executablePath(for: provider) != nil)
          }
        }
        // R25: Codex's own update dialog is off in Corc's sessions, so a newer Codex shows here,
        // under codex — one quiet line in the secondary color, never the orange warning style. It can be
        // selected, so the command can be copied.
        if let note = model.usage.codexUpdateNote {
          Text(note.text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
        }
      }

      Section {
        let board = ProviderReadinessSource(usage: model.usage).board
        ForEach(AgentToolchainConfiguration.accountChecks) { check in
          LabeledContent(Self.accountName(check.subscription)) {
            DetectedValue(
              text: "\(Self.abbreviated(check.configHome)) · "
                + AccountReadinessLabel.text(
                  board.accounts[check.subscription] ?? .unknown, isUsageOn: model.usage.isEnabled),
              isFound: check.isFound)
          }
        }
      } header: {
        Text("Accounts on This Mac")
      } footer: {
        Text(
          "Found at launch — restart Corc after installing a CLI or adding an account. Whether an "
            + "account is signed in comes from its CLI's sign-in check, run at launch, at wake and when this "
            + "tab opens, and from its usage reading.")
      }

      // Shown only while launches use the app's own environment (`LoginShellFallback`) — as soon as
      // the login shell's answer says so, even with the tab already open. It says when a second try at
      // a slow login shell runs, and goes away if that try gets the login shell's environment.
      if let note = model.launchEnvironmentAnswer?.settingsNote {
        Section("Login Shell") {
          SettingsNote(text: note, isError: false)
        }
      }
    }
    .formStyle(.grouped)
    .cockpitFormBackground()
    .onAppear {
      refillClaude()
      codexDraft = settings.draft(for: .codexModel)
    }
    // Refill from the store whenever it changes (a reset from General, another window) unless the
    // field is being edited — not only on appear, which a revisited tab may not get (F1).
    .onChange(of: settings.claudeModel) { _, _ in
      if focusedField != .claudeModel { refillClaude() }
    }
    .onChange(of: settings.codexModel) { _, _ in
      if focusedField != .codexModel { refillCodex() }
    }
    .task { await loadCodexModels() }
    .onChange(of: focusedField) { left, _ in
      if let left { commit(left) }
    }
    .onHostingWindowResignKey(perform: commitAll)
    .onDisappear(perform: commitAll)
  }

  /// A preset is saved at once; Custom puts the current name in the field to edit, with typing there.
  private var claudeChoice: Binding<ModelChoice> {
    Binding(
      get: { claudePicker.choice(saved: model.settings.claudeModel) },
      set: { choice in
        if let preset = claudePicker.choose(choice) { model.settings.setModel(preset, for: .claude) }
        claudeDraft = model.settings.draft(for: .claudeModel)
        if choice == .custom { claudeFieldFocus.ask() }
      })
  }

  /// The Claude field and picker from the saved model: Custom unless it is a preset.
  private func refillClaude() {
    claudePicker.refill(saved: model.settings.claudeModel)
    claudeDraft = model.settings.draft(for: .claudeModel)
  }

  /// A preset is saved at once; Custom puts the current name in the field to edit, with typing there —
  /// as for Claude.
  private var codexChoice: Binding<ModelChoice> {
    Binding(
      get: { codexPicker.choice(saved: model.settings.codexModel) },
      set: { choice in
        if let preset = codexPicker.choose(choice) { model.settings.setModel(preset, for: .codex) }
        codexDraft = model.settings.draft(for: .codexModel)
        if choice == .custom { codexFieldFocus.ask() }
      })
  }

  /// The Codex field and picker from the saved model.
  private func refillCodex() {
    codexPicker.refill(saved: model.settings.codexModel)
    codexDraft = model.settings.draft(for: .codexModel)
  }

  /// Each time the tab appears: Codex's model list for the account a Codex launch picker starts on (the
  /// first one found), read off the main actor — the picker's presets and, for the R17 note, every name. An edit already typed is never disturbed: the list then
  /// waits for the next visit. A Custom pick made before the list came stays (review-pp7 L1).
  private func loadCodexModels() async {
    let home = AgentToolchainConfiguration.accountChecks.first {
      $0.subscription.provider == .codex && $0.isFound
    }?.configHome
    let list = await Task.detached(priority: .utility) { CodexModelCatalog.list(codexHome: home) }.value
    guard !Task.isCancelled, !codexDraft.isEdited else { return }
    codexListedNames = list.listedNames
    codexPicker.replacePresets(list.presets, saved: model.settings.codexModel)
    codexDraft = model.settings.draft(for: .codexModel)
  }

  /// Stores a valid draft and shows the saved form of it; a refused one stays on screen, saying which
  /// value is still in use.
  private func commit(_ field: SettingTextField) {
    switch field {
    case .claudeModel:
      if claudePicker.choice(saved: model.settings.claudeModel) == .custom, model.settings.commit(claudeDraft) {
        claudeDraft = model.settings.draft(for: .claudeModel)
      }
    case .codexModel:
      if codexPicker.choice(saved: model.settings.codexModel) == .custom, model.settings.commit(codexDraft) {
        codexDraft = model.settings.draft(for: .codexModel)
      }
    case .shellProgram:
      break
    }
  }

  private func commitAll() {
    commit(.claudeModel)
    commit(.codexModel)
  }

  private static func accountName(_ subscription: Subscription) -> String {
    let provider = subscription.provider == .claude ? "Claude" : "Codex"
    return "\(provider) · \(subscription.workspace.displayName)"
  }

  private static func abbreviated(_ path: String) -> String {
    (path as NSString).abbreviatingWithTildeInPath
  }
}

/// A path or "Not found" from the launch-time check, selectable so it can be copied.
private struct DetectedValue: View {
  let text: String
  let isFound: Bool

  var body: some View {
    Text(text)
      .foregroundStyle(isFound ? .primary : .secondary)
      .lineLimit(1)
      .truncationMode(.middle)
      .textSelection(.enabled)
      .help(text)
  }
}
