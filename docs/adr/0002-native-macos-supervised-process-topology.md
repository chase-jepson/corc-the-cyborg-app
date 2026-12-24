# ADR 0002: Use a Native macOS App with a Supervised Process Topology

- Status: Accepted; deferred on 2026-09-08. The
  shipped app has no background engine or Session Host yet, and Quit ends every session's
  processes. This decision is a later target, not current behavior.
- Date: 2026-08-17
- Deciders: Product owner and working technical agent

## Context

Corc is Mac-first and must own PTYs, provider process trees, long-running work, XPC,
LaunchAgents, arbitrary user-selected repositories, native menus, multiwindow behavior, terminal
rendering, and rendered Markdown editing. Closing or quitting the interface must not terminate
approved work.

Wails would reuse UseAI's shell but would make native process and accessibility integration an
edge concern. Mac Catalyst would optimize for sharing an iPad application even though the later
iPhone companion has a different remote-control role.

## Decision

Use a native SwiftUI/AppKit Mac application communicating through versioned private XPC with a
separately supervised Swift background engine registered through `SMAppService`. The engine owns
operational truth. Each Corc-launched provider session runs beneath a lightweight Session Host
that owns one PTY and process tree.

The future iPhone companion is a separate native SwiftUI target sharing framework-neutral packages
and sanitized remote-command contracts, not the Mac execution engine.

This decision remains subject to the signed lifecycle, PTY, and CloudKit foundation proofs.

## Consequences

- Native macOS behavior, accessibility, and process control remain first-class.
- The UI can quit or crash without silently stopping background work.
- IPC, signing, reattachment, and update sequencing require explicit versioned contracts.
- Shared Mac/iPhone code is narrower than a Catalyst application but matches the products' distinct
  responsibilities.
