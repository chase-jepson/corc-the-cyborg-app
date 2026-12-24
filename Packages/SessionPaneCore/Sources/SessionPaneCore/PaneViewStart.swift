import SessionAllocation

/// When a pane's terminal view is made (#89, `docs/evidence/codex-live-cx8b-2026-11-04.md` finding 3). A Codex screen read needs a view: Codex writes no record while it waits at its prompt or at a
/// dialog, so Corc reads where a write would land from what the view shows. With no view, a Codex pane reads `.cannotTell(.noScreen)`, and every write waits: a message held 86 s on a
/// relaunched pane, a rotation's Continue 103 s on a fresh session, each until a Show. So a Codex agent pane gets its view when it starts, with no window and no frame, at its PTY's size. A first mount embeds
/// that same view. This holds whether Type into Codex sessions is on or off: the toggle can flip later.
///
/// A Claude pane keeps today's path: no view until a surface shows it. Its hooks say where it stands, but it has a hold of this kind too: a Claude session's first message waits for
/// a look at its empty input box, and that look needs a view, so a Claude pane never shown holds its messages until a Show (Help, agent-messages). Whether it gets a view at its start is
/// a later call. A shell pane never reaches this rule.
public enum PaneViewStart {
  /// A pane of `provider` gets its view as it starts. A hidden successor doesn't yet: its headless terminal answers until adopt, and a view would answer each query a second time (I28). It gets one at adopt.
  public static func comesWithThePane(provider: Provider) -> Bool {
    provider == .codex
  }
}
