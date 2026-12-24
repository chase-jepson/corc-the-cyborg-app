# ADR 0001: Record Architecture Decisions

- Status: Accepted
- Date: 2026-08-17
- Deciders: Product owner and working technical agent

## Context

Corc will evolve across provider contracts, process supervision, persistence, macOS
integration, remote control, and distribution. The reasoning behind a choice must remain visible to
future human and agent contributors without relying on conversation history.

## Decision

Significant architecture decisions are recorded in `docs/adr/`.

- Filenames use `NNNN-kebab-title.md` with a zero-padded sequence.
- Each ADR contains Status, Date, Deciders, Context, Decision, and Consequences.
- Status values are `Proposed`, `Accepted`, `Deprecated`, or `Superseded by ADR-NNNN`.
- Accepted ADRs are append-only except for status and a link to the superseding ADR.
- A proof-gated decision links to its sanitized evidence manifest.

## Consequences

Contributors can distinguish approved architecture from historical reference and prototype
experiments. Changing a foundational decision requires an explicit new reviewable record.
