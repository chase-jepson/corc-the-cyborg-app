# Corc the Cyborg

Corc the Cyborg is the small toad cyborg in the corner of the main window. It shows you what needs you, and it answers questions about the app. In this topic, **Corc** means the cyborg.

## What Corc is

- Corc reads the Help and the app's live state each time you ask. It is not trained on the app.
- Corc's asks and the bubble's notes are built by the app from fixed words. They need no model and cost nothing.
- Only a question you type calls a model.
- A typed answer cannot run a command, open a file, change a setting or type into a session. It is plain text with Help page buttons.
- To hide Corc, turn off **Show Corc** in Settings ▸ Corc. The banners and notifications stay.

## Where Corc sits

- With the main window on screen, Corc sits in its bottom-right corner and moves with it.
- When the main window is minimized or closed, Corc floats on its own, on every Space and beside full-screen apps. This needs **Float when the main window is minimized** on. With **Always on top while floating** on, it stays above other windows.
- Drag Corc to move it while it floats. Corc remembers the spot.
- Corc takes the keyboard when its question field opens. Esc, or a click in a session, gives the typing back. With another app in front, the keys can stay with Corc after the field closes. Click where you want to type.
- VoiceOver reads Corc as one button named Corc.

## Asks

An ask is a question from the app that needs you, for example a rotation to approve, a usage limit, a session that is waiting, a message that failed, a playbook to review, notifications that are off, or a file that changed on disk. Corc shows the top ask in a bubble next to it.

- **✓** does what the ask asks, like Rotate or Show. **Later** and **Dismiss** hide the ask in the bubble only. The banner and any notification stay. When **✗** is a real "no", Later is in the ask's shortcut menu (Control-click).
- With more than one ask, the bubble shows the first and "N more". Click it to see up to four asks at once, and click **Show less** to go back.
- Answer in the banner or in the bubble. The other one clears at once.
- A rotation, usage-limit or failed-message notice goes away when its ask is answered or gone. Handoff notices and the "continued" and "Rotated" notices stay. See [Notifications](notifications.md).
- A click on an ask that changed meanwhile runs nothing. Corc says "That ask changed."
- When **Show asks in Corc's bubble** is off, asks show in banners and notifications only.

## Ask Corc a question

1. Click Corc. A field opens with the cursor in it: "Ask Corc a question".
2. Type a question and press Return.
3. Read the answer under the field. Click a Help page button to open that page.

Click Corc again to close the field when nothing is typed or waiting. If something is typed or waiting, the click puts the cursor back in the field. Esc closes it while you type in it. Otherwise Esc goes to the session. A click in a session closes the field only when nothing is typed, waiting or shown. An answer stays until you close the field. A new question replaces the one in progress. If you close the bubble while Corc works, the answer is dropped.

## What goes to the model

A question sends this to the model provider:

- the question, as you typed it;
- the Help sections that match it, up to about 6,000 tokens of Help text, and a list of Help page titles;
- counts and states: panes working, waiting, at a limit or nearly full; open asks by kind; usage percents; whether each provider is ready; and a few settings, like the rotation mode.

Corc never puts names, paths or contents in what it sends. That means no pane, project, branch or playbook names, no folder paths, no emails or ids, and no message, handoff, prompt or file text. A pane is "pane 2" in what it sends. Corc swaps the pane's real name in only when it shows you the answer, on your Mac.

Two things to know:

- The question goes as you typed it. Do not type a secret.
- Claude adds its own details to every call, like the path of Corc's work folder. That path is inside the data folder under your home folder, so it holds your macOS user name.

Corc runs each question with no tools, from an empty work folder of its own. It never starts in a project folder.

## Which model answers

- Claude answers, with the Haiku model. Corc picks the first signed-in Claude account that is not at its usage limit. The question counts toward that account's usage.
- Corc does not use Codex for answers yet, whatever Codex version you run. A Mac with only Codex gets Help page buttons, not typed answers.
- A call stops after 30 seconds. One question runs at a time.

## When Corc answers from the Help

When no model can answer, Corc finds the best Help pages on your Mac and shows up to three as buttons. This lookup sends nothing. You see:

| Situation | What Corc says |
|---|---|
| No account is signed in | "No model is signed in. These Help pages match:" and "Sign in to Claude or Codex for typed answers." |
| Every signed-in account is at its usage limit | "Every signed-in account is at its usage limit. These Help pages match:" |
| No Claude account can answer, and a Codex account could | "I can't use Codex for answers yet. These Help pages match:" |
| The account is signed out | "Claude is signed out." or "Codex is signed out." and "Sign in to Claude or Codex for typed answers." |
| The call failed or timed out | "That did not work. Try again in a moment." |
| Corc's data folder is inside a Git repository | "I can't answer while my data folder is inside a Git repository: {folder}." and "I answer again once that folder is no longer a Git repository." See [Where Corc Keeps Its Data](data-locations.md). |

If no Help page matches, the line stops before "These Help pages match:".

## Settings

Settings ▸ Corc has these settings. A change applies at once.

| Setting | Default | What it does |
|---|---|---|
| Show Corc | On | Shows or hides Corc. The banners and notifications stay. |
| Corc size | Medium | Small, Medium (the default) or Large: Corc is 64, 100 or 150 points high. |
| Animate Corc | On | Off, or Reduce Motion on in macOS, gives stills and blinks only. The bubble still shows everything. |
| Float when the main window is minimized | On | Corc floats when the main window is minimized or closed. |
| Always on top while floating | On | A floating Corc stays above other windows. It has no effect while floating is off. |
| Show asks in Corc's bubble | On | Off keeps asks in the banners and notifications. |
| Sounds | Off | Plays a short tone for a new ask, a ready answer and a failed call. |

**Reset Settings…** in Settings ▸ General puts every Corc setting back to its default. See [Settings](settings.md).

## Sounds

- Sounds are off by default. Turn them on in Settings ▸ Corc.
- A new ask plays a short rising chirp. A ready answer plays a soft blip. A failed call plays a low tone.
- Several asks that arrive together play one chirp. A pane that waits again counts as new.
- The chirp needs **Show asks in Corc's bubble** on. Sounds still play while **Show Corc** is off.
- With Sounds on, the chirp also plays at launch when asks are already waiting.

## Sleep

After about 10 minutes with no typing in any window of the app, and no ask waiting, Corc yawns and falls asleep. Hover over Corc, or click it, to wake it. Corc stays awake only for asks the bubble shows: an ask hidden with Later, or **Show asks in Corc's bubble** off, lets Corc sleep. With **Animate Corc** off, Corc blinks and never sleeps.

If Corc does not appear, check that **Show Corc** is on in Settings ▸ Corc. With the main window minimized or closed, Corc shows only if **Float when the main window is minimized** is on.
