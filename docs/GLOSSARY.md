# Corc Glossary

CommandOS = the app's name until 2026-10 (now Corc, bundle name "Corc the Cyborg"); the files under `docs/evidence` are frozen records and keep the old name.

These definitions began in the 2026-08 discovery. Product words the shipped app uses (Playbook,
Own copy, Relaunch, Sign In…, the usage view) are defined for users in the in-app Help topics
(`Packages/HelpCore/Sources/HelpCore/Topics/`); this file keeps the planning and orchestration words.

## Adversarial gate

An independent review that tries to disprove a plan or consequential implementation claim before
execution or release.

## Ask

A question from the app that needs the owner: a rotation to approve, a usage limit, a pane that waits, a message that failed,
a playbook to review. Corc shows it in the bubble with a ✓ button (the action, with a plain verb like Rotate or Show) and a ✗
button (Not now, Later or Dismiss). The banner and the bubble show the same ask; answering in one clears the other. The words
are fixed by the app, never written by a model.

## Bubble

The small speech panel beside Corc. Collapsed, it shows the top ask and "N more". Expanded, it shows up to four asks. It also
holds the question field and the typed answer. "The question part" is the field and the answer.

## Context

The information currently loaded into a model's context window. It is limited and must not be the
only place durable project state exists.

## Corc

The app's name since 2026-10-28, and the name of the small toad cyborg in its corner. In Help, "Corc" means the cyborg. In a
sentence about the app, "Corc" means the app. Its bundle name is "Corc the Cyborg" (the Dock, the menu bar, About). Internal
names stay `CommandOS…` (plan T1).

## Corc the Cyborg

The full name of the app: the bundle, `Corc the Cyborg.app`, and the data folder `corc-the-cyborg`. Both names change on disk
at the rename install (IN). Until then the installed app is still `CommandOS.app`.

## Lane

A focused execution stream owned by one AI session. A lane has a bounded scope, reporting
contract, and stop condition.

## Orchestrator

The session responsible for maintaining the program view: decomposing work, sequencing sessions,
routing questions, monitoring lanes, enforcing gates, and preserving durable state.

## Orchestrator context

Durable background information available to the orchestrator without permanently expanding its
standing instruction prompt. Its exact storage and retrieval model is not yet designed.

## Panel (the Corc panel)

The window that holds Corc and the bubble. Docked, it is a child of the main window and sits in its bottom-right corner.
Floating, it is its own panel that stays on every Space, above other windows when "Always on top while floating" is on. It takes
the keyboard only while the owner types in the question field.

## Park

Record a blocked question or task durably, release any interactive stall, and continue everything
that does not depend on the answer.

## Plan

A dependency-aware set of sessions. Every plan receives an adversarial review before execution.

## Role index

A durable mapping from a logical role such as `orchestrator` to the current concrete session and
its communication endpoint. This is a watcher precedent, not yet a Corc design decision.

## Rotation

Transfer responsibility from a context-constrained session to a fresh successor while preserving
durable state, messages, authority, and user visibility.

## Safe point

A moment when a session can rotate without interrupting a destructive action, unresolved
adjudication, protected fixture window, or another non-repeatable operation.

## Session

A batch of approximately 1–10 issues intended to complete within one context window. Its contract
declares inputs, outputs, stop conditions, dependencies, and whether it can run in parallel.

Note (2026-10-07): the shipped app also uses "session" for one terminal or agent pane in the Sessions
grid (Help `sessions.md`). Whether both meanings stay, and if not, which one gets a new word, is an
open question for the owner.

## Subscription

One authenticated Claude or Codex account and its associated limits, credential/configuration
home, and session namespace.

## Task list

The durable collection of work Corc exposes to the orchestrator and owner. Its relationship
to sessions, plans, external issues, and repositories remains to be designed.
