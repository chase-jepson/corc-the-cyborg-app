# Usage and Launch Advice

Corc can show how much of each account's plan limits you have used, and show how much room each account has when you launch an agent. Usage is off until you turn it on.

## Turn usage on

Click **Usage** in the toolbar, then **Show Usage**. Corc checks each account right away, then about every 5 minutes. A Codex account at 80% or more of a limit is checked every minute, because Codex has no status line to tell its sessions how close they are. With usage on, the toolbar button shows the fullest limit window of all your accounts, like "61%", in amber at 75% and red at 90%. To stop, open the ⋯ menu next to Usage and choose **Turn Usage Off**. **Show usage** in Settings ▸ Notifications & Usage is the same switch.

## Read the usage rows

Click **Usage** in the toolbar to see the rows. Each account has a row, like "Claude · Personal", with one bar per limit window:

| Bar | Example | Meaning |
|---|---|---|
| 5h | `42% (2h10m)` | 42% of the 5-hour window is used. It resets in 2 hours 10 minutes. |
| Week | `61% (3d)` | 61% of the weekly limit is used. It resets in 3 days. |

- Bars turn amber at 75% and red at 90%.
- Point at a row to see the plan and the limits of each model.
- Grey bars with "as of 12:56" show old numbers. This happens after 11 minutes without a fresh reading, or when the last check could not get new numbers. After an hour with no update, the row says "Usage unavailable — no update for over an hour".
- A plan without a 5-hour window shows only Week.
- Click the refresh button next to Usage, or choose **Refresh Now** in the ⋯ menu, to check now. Each account is checked at most once every 30 seconds, so a second click within 30 seconds does nothing.

## Where the numbers come from

Corc asks the Claude and Codex CLIs themselves, in an empty folder of its own. It sends no prompt and reads no passwords or keys. These CLI features are not official interfaces, so the numbers can stop working after a CLI update.

## Usage notifications

In the ⋯ menu, turn on **Notify at 75% and 90%**. You then get a notification when an account crosses 75% or 90% of a window, even while Corc is in front. macOS asks for permission the first time. The same switch is in Settings ▸ Notifications & Usage, where it is disabled while usage is off. See [Notifications](notifications.md).

## Launch advice

While usage is on, the New Session popover and the Agents… sheet use the readings:

- The account picker shows the room left, like "Personal · 58% left", or "at limit", "usage stale" or "usage unknown".
- A line under the fields can confirm your pick, like "Suggested: Personal (58% left)". It can also say the other provider has more room, or that a model's own limit is at 90% or more.
- A red line warns when the selected account is at its limit. Launch stays available, and the CLI reports the limit itself.

In New Session, advice can pick the account only the first time you open it on Agent, and when you change the provider. After that the popover keeps what you last picked. Advice never changes the provider, the model or the account you picked. It never moves you between Personal and Work.

## When a provider is not ready

When the provider in New Session or the Agents… sheet is not ready, for example signed out, the form shows one question with the fix, like **Sign In to Claude…**. This question is not usage advice. It comes from each account's state, as Settings ▸ Agents shows it. See [Agents and Accounts](agents-and-accounts.md).

- It offers **Use Codex** only when Corc knows Codex is ready. With usage off, Codex reads ready only after the sign-in check says it is signed in.
- With usage on, it hides **Use Codex** while every Codex account is at its usage limit. With usage off, Corc does not know the limit, so the button shows.
- It never changes the provider, the model or the account by itself.

Busy is not the same as not ready. A provider whose accounts are busy is still ready, so it gets no question. Usage advice says "Codex has more room" instead, while usage is on, when every account of your provider has used 75% or more of a limit, and a Codex account on the same side, Personal or Work, has not.

## Usage limits in a running session

When a running agent hits its limit, its session shows a banner, with usage on or off. With usage off, the banner offers **Turn On Usage**: a handoff needs usage to find another account with room. Usage never turns on by itself. See [Usage Limits](usage-limits.md).

## Usage and playbooks

Scheduled playbook runs need usage on. While usage is off, every scheduled run skips.

- Just before a scheduled run, Corc checks usage again.
- It skips the run when the account has used 50% of its 5-hour window, 80% of its weekly limit, or 80% of the model's own limit.
- It stops a scheduled run when the account reaches 80% of its 5-hour window.
- Run Now ignores these limits. It shows the account's usage first.

See [Playbooks](playbooks.md).
