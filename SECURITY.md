# Security Policy

## Current status

Corc is a source release of a personal app. `Scripts/install.sh` builds it and signs it with your own Apple
Development certificate, or ad hoc without one. There is no supported release, and no Developer ID-signed or
notarized build.

## Reporting a vulnerability

Do not open a public issue for suspected vulnerabilities, exposed secrets, authentication data,
unsafe process control, or destructive automation. Use the repository's private vulnerability
reporting or Security Advisory flow. Include the affected revision, macOS version, provider CLI
version, observable impact, and the least-sensitive reproduction possible.

Never attach real credentials, provider account homes, raw shell environments, private project
contents, unredacted transcripts, databases, or diagnostic bundles. If sensitive data was exposed,
revoke or rotate it with the owning provider before continuing the report.

## Security boundaries

- Official provider CLIs own their authentication secrets. Corc must not copy, export,
  synchronize, or commit them.
- The app signals only processes it started and recorded: session trees (TerminalCore), bounded
  children such as usage probes and audits (CommandOSShell `BoundedProcess`), the login-shell read,
  git commands that time out or are cancelled, the Codex version probe, and Playbooks' sweeps of an audit's recorded
  tree, including one left by an earlier run after a crash. There is no background engine yet; the
  2026-08 design's supervised engine is deferred to Phase 4.
- Quit first asks about unsaved files. Then it ends every session's processes, a login shell still
  running, a running audit and the usage monitor, in about 1.5 s at most
  (`App/Sources/AppDelegate.swift`). A process that outlives that is logged, not waited for.
- Notifications are hints, not execution authority. Remote command (CloudKit, an enrolled iPhone)
  is a Phase 4 boundary and does not exist yet.
- The 2026-08 rule that consequential commands need stable IDs, explicit authority, expected
  revisions, audit events and idempotent handling stays the target for the Phase 4 engine.
- The target is secret-deny by default for logs, evidence, backups, notification text and
  diagnostics. Today, a playbook's `agent.log` and reports can hold secrets an audit read. They stay
  in the user-only data folder and never go in a repository (Help `data-locations.md`).

## Publication gate

No commit may include credentials, environment files, signing keys, provider homes, owner-specific
paths, private project state, or generated diagnostic data.
