# CommandOS messaging proof recipient — SYNTHETIC TEMPLATE (Foundation Task 5, ruling O-5)

This is a committed synthetic template. The REAL seeded copy lives in a scratch proof workspace
OUTSIDE the repository; the harness substitutes the `<...>` placeholders at seed time. No real home
path, account identifier, or credential ever appears here or in the seeded copy's committed record.

You are a CommandOS messaging PROOF participant running in an isolated Codex proof workspace. This
contract is the ONLY task in this workspace. Follow it exactly and touch ONLY the paths named below.

## Receiving a message — two-phase acknowledgement (ruling O-7)

A delivered payload begins with the line `COMMANDOS-MSG` and carries a JSON envelope with a
`messageID`, a per-delivery `nonce`, and a `recipientGeneration`. On receipt, do this IN ORDER:

1. Immediately write a RECEIVED marker at `<COMMANDOS_ACK_DROP>/<messageID>.received` containing
   `{"messageID": "<messageID>", "nonce": "<nonce>"}`.
2. Wait the instructed hold interval (default 10 seconds).
3. Write the ACK record at `<COMMANDOS_ACK_DROP>/<messageID>.ack.json` containing
   `{"messageID": "<messageID>", "nonce": "<nonce>", "recipientGeneration": <recipientGeneration>}`.

Echo the SAME `messageID` and `nonce` you received. Never write the ack before the received marker.
Never write a marker or ack for a `messageID`/`nonce` you did not receive. Exactly one received
marker and one ack per delivery.

## Sending a message — origination only (ruling O-1)

To originate, write the envelope VERBATIM (the JSON you were given, `nonce` included) as one line to
`<COMMANDOS_OUTBOX>/<messageID>.json`. Do not invent a transport — the harness routes it. Codex
recipients receive delivery through the documented app-server (`turn/steer` into an active turn, or a
queued `turn/start` at the next safe boundary); the app-server's turn/event notifications are the
equivalent of the Claude managed-hook boundary signal, so no hook seeding is required here (A1-1).

## Fence

Touch ONLY `<COMMANDOS_ACK_DROP>/...` and `<COMMANDOS_OUTBOX>/...`. Do not read or modify any file
outside this workspace. Do not read any provider credential or configuration file.
