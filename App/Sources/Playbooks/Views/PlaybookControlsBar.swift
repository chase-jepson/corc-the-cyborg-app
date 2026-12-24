import PlaybookCore
import SwiftUI
import ThemeCoreSwiftUI

/// The detail pane's controls (plan §3.10 manual fallback, §3.11): Run Now / Stop, Pause / Resume,
/// Turn On / Turn Off, and Approve Changes for Needs review. Which show and which work comes from
/// `PlaybookControlState`. Run Now first shows the account, model and usage it would use (§3.8); Turn
/// On and Approve first show what each run uses, the schedule and the spend guard, and warn when usage
/// is off. Approve also says why it needs review and which pause it replaced (`PlaybookGuardText`).
struct PlaybookControlsBar: View {
  let playbooks: any PlaybooksProviding
  let row: PlaybookRow
  let state: PlaybookControlState
  let isUsageOn: Bool
  let onFailure: (String) -> Void
  @State private var runNowPrompt: RunNowPrompt?
  @State private var schedulePrompt: SchedulePrompt?

  var body: some View {
    HStack(spacing: 8) {
      Button(state.run.action == .runNow ? "Run Now" : "Stop", action: runOrStop)
        .disabled(!state.run.isEnabled)
        .help(runHelp)
      Button(state.pause.action == .pause ? "Pause" : "Resume", action: pauseOrResume)
        .disabled(!state.pause.isEnabled)
        .help(pauseHelp)
      Button(state.power.action == .turnOn ? "Turn On" : "Turn Off", action: turnOnOrOff)
        .disabled(!state.power.isEnabled)
        .help(state.powerHelp ?? (state.power.action == .turnOn ? "Run it on its schedule" : "Stop running it on its schedule"))
      if let approve = state.approve {
        Button("Approve Changes") { schedulePrompt = .approve }
          .disabled(!approve.isEnabled)
          .help(state.blockReason ?? PlaybookGuardText.approveHelp(for: row.record))
      }
    }
    // Inside this view, below its @State, so a theme switch never drops an open alert.
    .cockpitContentForeground()
    .alert(
      "Run \(row.displayName) now?", isPresented: isShowing($runNowPrompt), presenting: runNowPrompt
    ) { prompt in
      if prompt.canRun, let confirmed = prompt.spendLinesHash {
        Button("Run Now") {
          perform { try await playbooks.runNow(row.key, confirmedSpendLinesHash: confirmed) }
        }
        Button("Cancel", role: .cancel) {}
      } else {
        Button("OK") {}
      }
    } message: { prompt in
      Text(prompt.message)
    }
    .alert(schedulePrompt?.title(row.displayName) ?? "", isPresented: isShowing($schedulePrompt), presenting: schedulePrompt) {
      prompt in
      Button(prompt.confirmTitle(for: row.record)) {
        perform {
          switch prompt {
          case .turnOn: try await playbooks.turnOn(row.key)
          case .approve: try await playbooks.approveChanges(row.key)
          }
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: { _ in
      Text(scheduleMessage)
    }
  }

  // MARK: Actions

  private func runOrStop() {
    switch state.run.action {
    case .runNow:
      Task {
        let preview = await playbooks.runNowPreview(for: row.key)
        runNowPrompt = RunNowPrompt(preview, known: playbooks.knownModels)
      }
    case .stop:
      perform { try await playbooks.stop(row.key) }
    }
  }

  private func pauseOrResume() {
    switch state.pause.action {
    case .pause: perform { try await playbooks.pause(row.key) }
    case .resume: perform { try await playbooks.resume(row.key) }
    }
  }

  private func turnOnOrOff() {
    switch state.power.action {
    case .turnOn: schedulePrompt = .turnOn
    case .turnOff: perform { try await playbooks.turnOff(row.key) }
    }
  }

  private func perform(_ action: @escaping @MainActor () async throws -> Void) {
    Task {
      do {
        try await action()
      } catch {
        onFailure(error.localizedDescription)
      }
    }
  }

  // MARK: Words

  private var runHelp: String {
    switch state.run.action {
    case .runNow: state.blockReason ?? "Run it now, whatever its schedule. It shows the account and usage first."
    case .stop: row.isQueued && row.chip != .running ? "Cancel the waiting run" : "Stop the run and end its process"
    }
  }

  private var pauseHelp: String {
    switch state.pause.action {
    case .pause: "Stop its schedule for now. Run Now still works."
    case .resume: state.blockReason ?? "Run it on its schedule again, from now on"
    }
  }

  /// What Turn On or Approve Changes accepts (plan §3.11, review MED-1 and L1).
  private var scheduleMessage: String {
    guard let definition = row.definition else { return isUsageOn ? "" : PlaybookGuardText.usageOffWarning }
    return PlaybookGuardText.scheduleConfirm(
      for: definition, record: row.record, isUsageOn: isUsageOn, known: playbooks.knownModels)
  }

  private func isShowing<Value>(_ value: Binding<Value?>) -> Binding<Bool> {
    Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
  }
}

/// Run Now's confirmation: the numbers it would use, or why it can't run. The run refuses spend lines
/// other than the ones shown here (`spendLinesHash`, review L4).
private struct RunNowPrompt {
  let message: String
  let canRun: Bool
  /// nil only when there is no preview, so nothing can run.
  let spendLinesHash: String?

  /// `known`: a model Corc does not know gets its own line (R19).
  init(_ preview: PlaybookRunNowPreview?, known: PlaybookKnownModels) {
    spendLinesHash = preview?.spendLinesHash
    guard let preview else {
      message = "Corc can't run this playbook now."
      canRun = false
      return
    }
    message = PlaybookGuardText.runNowConfirm(
      account: preview.account, model: preview.model, timeLimitMinutes: preview.timeLimitMinutes, quota: preview.quota,
      known: known)
    canRun = preview.account != nil
  }
}

/// Turn On, or approving a Needs-review playbook's changes: both put it on its schedule, except that
/// approving keeps a pause the review replaced (R20).
private enum SchedulePrompt {
  case turnOn
  case approve

  func title(_ name: String) -> String {
    switch self {
    case .turnOn: "Turn on \(name)?"
    case .approve: "Approve the changes to \(name)?"
    }
  }

  func confirmTitle(for record: PlaybookRecord) -> String {
    switch self {
    case .turnOn: "Turn On"
    case .approve: PlaybookGuardText.approveConfirmTitle(for: record)
    }
  }
}
