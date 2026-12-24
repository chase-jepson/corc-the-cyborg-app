import PlaybookCore
import SessionAllocation
import SwiftUI
import ThemeCoreSwiftUI

/// One playbook in the detail pane (plan §3.11): its name and chip, what stops it, the controls, its
/// header lines (role, target, schedule, account, model, time limit), and its runs.
struct PlaybookDetailView: View {
  let playbooks: any PlaybooksProviding
  let row: PlaybookRow
  let group: PlaybookProjectGroup
  let library: PlaybookLibrary
  @Binding var runSelection: PlaybookRunRef?
  let routes: PlaybookRoutes
  let onFailure: (String) -> Void

  var body: some View {
    ScrollView {
      // The theme's text colors go on each part, never around the controls or the runs: that modifier
      // branches on the theme, and those keep @State (an open alert, the loaded runs; themes plan A14.2).
      VStack(alignment: .leading, spacing: 18) {
        VStack(alignment: .leading, spacing: 18) {
          header
          ForEach(notes, id: \.text) { note in
            PlaybookNoteLine(note: note)
          }
        }
        .cockpitContentForeground()
        PlaybookControlsBar(
          playbooks: playbooks, row: row, state: controlState, isUsageOn: library.isUsageOn, onFailure: onFailure)
        VStack(alignment: .leading, spacing: 18) {
          fileButtons
          facts
          Divider()
        }
        .cockpitContentForeground()
        PlaybookRunsSection(
          playbooks: playbooks, row: row, project: group.project, noRunsLine: controlState.noRunsLine,
          runSelection: $runSelection, routes: routes, onFailure: onFailure)
      }
      .padding(20)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private var controlState: PlaybookControlState {
    PlaybookControlState(
      chip: row.chip, mode: row.record.mode, isQueued: row.isQueued, schedule: row.definition?.schedule,
      block: library.unreadableState != nil ? .stateUnreadable : PlaybookLimitText.block(group.limit),
      scheduleHold: .current(isPauseAll: library.isPauseAll, isUsageOn: library.isUsageOn))
  }

  private var isReadOnly: Bool { group.limit == .copyOfListedRepository }

  // MARK: Header

  private var header: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text(row.displayName)
          .font(.title2.weight(.semibold))
          .lineLimit(2)
        PlaybookStateChip(chip: row.chip, runningSince: row.runningSince, layer: .content)
      }
      Text("\(group.project.name) · \(row.key.id)")
        .foregroundStyle(.secondary)
        .textSelection(.enabled)
    }
  }

  /// What stops or limits this playbook, most serious first.
  private var notes: [PlaybookNote] {
    var notes: [PlaybookNote] = []
    if let limit = group.limit {
      notes.append(PlaybookNote(limit == .copyOfListedRepository ? .neutral : .problem, PlaybookLimitText.full(limit)))
    }
    switch row.chip {
    case .invalid:
      let problem = row.problem.map(PlaybookAgentText.line) ?? "It can't be read."
      notes.append(PlaybookNote(.problem, "PLAYBOOK.md is invalid, so it never runs. \(problem)"))
    case .missing:
      notes.append(PlaybookNote(.neutral, "Its folder is gone. Its runs and findings are kept: put the folder back to use it again."))
    case .codexOff:
      notes.append(
        PlaybookNote(
          .neutral, "Codex playbooks are off. Codex can read any file on your Mac, so Corc runs only Claude playbooks for now."))
    default:
      break
    }
    switch row.record.mode {
    case .needsReview:
      notes.append(PlaybookNote(.attention, PlaybookGuardText.needsReviewNote(for: row.definition, record: row.record)))
    case .paused(.failures):
      notes.append(
        PlaybookNote(
          .problem, "Corc paused it after \(PlaybookTunables.failuresBeforePause) failed runs in a row. Check the "
            + "runs below, then Resume."))
    case .paused(.fenceBreach):
      notes.append(
        PlaybookNote(
          .problem, "Corc paused it after a fence breach. Check the runs below, then Resume."))
    case .paused(.modelNotFound):
      notes.append(
        PlaybookNote(
          .problem,
          PlaybookModelText.pausedNote(
            refusedModel: row.record.refusedModel, newestOutcome: row.lastRun?.outcome, definition: row.definition)))
    case .on where !library.isUsageOn:
      notes.append(PlaybookNote(.attention, PlaybookGuardText.usageOffWarning))
    default:
      break
    }
    // Only a run waiting behind another one: this playbook's own run shows Running while it gets ready.
    if row.isQueued {
      notes.append(PlaybookNote(.neutral, PlaybookStatusText.waitingNote))
    }
    return notes
  }

  // MARK: File

  private var fileButtons: some View {
    HStack(spacing: 16) {
      Button {
        routes.edit(row.fileURL, in: group.project)
      } label: {
        Label("Edit Playbook", systemImage: "square.and.pencil")
      }
      .disabled(row.chip == .missing || isReadOnly)
      .help(routes.editHelp(for: group.project))
      Button {
        routes.showInFinder(row.fileURL)
      } label: {
        Label("Show in Finder", systemImage: "folder")
      }
      .disabled(row.chip == .missing)
      .help("Show PLAYBOOK.md in Finder")
    }
    .buttonStyle(.cockpitBorderless)
  }

  // MARK: Facts

  private var facts: some View {
    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
      if let definition = row.definition {
        fact("Role", definition.shownRole)
        fact("Target", definition.shownTargets)
        GridRow {
          label("Schedule")
          VStack(alignment: .leading, spacing: 2) {
            Text(definition.schedule.displayText)
            if definition.schedule != .manual {
              Text(
                "Runs only while Corc is open. A missed run runs once, "
                  + "\(Int(PlaybookTunables.catchUpDelay / 60)) minutes after the next launch or wake.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
          }
        }
        fact("Account", accountText(definition))
        GridRow {
          label("Model")
          modelValue(definition)
        }
        fact("Time limit", "\(definition.timeLimitMinutes) minutes")
      }
      fact("File", relativeFilePath)
    }
  }

  private func fact(_ title: String, _ value: String) -> some View {
    GridRow {
      label(title)
      Text(value)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private func label(_ title: String) -> some View {
    Text(title)
      .foregroundStyle(.secondary)
      .gridColumnAlignment(.trailing)
  }

  private func accountText(_ definition: PlaybookDefinition) -> String {
    switch definition.account {
    case .auto: "\(definition.provider.rawValue.capitalized) · Auto (the account with the most room)"
    case .named(let workspace): PlaybookGuardText.accountText(Subscription(provider: definition.provider, workspace: workspace))
    }
  }

  /// The model, and a warning beside a name Corc does not know (R19): the playbook still runs.
  private func modelValue(_ definition: PlaybookDefinition) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Text(modelText(definition))
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
      if let warning = PlaybookModelText.warning(for: definition, known: playbooks.knownModels) {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
          Image(systemName: "exclamationmark.triangle.fill")
            .foregroundStyle(PlaybookTone.attention.style(in: .content))
            .accessibilityHidden(true)
          Text(warning)
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        .help(PlaybookModelText.unknownHelp)
      }
    }
  }

  private func modelText(_ definition: PlaybookDefinition) -> String {
    switch definition.model {
    case .auditDefault: "\(definition.resolvedModel) (the audit default)"
    case .named(let name): name
    }
  }

  /// `.commandos/playbooks/<id>/PLAYBOOK.md`, from the project folder.
  private var relativeFilePath: String {
    let root = group.project.url.path
    let path = row.fileURL.path
    return path.hasPrefix(root + "/") ? String(path.dropFirst(root.count + 1)) : path
  }
}

/// A line about what stops or limits a playbook.
struct PlaybookNote {
  let tone: PlaybookTone
  let text: String

  init(_ tone: PlaybookTone, _ text: String) {
    self.tone = tone
    self.text = text
  }
}

struct PlaybookNoteLine: View {
  let note: PlaybookNote

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Image(systemName: symbol)
        .foregroundStyle(note.tone.style(in: .content))
        .accessibilityHidden(true)
      Text(note.text)
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
    }
  }

  private var symbol: String {
    switch note.tone {
    case .problem: "exclamationmark.triangle.fill"
    case .attention: "exclamationmark.circle"
    case .active: "checkmark.circle"
    case .neutral: "info.circle"
    }
  }
}
