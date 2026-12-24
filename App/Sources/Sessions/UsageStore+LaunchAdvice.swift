import OrchestrationCore
import SessionAllocation
import UsageCore

/// The launch routing advice (plan §4, S4.3) from the app's live usage. One builder for the New
/// Session popover and the Agents… sheet, so both say the same thing. `LaunchAdvice.off` while usage
/// is off, so the pickers look and behave as they did before usage existed. What the forms ask about a
/// provider that is not ready comes from readiness instead (`ProviderReadinessSource.launchReadiness`).
extension UsageStore {
  func launchAdvice(provider: Provider, pick: Workspace?, model: String, toolchain: AgentToolchain) -> LaunchAdvice {
    LaunchAdvisor().advise(
      provider: provider, accounts: toolchain.accounts.map(\.subscription), currentPick: pick, model: model,
      quotas: quotaFacts.mapValues(\.launchQuota), isUsageOn: isEnabled)
  }
}
