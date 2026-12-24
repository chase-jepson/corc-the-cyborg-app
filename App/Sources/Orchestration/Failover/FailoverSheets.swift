import OrchestrationCore
import SessionAllocation
import SessionRotation
import SettingsCore
import SwiftUI
import ThemeCoreSwiftUI

/// Rotate To…'s picker (core-three F5 #4): every account on this Mac with the Allocator's word on it
/// ("Codex: usage unknown — turn on usage"), the model the session runs there, and PF1's confirm before
/// the other vendor. Room is information here — Rotate To is the owner's own move; an account whose
/// session can't start (Codex before C0b) is off and says why. The model is picked from the names
/// Corc knows for that account's provider, never typed (review-f3 B9).
struct FailoverRotateToSheet: View {
  let sheet: PaneAutomationSheet
  let automation: AgentAutomationControlling
  let onDone: () -> Void
  @State private var account: Subscription?
  @State private var model = ""
  /// The known model names of each account looked at so far (`knownModels(for:)`).
  @State private var knownModels: [Subscription: [String]] = [:]
  /// Why each other account's fresh session can't start in this folder, as checked when it was picked (headed-1107d F1).
  @State private var launchRefusals: [Subscription: String] = [:]
  @State private var isConfirming = false
  /// The click's check of the picked account while it runs (review-handoff2 L3): Rotate is off meanwhile, and a sheet
  /// closed before its answer moves nothing.
  @State private var check: Task<Void, Never>?

  private var failover: FailoverService? { (automation as? AgentAutomationController)?.failover }

  var body: some View {
    let options = failover?.rotateToOptions(pane: sheet.pane) ?? []
    let current = options.first(where: \.isCurrent)
    let picked = options.first { $0.subscription == account }
    RotationSheetFrame(
      title: "Rotate To — \(sheet.agentName)", onDone: close, doneTitle: "Cancel",
      extra: rotateButton(current: current, picked: picked)
    ) {
      if let current {
        VStack(alignment: .leading, spacing: 10) {
          Picker("Account", selection: $account) {
            ForEach(options) { option in Text(option.line).tag(Optional(option.subscription)) }
          }
          Picker("Model", selection: $model) {
            ForEach(modelNames(picked ?? current), id: \.self) { Text($0).tag($0) }
          }
          Text(failover?.rotateToNote(pane: sheet.pane) ?? "")
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
          if let reason = refusal(picked) {
            Text(reason).foregroundStyle(ThemeRoleStyle(.errorText)).fixedSize(horizontal: false, vertical: true)
          }
        }
        .onAppear {
          if account == nil { account = current.subscription }
          if model.isEmpty { model = current.model }
        }
        .onChange(of: account) { _, picked in
          // Another account runs its provider's model unless the owner picks another.
          if let option = options.first(where: { $0.subscription == picked }) { model = option.model }
        }
        .task(id: account) {
          guard let account, knownModels[account] == nil else { return }
          knownModels[account] = await Self.knownModels(for: account)
        }
        .task(id: account) {
          guard let account, account != current.subscription, let failover else { return }
          launchRefusals[account] = await failover.checkLaunch(pane: sheet.pane, to: RotationTarget(account: account, model: model))
        }
      } else {
        RotationSheetNote("This pane runs no agent Corc can rotate.")
      }
    }
    .onDisappear { check?.cancel() }
    .alert(FailoverText.otherVendorConfirmTitle(to: picked?.name ?? ""), isPresented: $isConfirming) {
      Button(FailoverText.otherVendorConfirmButton) { rotate(to: picked) }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text(picked.map { FailoverText.otherVendorConfirm(to: $0.subscription.provider) } ?? "")
    }
  }

  /// Rotate: the sheet's default (`RotationSheetFrame` gives its extra the Return key).
  @ViewBuilder
  private func rotateButton(current: RotateToOption?, picked: RotateToOption?) -> some View {
    if let current {
      let trimmed = model.trimmingCharacters(in: .whitespaces)
      let isSame = picked?.subscription == current.subscription && trimmed == current.model
      Button("Rotate") {
        guard let picked else { return }
        if picked.subscription.provider != current.subscription.provider {
          isConfirming = true
        } else {
          rotate(to: picked)
        }
      }
      .disabled(picked == nil || isSame || trimmed.isEmpty || refusal(picked) != nil || check != nil)
    }
  }

  /// The picker's names for `option`'s account: the model the session would run there, picked, and the
  /// names Corc knows for its provider (`RotateToModels`).
  private func modelNames(_ option: RotateToOption) -> [String] {
    RotateToModels.names(current: option.model, known: knownModels[option.subscription] ?? [])
  }

  /// The models Corc knows for `account`'s provider: Claude's presets from Settings ▸ Agents (A11),
  /// or the account's own Codex model list (`CodexModelCatalog`), read off the main thread.
  private static func knownModels(for account: Subscription) async -> [String] {
    switch account.provider {
    case .claude:
      return ClaudeModelPreset.allCases.map(\.rawValue)
    case .codex:
      let home = AgentToolchainConfiguration.current.codexHomeByWorkspace[account.workspace]
      return await Task.detached(priority: .utility) { CodexModelCatalog.presets(codexHome: home) }.value
    }
  }

  /// Why the picked move can't run now: the rotation's own reason first, then the account's.
  private func refusal(_ picked: RotateToOption?) -> String? {
    if case .unavailable(let reason) = automation.availability(.rotateTo, pane: sheet.pane) { return reason }
    guard let picked else { return nil }
    if let reason = picked.unavailableReason { return "\(picked.name) \(reason)." }
    return launchRefusals[picked.subscription]
  }

  private func rotate(to picked: RotateToOption?) {
    guard let picked, check == nil else { return }
    let target = RotationTarget(account: picked.subscription, model: model.trimmingCharacters(in: .whitespaces))
    check = Task {
      defer { check = nil }
      // Another account is checked again at the click: refused, the sheet stays open and says why (review-handoff F4).
      if !picked.isCurrent, let failover, let why = await failover.checkLaunch(pane: sheet.pane, to: target) {
        launchRefusals[picked.subscription] = why
        return
      }
      // Cancelled while the check ran (review-handoff2 L3): nothing moves.
      guard !Task.isCancelled else { return }
      automation.rotate(pane: sheet.pane, to: target)
      onDone()
    }
  }

  /// Cancel: a check still running moves nothing (review-handoff2 L3).
  private func close() {
    check?.cancel()
    onDone()
  }
}

/// History's "Rotate To Claude" (§6): after a move to another account, the account it left, once it has
/// room again. There is no automatic move back; the other vendor asks first (PF1).
struct FailoverMoveBackButton: View {
  let sheet: PaneAutomationSheet
  let automation: AgentAutomationControlling
  let onDone: () -> Void
  @State private var isConfirming = false

  var body: some View {
    if let failover = (automation as? AgentAutomationController)?.failover,
      let back = failover.moveBack(pane: sheet.pane)
    {
      Button("Rotate To \(back.option.name)") {
        if back.isOtherVendor { isConfirming = true } else { rotate(back.option) }
      }
      .disabled(back.refusal != nil)
      .help(back.refusal ?? back.option.line)
      .alert(FailoverText.otherVendorConfirmTitle(to: back.option.name), isPresented: $isConfirming) {
        Button(FailoverText.otherVendorConfirmButton) { rotate(back.option) }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text(FailoverText.otherVendorConfirm(to: back.option.subscription.provider))
      }
    }
  }

  private func rotate(_ option: RotateToOption) {
    automation.rotate(pane: sheet.pane, to: RotationTarget(account: option.subscription, model: option.model))
    onDone()
  }
}
