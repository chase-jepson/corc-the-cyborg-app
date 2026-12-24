import AppKit
import CommandOSShell
import OrchestrationCore
import SessionMessaging
import SwiftUI
import ThemeCoreSwiftUI

/// Agents sheet ▸ Messages (core-three §5, F2 #4): this project's messages between agents, newest first —
/// time, from → to, first line, state chip, and why one waits or failed. Deliver Now (with PF9's confirm
/// when a draft or an earlier unconfirmed write goes too), Retry for Not confirmed, Cancel, Copy. A second
/// Corc shows the list read-only (Review Focus 5). Glue only: the rules are the service's packages'.
/// `needs live-drive`: SwiftUI rendering cannot be verified headlessly.
struct MessagesView: View {
  let project: ProjectContext
  var isShown = true

  @Environment(AppModel.self) private var app
  @State private var confirming: PendingDeliverNow?

  private var messaging: MessagingService? { app.automation?.messaging }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("Messages — \(project.name)").font(.headline).padding(8)
      notices
      Divider()
      if let messaging {
        list(messaging)
      } else {
        placeholder("Messages between agents need agent automation, which is off.")
      }
    }
    .frame(minWidth: 480, minHeight: 360)
    // The theme's text colors, inside this view so its list survives a theme switch.
    .cockpitContentForeground()
    .task(id: isShown) {
      // A refusal line is for one look: opening the sheet again starts it clean.
      if isShown { messaging?.clearActionProblem() }
      _ = messaging?.projectKey(for: project.url)
    }
    .confirmationDialog(
      "Deliver this message now?", isPresented: isConfirming, presenting: confirming
    ) { pending in
      Button("Deliver Now") { messaging?.deliverNow(message: pending.id, confirmed: pending.lines) }
      Button("Cancel", role: .cancel) {}
    } message: { pending in
      Text(pending.lines.joined(separator: "\n"))
    }
  }

  // MARK: Notices

  @ViewBuilder
  private var notices: some View {
    if let messaging {
      VStack(alignment: .leading, spacing: 4) {
        switch messaging.mode {
        case .readOnly: notice(MessagingText.readOnly)
        case .off(let reason): notice(reason)
        case .serving where !messaging.isDelivering: notice(MessagingText.settingOff)
        case .serving, .notStarted: EmptyView()
        }
        ForEach(messaging.messageToolsNotices(projectRoot: project.url), id: \.self) { notice($0) }
        if let problem = messaging.shownActionProblem {
          Text(problem).font(.caption).foregroundStyle(ThemeRoleStyle(.errorText))
        }
      }
      .padding(.horizontal, 8)
      .padding(.bottom, 8)
    }
  }

  private func notice(_ text: String) -> some View {
    Text(text).font(.caption).foregroundStyle(ThemeRoleStyle(.warning)).fixedSize(horizontal: false, vertical: true)
  }

  private func placeholder(_ text: String) -> some View {
    Text(text).foregroundStyle(.secondary).padding(8).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  // MARK: The list

  @ViewBuilder
  private func list(_ messaging: MessagingService) -> some View {
    if let key = messaging.projectKeys[project.url.path], let messages = messaging.messages(of: key) {
      if messages.isEmpty {
        placeholder("No messages between agents in this project yet.")
      } else {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(messages) { message in
              row(message, messaging: messaging)
              Divider()
            }
          }
        }
      }
    } else {
      placeholder("Reading this project's messages…")
    }
  }

  private func row(_ message: LedgerMessage, messaging: MessagingService) -> some View {
    HStack(alignment: .top, spacing: 8) {
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 6) {
          Text(message.createdAt, format: .dateTime.hour().minute()).monospacedDigit().foregroundStyle(.secondary)
          Text("\(message.message.senderName) → \(message.message.recipientName)").lineLimit(1)
          chip(message.state)
        }
        Text(message.body.firstLine).lineLimit(1).truncationMode(.tail)
        if let why = why(message, messaging: messaging) {
          Text(why).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      actions(message, messaging: messaging)
    }
    .padding(8)
  }

  private func chip(_ state: MessageState) -> some View {
    Text(state.label)
      .font(.caption)
      .padding(.horizontal, 6)
      .padding(.vertical, 1)
      .background(Capsule().strokeBorder(.secondary.opacity(0.6)))
      .foregroundStyle(state == .failed || state == .expired ? AnyShapeStyle(ThemeRoleStyle(.errorText)) : AnyShapeStyle(.secondary))
  }

  /// Why it waits (the badge's hover), or why it is not confirmed or failed.
  private func why(_ message: LedgerMessage, messaging: MessagingService) -> String? {
    if message.state.isWaiting { return messaging.holds[message.recipient].map { "Waits: \($0)." } }
    if let reason = message.reason { return "\(reason.prefix(1).uppercased())\(reason.dropFirst())." }
    return messaging.wentOnAfterQuiet.contains(message.id) ? MessagingText.wentOnAfterQuiet : nil
  }

  @ViewBuilder
  private func actions(_ message: LedgerMessage, messaging: MessagingService) -> some View {
    let isOn = messaging.isDelivering
    HStack(spacing: 6) {
      if message.state == .queued {
        Button("Deliver Now") { deliverNow(message, messaging: messaging) }
          .disabled(!isOn)
          .help(MessagingText.deliverNowHelp)
      }
      if message.state == .uncertain {
        Button("Retry") { messaging.retry(message: message.id) }
          .disabled(!isOn)
          .help(MessagingText.retryHelp)
      }
      if message.state == .queued || message.state == .uncertain {
        Button("Cancel") { messaging.cancel(message: message.id) }
          .disabled(!isOn)
          .help("Drop this message.")
      }
      Button("Copy") {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(message.body.text, forType: .string)
      }
      .help("Copy the message text.")
    }
  }

  private func deliverNow(_ message: LedgerMessage, messaging: MessagingService) {
    switch messaging.deliverNowCheck(message: message.id) {
    case .refused(let reason): messaging.refuse(message: message.id, reason: reason)
    case .confirm(let lines): confirming = PendingDeliverNow(id: message.id, lines: lines)
    case .ready: messaging.deliverNow(message: message.id)
    }
  }

  private var isConfirming: Binding<Bool> {
    Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } })
  }
}

/// A Deliver Now that waits for Chase's confirm, and what the confirm says.
private struct PendingDeliverNow: Identifiable {
  let id: UUID
  let lines: [String]
}
