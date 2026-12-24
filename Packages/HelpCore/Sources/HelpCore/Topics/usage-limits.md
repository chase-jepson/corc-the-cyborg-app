# Usage Limits

When an agent hits its plan's usage limit, Corc shows a banner on that session. It says what happened and when the session can go on. Corc never types into a Claude session at its limit.

Corc sees a limit only when the session reports one: Claude's own limit records, or Codex's records. This works with usage off. Claude's status line and, with usage on, the usage readings never start a limit. They only fill in which limit it is and when it resets. See [Usage and Launch Advice](usage-and-launch-advice.md).

## What the banner says

| Case | Banner |
|---|---|
| Claude hit a limit | "Claude 5-hour limit reached. Claude should continue on its own at 3:10 PM." |
| Claude's auto-continue is off or not offered | "Claude is waiting at its limit screen — choose in the pane." |
| Claude did not go on by 5 minutes after the reset | "Claude didn't continue on its own — check the pane and choose there." |
| Codex hit a limit | "Codex weekly limit reached. Resets Mon Oct 12, 9:00 AM." |
| The reset time is unknown | "Claude 5-hour limit reached. Resets: unknown." |

- The limit can be the 5-hour window, the weekly limit or a model's own limit, like Opus.
- A reset 12 hours or more away shows the day and date. A nearer one shows only the time.
- With two Claude accounts on this Mac, the banner names the account, like "Claude Work".
- After Claude goes on by itself, the banner says "Claude continued on its own at 3:10 PM."

## Who resumes the session

- **Claude** resumes on its own when the limit resets, if its own auto-continue setting is on. Corc does not read or change that setting. It types nothing into the pane and never asks you to press Return.
- A turn Claude starts without you at the limit, such as for a finished background task or a scheduled prompt, ends the wait only when it ends cleanly. If it fails on the limit, the same wait goes on.
- If Claude shows its limit screen, choose there. The screen can list paid options, so Corc never answers it.
- **Show Pane** focuses the session. It types nothing.
- **Codex**: Corc types nothing into a Codex pane at its limit with **Type into Codex sessions** off. The banner shows when the limit resets. Once Corc may type there, and has seen a real Codex limit screen, it types one line after the reset. If the session's goal hit the limit, it types `/goal resume` instead, so that goal keeps spending usage while you are away. A goal you paused yourself stays paused.
- If Corc did not type the line, the banner says why. You can type the line yourself in the pane. For a goal, type `/goal resume`. If Corc stops before sending Return, check the input box for text Corc may have left there before editing or sending. If Corc tries to send Return but cannot confirm a turn, check the pane and its input box before trying again. These messages name the line Corc tried, including `/goal resume` for a goal. Corc does not automatically retry that reset's line.

## Settings ▸ Automation ▸ Usage Limits

**When a session hits its limit** has three choices:

| Choice | What happens |
|---|---|
| Wait and resume (the default) | The banners above. The session waits for its reset. |
| Keep working | With Rotation set to Automatic, hands the session to another account with room, from a handoff Corc builds from the transcript. The banner says "Claude 5-hour limit reached — handing off to Codex (gpt-6-sol)." With Rotation set to Ask first or Off, use the Hand Off button or wait for the reset. With no account that can take the session, it waits, and the banner says why, like "No account can take this session now — Codex: can't take a session until Type into Codex sessions is on." |
| Ask me | The same banner, with **Do Nothing**. Claude's own setting still decides whether it goes on. |

- **Do Nothing** closes the banner. It comes back for a new limit, or when Claude did not go on after the reset.
- **Turn On Usage** shows on the banner while usage is off. It turns usage on, which a handoff needs to find an account with room.
- A Hand Off button, like **Hand Off to Codex Now**, shows when another account has room. This needs usage on. At its limit, Corc builds the handoff from the transcript. Before it, the agent writes its own at its next pause.
- A handoff to the other vendor that you start — **Hand Off to Codex Now**, **Rotate To…**, or a move back — asks first: "This sends this session's handoff — prompts, last replies and the change summary — to Codex, which runs under its own permission settings."
- An automatic handoff — **Keep working**, or **Hand off automatically near the limit** — does not ask. Turning that setting on is your consent.
- Codex takes a session only with **Type into Codex sessions** on. With one Claude and one Codex account and that setting off, no account can take a Claude session, so the session waits.
- At any limit, if other accounts are set up and every one is over its Hand Off bound, the banner and Corc say "No other account has room for a Hand Off now."
- If a handoff at the limit doesn't finish, the session waits for its reset. The banner says why, like "The handoff didn't finish: the fresh session didn't start (it exited)."
- A handoff that waits for the session's pause stops when its 10 minutes run out, or when the account is no longer near its limit. Only that handoff stops: a **Rotate Now** you clicked meanwhile still runs.
- Rotation **Off** or **Ask first**, or **Don't Rotate This Session**, keeps Keep working from moving the session. It waits, and the banner says why, like "Rotation is off in Settings ▸ Automation, so this session waits."
- **Handoffs per agent per day, at most** (2) counts the handoffs in the last 24 hours. At that number Keep working and automatic handoffs stop: "This session already moved 2 of 2 times today, so it waits." A Hand Off you click is not held by it.

## Near the limit

- **Offer a handoff at** (90% of the 5-hour window): when a session's account reaches it and another account has room, the session's banner says "Claude is near its 5-hour limit." with **Hand Off to Codex Now** and **Not Now**. The weekly limit and a model's own limit offer at 95%. This needs usage on.
- Each window offers once, so **Not Now** holds until that window resets.
- **Hand off automatically near the limit** (off): the session moves at its next pause instead, from a handoff the agent writes, after the rotation notice. With rotation **Off** or **Ask first**, or **Don't Rotate This Session**, the offer shows instead.
- With one Claude and one Codex account, nothing is offered until you turn on **Type into Codex sessions**.

## After a handoff

- The cell shows the session's new name. For a minute its banner says "Now on Codex · was claude·personal·opus 2 · reason: Claude 5-hour limit."
- Sessions that move to one account together get one notification, like "2 sessions moved to Codex", with each one's time and reason. A session that could not move says why.
- A session never moves back on its own. Its **History** offers **Rotate To Claude** once Claude has room again.

## Other turns that end with an error

- A full context has its own banner and **Start Fresh Session**. See [Context and Rotation](context-and-rotation.md).
- Another error shows "The last turn ended with an error — type in the pane to retry." It goes away after the next turn ends cleanly.

While a session is at its limit, messages from other agents wait. See [Agent Messages](agent-messages.md).

## Notifications

A limit sends a notification, even while Corc is in front:

- "Claude Personal: 5-hour limit reached". It names the session and the time it stopped. Most also say when the session should go on. At Claude's limit screen, it says to choose in the pane instead.
- "Claude Personal: continued", when Claude went on by itself.

See [Notifications](notifications.md).
