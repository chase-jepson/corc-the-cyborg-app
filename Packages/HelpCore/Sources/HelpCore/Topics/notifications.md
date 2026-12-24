# Notifications

Corc sends four kinds of notifications. While Corc is in front, waiting and rotation notifications hold back for the sessions you can see.

| Notification | When it comes | While Corc is in front |
|---|---|---|
| "claude·personal·opus is waiting on you" | An agent goes from Working to Waiting. | Sent only for agents you can't see |
| Usage at 75% or 90% | You turned usage alerts on, and an account crosses a threshold. | Sent |
| Agent notices | Something about an agent needs your attention: a usage limit, a rotation, a message that failed, or Codex opening a different conversation. | Sent, except "Rotation pending" and "Rotated" for sessions you can see |
| Playbook results, like "Security: 2 new · 5 open" | A playbook run has news or a problem. | Sent |

## Waiting notifications

- Only agents send them. Shells never do.
- You get one each time an agent goes from Working to Waiting, at most one per session per minute. They make no sound.
- While Corc is the active app, they come only for agents you can't see: in another project, hidden behind a maximized session or the Single layout, or in a minimized or closed window. Sessions on screen send none. This includes while the Help or Settings window is in front.
- While a crowded grid scrolls, Corc counts no session as on screen, so each finished agent sends a banner.
- The notification goes away when you focus that session, or when the agent works again or exits.
- Agents in every project can notify you. The notification names the project, so switch to that project first.
- Clicking the notification does not jump to the session. Click the session, or press its key from ⌘1–⌘9.

Waiting is a guess: 5 seconds with no output. See [Sessions](sessions.md).

A turn that Corc started for a rotation, the handoff request or a fresh session's first turn, sends no waiting notification when it ends. A permission prompt during that turn still does. A turn that a message from another agent started notifies as usual.

## Agent notices

| Notice | When it comes |
|---|---|
| "Claude Personal: 5-hour limit reached" | A session hit a usage limit. It names the session and the time it stopped. See [Usage Limits](usage-limits.md). |
| "Claude Personal: continued" | Claude went on by itself after the reset. |
| "Rotation pending — claude·personal·opus" | A rotation became pending. It says what the session's rotation banner says, like "Context 72% — a fresh session takes over when you click Rotate Now. Claude's /rename name and scheduled tasks don't carry over." Once per rotation and reason, only while you can't see that session. At most one per session per minute. Not for your own **Rotate Now** or **Rotate To…**, and not while rotation is off for that session. See [Context and Rotation](context-and-rotation.md). |
| "Rotated — claude·personal·opus" | A fresh session took over. Only while you can't see that session. It also says what the fresh session didn't keep, like bypass permissions on another account, and what Corc stopped at **Rotate anyway at**, like "Rotated at 90%. Corc stopped npm." |
| "Rotation didn't finish — claude·personal·opus" | A rotation failed. It says why, and whether the old session keeps working. |
| "Message to claude·personal·opus 2 not delivered" | A message failed, or "… expired" after 24 hours. Other message states send none. See [Agent Messages](agent-messages.md). |

A rotation you cancel, or one that stopped because you typed or left text unsent, sends none.

Each session has one rotation notification at a time: "Rotated" or "Rotation didn't finish" replaces its "Rotation pending".

A rotation, usage-limit or failed-message notice goes away when its ask is answered, in the banner or in Corc's bubble, or when the ask is gone. Handoff notices and the "continued" and "Rotated" notices stay. Waiting notifications keep their own rules, above. See [Corc the Cyborg](corc.md).

"You can't see that session" means the same as for waiting notifications: Corc is not in front, its window is hidden, minimized or covered, the session is in another project, it is hidden behind a maximized session or the Single layout, or a crowded grid scrolls. A usage move that a handoff notice already names sends no rotation notice of its own.

## Playbook notifications

- A playbook run sends one when it has news or a problem: new or reopened findings, unreadable findings, a fence breach, a failure, a timeout, an interruption, a stop for usage, or a pause Corc made.
- A quiet run, a run you stopped and a skipped run send none.
- Click one to open the Playbooks window at that run. This works whatever windows are open. A sheet in the main window stays open.

See [Playbooks](playbooks.md).

## Turn waiting notifications off

Settings ▸ Notifications & Usage ▸ **Notify when an agent is waiting** is on by default. Turning it off:

- stops waiting notifications and removes the ones already shown;
- hides the notifications-off banner;
- stops Corc asking macOS for permission when it starts;
- gives Claude Code its own banners back for agents launched after that. See the next section.

The same tab shows whether macOS allows Corc notifications, with **Open System Settings**.

## One banner per agent

While **Notify when an agent is waiting** is on, the banner for an agent comes from Corc, not from Claude Code. Agents that Corc launches then:

- carry the variable `COMMANDOS_AGENT_SESSION=1`;
- turn off the ECC plugin's Stop banner, the "Claude Code" banner at the end of each reply. They add `stop:desktop-notify` to `ECC_DISABLED_HOOKS` and keep any hook ids you already turned off there.

This applies when an agent is launched, and when it is relaunched. An agent that is already running keeps what it started with. If macOS notifications for Corc are off, or their alert style is None, agents keep Claude's own banners.

- A Claude Code notification hook of your own can check `COMMANDOS_AGENT_SESSION` and stay quiet when it is set.
- Turn the setting off to get Claude's banners back. It applies to agents launched after that.
- Corc never adds these to a shell. A `claude` that you type in a shell keeps its own banners, because Corc does not watch it.
- Corc turns off only the ECC Stop banner in Claude Code. Codex agents get the same two variables, but Corc changes none of Codex's own settings. If Codex shows notices of its own, it keeps them.

## Allow notifications

macOS asks for permission the first time Corc starts, unless waiting notifications are off in Settings. If it has not asked yet, it asks the first time you turn on a playbook. If notifications are off, a banner above the Sessions grid says "Notifications are off for Corc" while an agent is on screen.

- Click **Open Settings** to go to System Settings ▸ Notifications ▸ Corc the Cyborg.
- Click × to hide the banner.

To turn off every Corc notification, use System Settings ▸ Notifications ▸ Corc the Cyborg.
