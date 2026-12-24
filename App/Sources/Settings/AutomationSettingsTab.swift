import AgentSignalsCore
import OrchestrationCore
import SessionAllocation
import SettingsCore
import SwiftUI
import ThemeCoreSwiftUI

/// Settings ▸ Automation (core-three plan §4–§6, F6): context and rotation, messages between agents,
/// usage limits, and the CLI versions Corc may type into. Each default is provisional, pending
/// Chase (§7). The rotation numbers and the limit choice reach running sessions at once; the status line
/// and the messages tool are launch arguments, so they reach new sessions. "Type into Codex sessions" (CX7) is off until
/// the owner clicks it; it reaches every check at once, and a pane launched with it off at its Relaunch.
struct AutomationSettingsTab: View {
  @Environment(AppModel.self) private var model
  /// The "Also rotate past" field's draft: saved on Return, when the field or the window loses focus,
  /// or when the tab closes — and only when valid.
  @State private var tokenCapDraft = TokenCapDraft(baseline: nil)
  @FocusState private var isTokenCapFocused: Bool
  /// Corc's file in each Codex folder, read each time the tab shows and when Codex typing changes.
  @State private var codexFile = CodexFileModel()

  /// Hand Off (F5) is built: its service reads the three handoff settings, and Keep working hands off.
  private static let isHandOffBuilt = true

  var body: some View {
    @Bindable var settings = model.settings
    Form {
      limitPolicySection
      rotationSection
      messagesSection
      limitsSection
      codexTypingSection
      versionsSection
      CodexFileSection(model: codexFile)
    }
    .formStyle(.grouped)
    .cockpitFormBackground()
    .task(id: settings.automation.codexWritesEnabled) { await refreshCodexFile() }
    .onAppear { tokenCapDraft = model.settings.tokenCapDraft() }
    // Refill from the store whenever it changes (a reset from General) unless the field is being edited.
    .onChange(of: settings.automation.rotationTokenCap) { _, _ in
      if !isTokenCapFocused { tokenCapDraft = model.settings.tokenCapDraft() }
    }
    .onChange(of: isTokenCapFocused) { wasFocused, _ in
      if wasFocused { commitTokenCap() }
    }
    .onHostingWindowResignKey(perform: commitTokenCap)
    .onDisappear(perform: commitTokenCap)
  }

  // MARK: Sections

  /// The small Settings window opens at the top of the form. Keep the limit choice in that first
  /// viewport, while the rotation controls stay ahead of the less frequent early-handoff settings.
  private var limitPolicySection: some View {
    @Bindable var settings = model.settings
    let automation = settings.automation
    return Section {
      Picker("When a session hits its limit", selection: $settings.automation.limitPolicy) {
        ForEach(LimitPolicySetting.allCases) { policy in
          Text(policy.title).tag(policy)
        }
      }
      .accessibilityLabel("When a session hits its limit")
      if automation.limitPolicy == .keepWorking && automation.rotation != .automatic {
        SettingsNote(
          text: "Keep working needs Rotation set to Automatic for an automatic handoff. With Ask first or Off, use Hand Off or wait for the reset.",
          isError: false)
      }
    } header: {
      Text("Usage Limits")
    } footer: {
      Text(Self.limitsFooter(automation.limitPolicy))
    }
  }

  private var rotationSection: some View {
    @Bindable var settings = model.settings
    let automation = settings.automation
    return Section {
      Picker("Rotation", selection: $settings.automation.rotation) {
        ForEach(RotationMode.allCases) { mode in
          Text(mode.title).tag(mode)
        }
      }
      .pickerStyle(.segmented)

      SteppedValue(
        "Show rotation pending at", value: "\(automation.rotationPendingPercent)%",
        number: $settings.automation.rotationPendingPercent, in: AutomationRanges.pendingPercent, step: 5)
      SteppedValue(
        "Rotate anyway at", value: "\(automation.rotationForcePercent)%",
        number: $settings.automation.rotationForcePercent,
        in: AutomationRanges.forcePercent(pending: automation.rotationPendingPercent), step: 5)
      LabeledContent("Also rotate past") {
        HStack(spacing: 6) {
          TextField("Also rotate past", text: $tokenCapDraft.text, prompt: Text("No cap"))
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .multilineTextAlignment(.trailing)
            .frame(width: 110)
            .focused($isTokenCapFocused)
            .onSubmit(commitTokenCap)
          Text("tokens")
        }
      }
      if let refusal = tokenCapDraft.refusal(inUse: automation.rotationTokenCap) {
        SettingsNote(text: refusal, isError: true)
      }
      SteppedValue(
        "Notice before an automatic rotation", value: "\(automation.rotationNoticeMinutes) min",
        number: $settings.automation.rotationNoticeMinutes, in: AutomationRanges.noticeMinutes)
      SteppedValue(
        "With no context reading, rotate after", value: "\(automation.rotationBudgetTurns) turns",
        number: $settings.automation.rotationBudgetTurns, in: AutomationRanges.budgetTurns, step: 5)
      SteppedValue(
        "or after Working time of", value: AutomationText.duration(minutes: automation.rotationBudgetWorkingMinutes),
        number: $settings.automation.rotationBudgetWorkingMinutes, in: AutomationRanges.budgetWorkingMinutes,
        step: 15)
      Toggle("Use Claude's status line for the context meter", isOn: $settings.automation.usesClaudeStatusLine)
    } header: {
      Text("Context & Rotation")
    } footer: {
      Text(Self.rotationFooter(automation.rotation))
    }
  }

  private var messagesSection: some View {
    @Bindable var settings = model.settings
    return Section {
      Toggle("Messages between agents", isOn: $settings.automation.messagesEnabled)
    } header: {
      Text("Messages")
    } footer: {
      Text(
        "Agents in the same project message each other with the commandos tool. Off stops delivery and leaves "
          + "the tool out of new sessions; waiting messages stay listed in the Agents sheet. Codex sessions get "
          + "the tool with Type into Codex sessions on.")
    }
  }

  private var limitsSection: some View {
    @Bindable var settings = model.settings
    let automation = settings.automation
    return Section {
      Group {
        SteppedValue(
          "Offer a handoff at", value: "\(automation.preemptPercent)% of the 5-hour window",
          number: $settings.automation.preemptPercent, in: AutomationRanges.preemptPercent,
          step: AutomationRanges.preemptStep)
        Toggle("Hand off automatically near the limit", isOn: $settings.automation.preemptsAutomatically)
        SteppedValue(
          "Handoffs per agent per day, at most", value: "\(automation.usageMovesPerDay)",
          number: $settings.automation.usageMovesPerDay, in: AutomationRanges.usageMovesPerDay)
      }
      .disabled(!Self.isHandOffBuilt)
    } header: {
      Text("Early Handoff")
    } footer: {
      Text("Automatic near-limit handoffs need Rotation set to Automatic; a manual Hand Off may still be offered.")
    }
  }

  private var codexTypingSection: some View {
    @Bindable var settings = model.settings
    return Section {
      Toggle(AutomationText.codexTypingTitle, isOn: $settings.typesIntoCodexSessions)
    } header: {
      Text("Codex")
    } footer: {
      Text(AutomationText.codexTypingFooter)
    }
  }

  private var versionsSection: some View {
    let automation = model.settings.automation
    return Section {
      ForEach(Provider.allCases, id: \.self) { provider in
        LabeledContent(provider.displayName) {
          Text(AutomationText.versionsRow(for: provider, codexWritesEnabled: automation.codexWritesEnabled))
          .foregroundStyle(.secondary)
          .textSelection(.enabled)
        }
      }
    } header: {
      Text("Versions")
    } footer: {
      Text(
        "Corc types into every Claude version. It checks each pane as it works and holds a pane it can't "
          + "read, with the reason. Codex follows the same rule with Type into Codex sessions on.")
    }
  }

  // MARK: Footers

  private static func rotationFooter(_ mode: RotationMode) -> String {
    let lead =
      switch mode {
      case .automatic:
        "At the pending mark a banner gives notice; then a fresh session takes over at the agent's next pause, "
          + "from a handoff it writes. Rotate Now skips the notice."
          + " At Rotate anyway at, Corc stops a background process that still runs."
      case .ask: "The banner waits for Rotate Now, also past Rotate anyway at."
      case .off: "The context meter only. A full context still offers Start Fresh Session."
      }
    return lead
      + " Rotate anyway stays at least 5 points above pending. The status line setting reaches new sessions."
      + " Codex sessions rotate only with Type into Codex sessions on."
  }

  private static func limitsFooter(_ policy: LimitPolicySetting) -> String {
    let lead =
      switch policy {
      case .waitAndResume:
        "Claude continues on its own after the reset, by its own setting; Corc types nothing into it."
      case .keepWorking:
        "With Rotation set to Automatic, Keep working hands the session to another account with room, from a handoff Corc builds from "
          + "the transcript. With no account that can take it, the session waits and its banner says why."
      case .ask: "The banner adds Do Nothing; Claude's own setting still decides whether it continues."
      }
    return lead + " Codex takes a session only with Type into Codex sessions on."
  }

  private func refreshCodexFile() async {
    await codexFile.refresh(
      planner: model.automation?.hub.planner, toolchain: AgentToolchainConfiguration.current,
      settings: model.settings.automation)
  }

  // MARK: Saving

  /// Stores a valid draft and shows the saved form of it; a refused one stays on screen, saying which
  /// cap is still in use.
  private func commitTokenCap() {
    if model.settings.commit(tokenCapDraft) { tokenCapDraft = model.settings.tokenCapDraft() }
  }
}

/// A number with its value and stepper on the right, as the other Settings rows put their controls.
private struct SteppedValue: View {
  let title: String
  let value: String
  @Binding var number: Int
  let range: ClosedRange<Int>
  let step: Int

  init(_ title: String, value: String, number: Binding<Int>, in range: ClosedRange<Int>, step: Int = 1) {
    self.title = title
    self.value = value
    _number = number
    self.range = range
    self.step = step
  }

  var body: some View {
    LabeledContent(title) {
      HStack(spacing: 6) {
        Text(value)
          .monospacedDigit()
        Stepper(title, value: $number, in: range, step: step)
          .labelsHidden()
      }
    }
  }
}
