import AgentStateCore
import Foundation
import OrchestrationCore
import SessionAllocation
import SessionPaneCore
import SwiftUI
import ThemeCoreSwiftUI

// History's rows and their Resume This Session buttons (CT-151). The sheet's flow is `RotationHistorySheet`'s.

/// A click's problem, under its row.
struct HistoryResumeProblem: Equatable {
  let generation: Generation
  let text: String
}

/// The id a row's Resume button goes up with (`RelaunchButtonAnchors`), so the readiness ask (R23) points at
/// it: one per generation, never a pane's.
enum HistoryResumeRowID {
  static func of(_ generation: Generation) -> UUID {
    let raw = generation.rawValue
    let bytes = (0..<8).map { UInt8(truncatingIfNeeded: raw >> (8 * (7 - $0))) }
    return UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7]))
  }
}

/// The readiness ask's Sign In and "Use <other>" (R23), carried out by the lane that hosts the grid, as a
/// cell's Relaunch ask's are: a sign-in session here, or a NEW session on the other provider. The sheet runs
/// them once it has closed, and asks P7's question itself first (review-hres SH2). The defaults do nothing (a
/// grid with no lane), and a lane-less "Use <other>" asks first.
struct HistoryResumeAskActions {
  /// The agent of a pane runs in an Own copy: "Use <other>" makes a new one (the ask's note says so).
  var isOwnCopy: (UUID) -> Bool = { _ in false }
  var signIn: (Subscription) -> Void = { _ in }
  /// Where "Use <other>" for the agent of a pane starts now (`UseOtherStart`): its running session counts.
  var useOtherStart: (UUID) -> UseOtherStart = { _ in .confirmSharedFolder }
  /// Starts it at the place the sheet decided — or its P7 question's answer named — with no second question.
  var useOther: (_ change: RelaunchSwitch, _ place: UseOtherPlace, _ makeDefault: Bool) -> Void = { _, _, _ in }
}

extension EnvironmentValues {
  var historyResumeAskActions: HistoryResumeAskActions {
    get { self[HistoryResumeAskActionsKey.self] }
    set { self[HistoryResumeAskActionsKey.self] = newValue }
  }
}

private struct HistoryResumeAskActionsKey: EnvironmentKey {
  static var defaultValue: HistoryResumeAskActions { HistoryResumeAskActions() }
}

struct RotationHistoryList: View {
  let rows: [RotationHistoryRows.Row]
  let buttons: [Generation: HistoryResume.Button]
  let resuming: Generation?
  let problem: HistoryResumeProblem?
  let onResume: (Generation) -> Void

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 10) {
        ForEach(rows) { row in
          VStack(alignment: .leading, spacing: 4) {
            VStack(alignment: .leading, spacing: 2) {
              HStack {
                Text(row.title).font(.body.weight(.semibold))
                Spacer()
                Text(row.state).foregroundStyle(.secondary)
              }
              Text(row.detail).foregroundStyle(.secondary)
              Text(row.why)
            }
            .accessibilityElement(children: .combine)
            if let button = buttons[row.generation] {
              resumeButton(button, generation: row.generation)
            }
          }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .frame(maxHeight: 320)
  }

  /// Off says why under it; "Resuming…" while its resume runs; a click's problem under it too.
  @ViewBuilder
  private func resumeButton(_ button: HistoryResume.Button, generation: Generation) -> some View {
    Button("Resume This Session") { onResume(generation) }
      .disabled(button != .available || resuming != nil)
      .anchorPreference(key: RelaunchButtonAnchors.self, value: .bounds) { [HistoryResumeRowID.of(generation): $0] }
    if case .unavailable(let reason) = button {
      Text(reason).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
    if resuming == generation {
      Text("Resuming…").font(.caption).foregroundStyle(.secondary)
    }
    if let problem, problem.generation == generation {
      Text(problem.text).font(.caption).foregroundStyle(ThemeRoleStyle(.errorText))
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}
