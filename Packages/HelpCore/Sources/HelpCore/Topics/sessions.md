# Sessions

A session is one terminal in the Sessions grid. It runs a **shell** (one program, like `zsh`) or an **agent** (Claude or Codex).

## Launch a shell

1. Click **New Session** in the toolbar, or choose Sessions ▸ New Session… (⌘T).
2. Choose **Shell**.
3. Type one program name in the **Command** field. It starts with the default shell program from Settings ▸ General, `zsh` unless you change it.
4. Click **Launch**, or press Return.

The shell starts in the project folder. The field takes a single program name found on your PATH. It takes no arguments and no path: with an empty field, `npm run dev` or `/bin/zsh`, Launch is greyed out and a note under the field says why. To run a command with arguments, launch `zsh` and type the command there.

In a project with no sessions, click **New Shell** in the empty pane. It starts a shell at once, with no popover: the default shell program from Settings ▸ General.

## Launch an agent

1. Click **New Session**, then choose **Agent**. In a project with no sessions, you can also click **New Agent** in the empty pane. It opens New Session on Agent.
2. Pick the provider (**Claude** or **Codex**), the account and the model.
3. Pick where it works: **Your folder** or **Own copy**.
4. Click **Launch**, or press Return.

If Corc knows the provider in the popover is not ready, for example it is signed out, the popover stays on it and shows one question. Its first button is the fix, like **Sign In to Claude…**, which runs Claude's own sign-in in a new session. When the other provider is ready, a second button, **Use Codex** (or **Use Claude**), starts this session on it instead. While the question shows, **Launch** is off. Corc never switches on its own. See [Agents and Accounts](agents-and-accounts.md).

If an agent that Corc launched is still running in the folder and you pick Your folder, Corc asks first: **Use Own Copy**, **Launch in Your Folder Anyway** or **Cancel**. Two agents in one folder can overwrite each other's changes.

**New Session** starts on the defaults from Settings ▸ General and Settings ▸ Agents. A field you have not changed follows its default when you change it in Settings. A field you changed keeps what you picked, in every project, until you quit. A model you typed also keeps its provider. Where the agent works and an Own copy's name start over in each project. "Creating copy…" and any launch problem show above the grid after the popover closes.

More in [Agents and Accounts](agents-and-accounts.md) and [Own Copies and Worktrees](own-copies-and-worktrees.md).

## Type in a new session

A session you start takes your typing at once, so you can type its first command. This is true for **Launch**, **New Shell**, a sign-in session and **Relaunch**.

A session can take a few seconds to start, for example while the bar says "Starting shell…" or "Creating copy…". If you click or type somewhere else in that time, open a menu, or switch to another app, your typing stays where you put it. Click the new session when you want to type in it.

## The grid

- **Grid** shows every session. **Single** shows only the focused one. Switch with the two buttons in the toolbar, or with Sessions ▸ Show as Grid and Show Focused Session Only.
- The grid grows with you: two sessions side by side, then 2 × 2, 3 × 2 and 3 × 3. More sessions add rows and columns. The grid scrolls when the pane is too short.
- There is no limit on sessions, but only the first nine have number keys.
- Click a session, or press ⌘1–⌘9, to focus it. The focused session has an accent-colored border and gets your typing.
- Press ⇧⌘↩ to maximize the focused session. Press it again to restore.

## The session header

| Part | What it shows |
|---|---|
| Status dot | The status color. See the next section. |
| Label | The shell command, or provider·account·model for an agent, like `claude·personal·opus`. A second agent of the same kind in the project is `claude·personal·opus 2`. A relaunched agent keeps its number while that number is still free. A sign-in session reads like `sign in · claude·personal`. |
| `⎇ cos/…` | The branch of an agent's Own copy. Click it for Show Changes, Reveal in Finder and Copy Path. |
| Time | Time since launch, like `42s`, `12m` or `1h 05m`. It keeps counting after the session exits. A narrow session hides it rather than cut it short. |
| Context chip | For an agent, how full its context window is, like `42%`. See [Context and Rotation](context-and-rotation.md). |
| `↻ 2` | A fresh session took over from this agent twice. |
| `✉ 1` | A message from another agent waits for this session. See [Agent Messages](agent-messages.md). |
| Status word | Working, Waiting, Idle or Exited. |
| `⌥ Compose` | The session's Option key types accented characters. Press ⌥⌘O to switch. See [Terminal Tips](terminal-tips.md). |
| Relaunch | Shows after the session exits. In a narrow cell it is an arrow icon. |
| Maximize and close | Always on the focused session. On the others, they show when the pointer is over the session. |
| ⋯ | An agent's session menu: Rotate Now, Rotate To…, Show Handoff, History and Don't Rotate This Session. It shows with maximize and close. Control-click the header for the same menu. |

## Status colors

| Status | Color with System | Meaning |
|---|---|---|
| Working | Green | The session printed output in the last 5 seconds. |
| Waiting | Orange | An agent printed nothing for 5 seconds. It may be waiting for you. |
| Idle | Grey | A shell printed nothing for 5 seconds. Shells never show Waiting. |
| Exited | Grey | The program ended. The word shows the exit code or signal. |

Corc (default) is the default theme. In it, Working is olive, and Waiting is orange-brown in dark mode or brown in light mode. Other themes use their own colors. Working is blue in Coral Dark, mint in Aurora Dark and green in Harbor Light. Waiting is amber, or brown in Harbor Light.

> Waiting is a guess, not proof. It only means 5 seconds without output. An agent in a long, silent step also shows Waiting.

Typing is not output. A waiting agent that only shows what you type stays Waiting. It reads Working when it starts to work: after you press Return, or after you answer its prompt with a single key, such as 1.

## Relaunch

When a session exits, click **Relaunch** in its header (an arrow icon in a narrow cell).

- A shell runs the same command again, in the same folder.
- An agent starts a new process that resumes the same conversation. It keeps the provider, account and model it launched with. An agent in an Own copy resumes inside that copy.
- The relaunched session takes focus and your typing, as a new session does.

If Corc cannot resume, a red banner says why. For example, the conversation is already open somewhere else, or its Own copy was removed.

### When the agent's account is not ready

If Corc knows the agent's account is not ready, for example it is signed out, **Relaunch** does not resume. It asks first, in a popover on the Relaunch button. It is the same question New Session asks:

- The first button is the fix, like **Sign In to Claude…**. It runs Claude's own sign-in for that account in a new session. When you finish, click **Relaunch** again.
- **Use Codex** (or **Use Claude**) shows when the other provider is ready. Codex cannot resume a Claude conversation, so it starts a new Codex session: in the same folder, or in a new Own copy if the agent ran in one. If another agent is open in that folder, Corc asks first, as New Session does. The new session takes focus. The exited session stays, and its **Relaunch** still resumes its conversation later. If no Codex account on the same side (Personal or Work) is ready, the line under the question names the one it uses, like "with Codex Personal".
- Click outside the popover, or press Esc, to close it. Nothing starts.

Corc checks the agent's own account, because a conversation resumes only on the account it started on. When this Mac has more than one account of the provider, or the agent's account folder is missing, the question names the account, like "Claude Work is signed out." If Corc cannot tell, **Relaunch** resumes at once. See [Agents and Accounts](agents-and-accounts.md).

If Corc learns that the account is ready while the popover shows, the popover stays and says so, like "Claude is ready now." If Corc can no longer tell, the popover says "Corc can't tell if Claude is ready now." In both cases, press Return or click **Relaunch** to resume, or press Esc to close it. **Relaunch** checks the account first: if the account is not ready again, the question comes back instead. The popover's **Relaunch** is greyed out while the session's own **Relaunch** is, for example while the project folder is missing. The popover never closes on its own, so your typing never goes to a session by surprise.

If the agent ran in an Own copy that is gone, **Relaunch** asks nothing: a red banner says why it cannot resume. The popover's **Relaunch** does the same, and the popover closes.

## Close a session

Click the close button (×) in the session header. The session's programs end at once, with no confirmation. A closed agent stays in the saved list, so you can relaunch it later from **Agents** ▸ **Sessions** ▸ **Previous sessions**.

When you close the focused session, the next session gets the focus border. If you were typing in a file, or in a field such as Find, your typing stays there. Otherwise the next session gets your typing.

## When sessions end

- **Switching projects:** sessions keep running.
- **Closing the window:** sessions keep running. Choose Window ▸ Corc the Cyborg to bring the window back.
- **Quitting (⌘Q):** every session ends. Corc asks about unsaved files only, not about running sessions.

Shells are not saved. Agents can be resumed later from **Agents** ▸ **Sessions** ▸ **Previous sessions** ▸ **Relaunch**. A relaunched agent comes back in its own project's grid, without focus. If that is another project, switch to it to see the agent.

## Banners

Problems show in a banner above the grid, like "Launch failed: …" or "Relaunch failed: …". Click × to dismiss one.

An agent can also show a banner inside its own session: for a rotation, a usage limit, paused automation, or messages on hold. One shows at a time, in this order: input locked during a handoff, a usage limit, paused automation, a rotation, then messages. See [Context and Rotation](context-and-rotation.md) and [Usage Limits](usage-limits.md).
