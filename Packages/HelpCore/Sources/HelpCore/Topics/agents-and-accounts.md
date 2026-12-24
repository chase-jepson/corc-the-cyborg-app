# Agents and Accounts

An agent is Claude Code or Codex running in a session. Corc starts it with the account and model you pick, in the folder you pick.

## Where Corc finds the CLIs

Corc looks in fixed places when it starts. It does not search your PATH.

| CLI | Looked for in |
|---|---|
| Claude | `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`, then each Node version under `~/.nvm/versions/node`, newest first |
| Codex | `/opt/homebrew/bin`, `/usr/local/bin`, then each Node version under `~/.nvm/versions/node`, newest first |

A CLI installed anywhere else, for example with Volta or asdf, reads as not installed.

## Accounts

An account is a CLI config folder. Corc offers an account only when its folder exists:

| Provider | Personal | Work |
|---|---|---|
| Claude | `~/.claude` | `~/.claude-work` |
| Codex | `~/.codex` | `~/.codex-work` |

Set up an account folder with the CLI itself. Corc never writes to these folders itself. The CLIs it runs keep their own files there, as they do in Terminal.

Settings ▸ Agents ▸ **Accounts on This Mac** shows each account's folder and its state:

| State | Meaning |
|---|---|
| signed in | The sign-in check says the CLI is signed in to a plan, or usage read the account's plan. |
| signed out | The sign-in check says no one is signed in. |
| not signed in to a plan | The CLI is signed in with an API key only, or usage says it is not signed in to a plan. |
| not installed | The provider's CLI was not found when Corc started. |
| no account folder | The account's folder was not found when Corc started. |
| unknown | Corc cannot tell, for example when the check could not finish. With usage off, it reads "unknown — usage is off". |

Corc checks each account's sign-in at these times, with usage on or off:

- when Corc starts
- after your Mac wakes, once you unlock it
- when you open Settings ▸ Agents, or bring Settings back to the front on that tab
- when a sign-in session ends
- when New Session or the Agents… sheet opens with a question about a provider that is not ready, and when you choose **Refresh Now** for usage
- just before a scheduled playbook run
- when usage reads an account's plan after the check said it was signed out or not signed in to a plan

The check runs `claude auth status` or `codex login status`. It calls no model and costs nothing. When the check and usage disagree, the more recent answer counts. An answer the check cannot read counts as unknown, never as signed out.

- The check skips a Claude account folder that Claude has never used, because Claude would set the folder up.
- For Codex, the check depends on where Codex keeps the sign-in. Codex's `cli_auth_credentials_store` setting in `config.toml` says where. By default, Codex keeps the sign-in in a file, `auth.json`, in the account folder. Then the check runs whether or not that file is there. After `codex logout`, the account reads signed out. The check also tells Codex to read only that file, so it never opens the system keyring. In a rare setup that keeps the sign-in in the keyring where Corc cannot see the setting, the account can read signed out.
- If that setting is `keyring`, `auto` or `ephemeral`, the Codex check does not run, and the account reads unknown. A check could open the system keyring and show a Keychain dialog. The check also does not run, and the account reads unknown, when Corc cannot read the setting for sure. That happens when a file in `/etc/codex` names the setting or cannot be read. It also happens whenever an admin-managed Codex profile (MDM) is on this Mac, whatever that profile sets. With usage on, usage can still show the account signed in.

> Corc finds CLIs and accounts when it starts. Restart Corc after you install a CLI or add an account.

## Claude's fullscreen view

Corc opens every Claude session it starts (new, relaunched and rotated) in Claude's fullscreen view. This overrides `CLAUDE_CODE_NO_FLICKER` and `CLAUDE_CODE_DISABLE_ALTERNATE_SCREEN` in your login environment and in your Claude settings files. Claude's screen reader mode still switches a session to the classic view. Codex sessions and shells are not changed.

## API keys

Agents that Corc launches get your login environment, as in Terminal, API key variables included. If `ANTHROPIC_API_KEY` or `OPENAI_API_KEY` is set there, the agent's CLI may use it and bill API credit instead of your plan.

Usage checks, the sign-in check and sign-in sessions drop these variables: `ANTHROPIC_API_KEY`, `ANTHROPIC_AUTH_TOKEN`, `ANTHROPIC_BASE_URL`, `OPENAI_API_KEY`, `OPENAI_BASE_URL`, `CODEX_API_KEY` and `CODEX_ACCESS_TOKEN`.

A key you saved with the CLI itself is not a variable. For example, after `codex login --with-api-key`, the sign-in check shows that Codex account as "not signed in to a plan".

## Models

The **Model** field is free text. It starts with the default model from Settings ▸ Agents: `opus` for Claude and `gpt-6-sol` for Codex, unless you change them. `opus` is the latest Opus model. It goes back to that provider's default when you change the provider.

- Codex usually needs a full model name, like `gpt-6-sol`. A short name like `sol` can fail inside the Codex session with a "not supported" error.
- In Settings ▸ Agents, a Custom Codex model that is not in Codex's own model list shows a quiet note under the field: "Not in Codex's model list". Corc saves it anyway. Models that Codex hides from its own model menu count as in the list.
- An empty model name fails with "Launch failed: Enter a model name."
- Relaunch keeps the model a session launched with.

## Codex's update check

Codex sessions that Corc starts, relaunches or starts in an Own copy skip Codex's update check. So Codex's update dialog does not show there, and it cannot take the first keys you type. To update Codex, update it the way you installed it, for example `brew upgrade --cask codex` in a shell session. Codex that you start yourself, in a shell session or in Terminal, still checks for updates.

When a newer Codex is out, Settings ▸ Agents ▸ **Command-Line Tools** shows a quiet line under **codex**, like "Codex 0.160.0 is available. Update from a shell: brew upgrade --cask codex." Corc never updates Codex itself.

- The command matches how you installed Codex: `brew upgrade --cask codex` for Homebrew and `npm install -g @openai/codex` for npm. For any other install, the line says "Update it the way you installed it."
- Corc reads Codex's version from the files that came with Codex. If it cannot read them, no line shows. After you update, the line goes away the next time you open Settings ▸ Agents.
- If you chose **Skip until next version** in Codex's own update dialog, the line does not show for that version. It shows again when a newer version is out.
- Corc learns of a newer Codex in two ways, with usage on or off. The first is Codex's own update file, `version.json` in each Codex account folder. It can be days old, because Codex refreshes it only when Codex checks for updates itself.
- The second is Corc's own check, at most once a day, when you open Settings ▸ Agents. It asks the place Codex itself asks: Homebrew for a Homebrew install, npm for an npm install, and GitHub's latest Codex release for any other. It is one request that sends no account details. For a Homebrew install, once Homebrew has answered, the line never names a newer version than Homebrew has. If it fails, Corc uses what it already knows and asks again the next day.

## Permissions

Corc never turns off an agent's permission prompts. The agent asks for approval in its own session, as it does in Terminal.

## When Launch is greyed out

- The provider is not ready, so the form shows a question, like "Claude is signed out." Launch stays off while the question shows. Click its first button, click **Use Codex**, or pick the other provider. See the next section.
- The provider's CLI or account folder was not found. The question says so, like "Claude isn't installed.", and offers **Install Claude…** or **Set Up Claude…**. Install the CLI in one of the places above, or set up the account folder, then restart Corc.
- An Own copy is being made. "Creating copy…" or "Waiting for another copy to finish…" shows above the grid. Wait while git makes the copy.
- The project's folder is missing. A form that was already open says so, like "The folder of app is missing, so no session can start here." Here app is the project's name. See [Projects](projects.md).

## When your provider isn't ready

Settings ▸ Agents ▸ **Preferred provider** is the provider that New Session and the Agents… sheet start on. When Corc knows the provider in the form is not ready, the form stays on it and shows one question, like "Claude is signed out." **Relaunch** asks the same question about an exited agent's own account, and names that account when this Mac has more than one of the provider, like "Claude Work is signed out." The question is the same for your preferred provider and for a provider you picked yourself. Corc never switches on its own. While the question shows, **Launch** (**Launch Agent** in the Agents… sheet) is off, and Return clicks the question's first button. To run the CLI anyway, choose **Shell** in New Session, launch it, and run `claude` or `codex` there. It uses your Personal account folder by default. Corc does not track that session as an agent.

Corc judges a provider by its best account. If any account of the provider is signed in, or Corc cannot tell, the form asks nothing.

| Why it is not ready | The first button |
|---|---|
| Signed out, or not signed in to a plan | **Sign In to Claude…** |
| Not installed | **Install Claude…** |
| No account folder | **Set Up Claude…** |

- **Sign In to Claude…** opens a new session that runs the provider's own sign-in command for the account in the form: `claude auth login` or `codex login`. The session's header reads like `sign in · claude·personal`. Finish there and in your browser. The CLI and your browser handle your password or token. Corc never stores it or passes it on. While that session runs, signing in to the same account again shows it instead of starting another.
- **Install Claude…** and **Set Up Claude…** open the provider's own setup page in your browser. Corc runs no installer. Install the CLI in one of the places above, or run it once and sign in, which sets up its account folder. Then restart Corc: it looks for CLIs and account folders when it starts.
- **Use Codex** (or **Use Claude**) shows only when the other provider is ready. It starts this one session on Codex, with Codex's default model. Then click **Launch** (**Launch Agent** in the Agents… sheet). The next New Session starts on your preferred provider again. If you type a model after **Use Codex**, New Session keeps Codex and that model, as for any model you type.
- To keep Codex, check **Make Codex my default** before you click **Use Codex**. Codex then becomes your preferred provider, as if you chose it in Settings ▸ Agents, and New Session starts on Codex from then on. The checkbox does not show when Codex already is your preferred provider.
- With usage on, **Use Codex** does not show while every Codex account is at its usage limit. With usage off, Corc does not know the limit, so the button shows.
- If Codex becomes ready while the question shows, **Use Codex** appears. If Codex stops being ready, **Use Codex** stays until you open the form again. A click then does not switch, and the form says why, like "Codex is signed out. This session stays on Claude."
- If Corc learns while the form is open that your provider is not ready, the form asks nothing new. The next time you open the form, it asks.
- When Corc cannot tell, for example with usage off and no answer from the sign-in check, it asks nothing.
- When the form opens with a question, Corc checks sign-in again. With usage on, it also refreshes usage, as **Refresh Now** does. If an answer shows the provider ready, or Corc can no longer tell, the question goes away.
- When a sign-in session ends, Corc checks that account again at once. It watches for that end for 15 minutes.

## When a sign-in is open in another project

One sign-in session runs for an account at a time. If you click **Sign In to Claude…** in New Session while that account's sign-in is open in another project, Corc asks, for example: "A Claude sign-in is already open in “app”."

- **Go to “app”** switches to that project and shows its sign-in session. It works even if you removed the project from Recents: the project opens again.
- **Start a New Sign-In Here** closes the other sign-in session first, then starts a new one in this project. Two sign-ins for one account never run at once. If the other session does not stop, no new one starts, and sign-ins for that account wait until its programs end.
- **Cancel** changes nothing.

The Agents… sheet shows an open sign-in session in the sheet, whichever project it runs in.

## The Agents… sheet

Click **Agents** (two people) in the toolbar, or choose Sessions ▸ Agents…. Press Esc to close the sheet.

- **Launch** tab: pick the provider, account and model, then click **Launch Agent**. When its provider is not ready, it asks as New Session does; a sign-in session shows in the sheet. If another agent is open in your folder, Corc asks first, as New Session does: **Use Own Copy**, **Launch in Your Folder Anyway** or **Cancel**. **Use Own Copy** here makes an unnamed copy and shows "Creating copy…" under **Launch Agent**. The agent's terminal appears in the sheet. The agent also joins this project's grid.
- **Sessions** tab: **Running this session** lists the agents started since Corc opened, until you stop or close them. **Stop** ends one. **Previous sessions** lists saved agents: this project's first, then the rest under **Other projects**. Each row shows the agent's name and its project folder; a row for an Own copy adds the copy's branch. **Relaunch** resumes an agent's conversation. A relaunched agent comes back in its own project's grid, without focus. If its old session is still in the grid, the relaunched one takes its place.

**Select** in the Sessions tab only marks a row. It does not focus that session.

## Relaunch and saved sessions

- In **Previous sessions**, Relaunch is greyed out for a row marked **Running**, which already runs in Corc, **Copy removed**, whose Own copy is gone, or **Folder not found**, whose project folder is gone.
- When Corc knows a saved agent's account is not ready, **Relaunch** asks first, as it does in the grid. See [Sessions](sessions.md). In the Agents… sheet, **Sign In to Claude…** shows the sign-in session in the **Launch** tab. **Use Codex** starts the new Codex session in the saved agent's project, in its folder or in a new Own copy. If another agent is open in that folder, Corc asks first, as New Session does. The new session joins that project's grid without focus.
- The popover's **Relaunch** checks the saved list again when you click it. If the agent has left **Previous sessions** since the popover opened, it says "Relaunch failed: This session is no longer in Previous sessions." at the bottom of the sheet, and the list updates.
- If Corc cannot save a new agent, a warning banner says "Launched, but not saved for relaunch." The agent runs, but you cannot relaunch it later. See [Where Corc Keeps Its Data](data-locations.md).
