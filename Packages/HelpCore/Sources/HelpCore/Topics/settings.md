# Settings

Choose Corc the Cyborg ▸ Settings… (⌘,) to open Settings. It has eight tabs.

| Tab | What it covers |
|---|---|
| General | The theme, the default launch kind and shell program, plus Show Corc in the menu bar, Import from VS Code…, Clear Recent Projects…, Reset Settings… and Show Data Folder. |
| Agents | The preferred provider and the default models, and the CLIs and accounts found on this Mac, with each account's state. |
| Automation | Context and rotation, messages between agents, what happens at a usage limit, and which CLI versions Corc types into. |
| Terminal | The terminal font and size, scrollback, and what the Option key does. |
| Editor | The editor theme, font, indentation, wrapping, line numbers and auto save. |
| Files | Extra file and folder names to hide from the tree and project content search. |
| Notifications & Usage | Notify when an agent is waiting, the macOS permission status, Show usage and the 75% and 90% alerts. |
| Corc | Whether Corc shows, its size and animation, floating, asks in its bubble, and sounds. |

## Theme

Settings ▸ General ▸ Appearance ▸ Theme sets how Corc looks: **Corc (default)**, **System**, **Coral Dark**, **Aurora Dark** or **Harbor Light**. A change applies at once to every window, every terminal and the editor.

- Corc (default) uses Corc's own colors, in a light set and a dark set. It follows macOS light or dark mode. In light mode, terminals turn light too.
- System follows macOS light or dark mode and your accent color. In light mode, terminals turn light too.
- Coral Dark, Aurora Dark and Harbor Light look the same whatever macOS uses. Their colors come from UseAI.
- Settings ▸ Editor ▸ Theme: **Automatic** follows the app theme. **Light** or **Dark** shows the editor in macOS light or dark colors, in any theme.
- Claude sessions that Corc starts follow the terminal colors and switch with the theme. A running Codex session keeps its colors until you relaunch it. See [Terminal Tips](terminal-tips.md).
- **Reset Settings…** puts the theme back to Corc (default).

## Menu bar icon

Settings ▸ General ▸ **Show Corc in the menu bar** is on by default. It puts a small Corc icon in the macOS menu bar. The icon fills in while an agent is waiting on you. Its menu lists those agents (a click brings that session forward), then **Show Corc** or **Hide Corc**, **Open Corc**, **Settings…** and **Quit Corc**. A shell is never listed. Turn the switch off to remove the icon.

## Import from VS Code

Settings ▸ General ▸ **Import from VS Code…** shows what your VS Code `settings.json` would change, then **Import** applies it. It reads only the editor font, font size, tab size, insert spaces, detect indentation, wrap lines and line numbers, and the terminal font size and font. For the editor font, a list like `"Menlo, Monaco, monospace"` imports its first name, Menlo, and a font that is not installed on this Mac is left out. The terminal font does not take lists. Everything else is left out, and the sheet only counts it. If VS Code is not found, **Choose File…** takes an Insiders or Cursor file.

## Launch defaults

Settings ▸ General sets the default launch kind (Shell or Agent) and the default shell program. Settings ▸ Agents sets the preferred provider and the default Claude and Codex models.

- The Agents… sheet starts on these defaults when it opens. New Session starts on them too. A field you changed in New Session keeps your pick; the others follow a changed default.
- When the provider in New Session or the Agents… sheet is not ready, the form offers its fix, like **Sign In to Claude…**, and **Use Codex** (or **Use Claude**) when the other provider is ready. Checking **Make Codex my default** there changes **Preferred provider** here. The forms never switch on their own. See [Agents and Accounts](agents-and-accounts.md).
- Relaunch keeps the model a session started with.
- The default Claude model is opus, the latest Opus model. You can pick haiku, sonnet, opus, or Custom for any other name.
- The default Codex model is `gpt-6-sol`. The picker lists the models in Codex's own list for your Codex account (Personal, if you have both), from `models_cache.json` in its folder. It leaves out models Codex hides and names that are not full model names. If Corc can't read that list, it offers `gpt-6-sol`, `gpt-6-astra` and `gpt-6-luna`. Pick Custom for any other name. A saved name that is not in the list shows as Custom.
- In Custom, a short Codex name like `sol` shows a warning: Codex usually needs a full model name, like `gpt-6-sol`. The name is saved anyway.
- In Custom, a Codex name that is not in Codex's own model list shows a quiet note: "Not in Codex's model list". Models that Codex hides count as in the list. The name is saved anyway. Without Codex's list, no note shows.
- The default shell program is one program name. A name with a space or a "/", like `/bin/zsh`, is refused in red. A name that is not on your PATH gets an orange warning.
- Text fields save when you press Return or leave the field.

## Automation

Settings ▸ Automation sets what Corc does for the agents it launched. Each default below may change.

| Setting | Default | What it does |
|---|---|---|
| Rotation | Ask first | Automatic, Ask first or Off. See [Context and Rotation](context-and-rotation.md). |
| Show rotation pending at | 70% | When the rotation banner shows. 50% to 85%. |
| Rotate anyway at | 90% | When **Not Now** stops holding. On **Automatic**, Corc also stops a background process there. At least 5 points above the pending mark, up to 95%. |
| Also rotate past | No cap | A token count that also makes a rotation pending. Empty is no cap. 50,000 to 1,000,000. |
| Notice before an automatic rotation | 2 min | The least time between the banner and an automatic rotation. 0 to 30 minutes. |
| With no context reading, rotate after | 40 turns | For a session with no percent. |
| or after Working time of | 2 h | For a session with no percent. |
| Use Claude's status line for the context meter | On | Where Claude's percent comes from. |
| Messages between agents | On | The `commandos` tool and message delivery. See [Agent Messages](agent-messages.md). |
| When a session hits its limit | Wait and resume | Wait and resume, Keep working or Ask me. Keep working needs Rotation set to Automatic. See [Usage Limits](usage-limits.md). |
| Offer a handoff at | 90% of the 5-hour window | When a session near its limit offers **Hand Off**. 50% to 95%, in steps of 5. |
| Hand off automatically near the limit | Off | Moves the session at its next pause instead of offering. |
| Handoffs per agent per day, at most | 2 | Where Keep working and automatic handoffs stop. 0 to 10. |

- Rotation changes apply to running sessions at once. **Use Claude's status line for the context meter** applies to sessions launched after the change.
- **Messages between agents** off stops delivery at once. The tool leaves sessions launched after that.
- **Also rotate past** saves when you press Return or leave the field. A value out of range is refused in red, and the saved one stays.
- **Offer a handoff at**, **Hand off automatically near the limit** and **Handoffs per agent per day, at most** apply to running sessions at once. See [Usage Limits](usage-limits.md).
- **Versions** shows which CLI versions Corc types into. Claude shows "Every version": Corc checks each pane as it works and holds a pane it can't read, with the reason. Codex shows "Off" until you turn on **Type into Codex sessions**.
- **Type into Codex sessions** is off by default. When on, Corc types messages and handoffs into Codex sessions and holds any pane it can't read, with the reason. Turning it off stops Corc's typing into every Codex session at its next check, and Corc's next launches leave the tools out. A Codex session that is already running needs a Relaunch before Corc can type into it.
- If you can't reach this setting, you can turn it off from Terminal. Quit Corc, run `defaults write dev.commandos.app commandos.settings.automation.typeIntoCodexSessions -bool false`, and open Corc again.
- **Codex File** shows only once Codex typing is on, or while Corc's file, or a file it set aside, is still in a Codex folder. Corc writes one file there, `corc-message-tools.config.toml`, so that Codex sessions keep Corc's message tools and `/recap` and conversation titles work. Corc writes it the first time a Codex session opens with the tools, and never over a file that is already there. With Codex typing off, Corc writes nothing there.
- In those sessions, Codex saves your `/model` and notice choices and the folders you trust in this file, not in your `config.toml`. A plain `codex` doesn't read it, so a folder you trust in Corc can ask again there.
- **Remove Corc's Codex File** deletes it. It won't delete a file that holds lines Corc did not write. It shows them, so you can move or delete them first. A session already running can still save a choice there; that makes a new file, and Corc leaves that one alone. If Corc can't tell which file holds your lines, it keeps both and says where.
- After you remove the file, or delete it yourself, Corc doesn't write it again. Codex sessions still get the message tools, but `/recap` and conversation titles fail in them. **Add the File Again** brings the file back.

## Terminal

Settings ▸ Terminal sets how sessions draw and what they keep.

- **Font**: **Automatic** (the default) uses the first Nerd Font installed on your Mac, so prompt icons show. Without one, it uses the system monospaced font. You can also pick any monospaced font on your Mac.
- **Size** goes from 9 to 24 points. The default is 13.
- A font or size change applies to every session at once. Each session redraws once at its new size, as after a window resize. Running agents redraw too.
- With a large font and many sessions, the Sessions grid scrolls rather than make a session too small to use.
- **Scrollback** is how many lines a session keeps above the screen: 1,000 to 50,000. The default is 10,000. More lines apply to running sessions at once. Fewer lines apply only to new sessions; a running session keeps the lines it has.
- **Option key**: **Meta** (the default) or **Compose Characters**. It applies to new and relaunched sessions. See [Terminal Tips](terminal-tips.md).
- No other setting, and no theme change, resizes a session.

## Editor

Settings ▸ Editor sets the editor's text. Its Theme row is under Theme above.

- **Font** is Automatic (the system monospaced font) or an installed family. A font that is not installed draws as Automatic.
- **Font size** goes from 9 to 24 points. The default is 13. The line numbers grow and shrink with it.
- **Wrap long lines** is on by default. Turn it off to keep each line on one line; the editor then scrolls sideways.
- **Show line numbers** is on by default.
- **Tab size** is 4 by default. **Insert spaces** is on by default: Tab and a new indent use spaces. Turn it off to use a tab character.
- **Detect indentation** is on by default. A file that already shows spaces or tabs keeps them, and the width it uses. A new or empty file uses Tab size and Insert spaces. Corc looks at the file when it opens.
- **Auto save** is off by default. When on, Corc saves a second after typing stops. A changed, missing or read-only file stays unsaved until you use ⌘S to choose what to do; auto save does not open a question.
- Tab, Shift-Tab and Return follow these. Tab indents every line of a selection that spans lines. Return keeps the indentation of the line above.
- Changes apply to open files at once. Unsaved changes, the cursor and undo are kept.

## Files

Settings ▸ Files adds exact names to the six built-in names Corc hides from the file tree and project content search. Add a file or folder name, then use Remove to show it again. Gitignored entries are different: they stay visible but dimmed in the tree, while content search skips them.

## Corc

Settings ▸ Corc sets the small toad cyborg in the corner of the main window. Its seven settings, their defaults and what each does are in [Corc the Cyborg](corc.md). A change applies at once. **Reset Settings…** puts them back.

## Found at launch

Settings ▸ Agents shows the CLIs and accounts Corc found when it started. Restart Corc after you install a CLI or add an account.

If your login shell failed or was too slow when Corc started, a **Login Shell** note there says why. While Corc tries a slow shell once more, the note says so. The note goes away when that try works. See [Troubleshooting](troubleshooting.md).

## Notifications and usage

- **Notify when an agent is waiting** is on by default. While it is on and macOS shows Corc banners, agents that Corc launches turn off Claude Code's own banners, so you get one banner. See [Notifications](notifications.md).
- The tab shows whether macOS allows Corc notifications, with **Open System Settings**.
- **Show usage** and the 75% and 90% alerts are the same switches as in the toolbar's Usage popover. The alerts switch is disabled while usage is off.

## Reset and clear

- **Reset Settings…** puts every tab back to its defaults. In Settings ▸ Automation, that also removes the versions you allowed. It keeps recent projects, the usage switches, saved agent sessions and Own copies.
- **Clear Recent Projects…** removes projects from the project menu. It keeps the open project and projects with running sessions, and it changes nothing on disk.
- **Show Data Folder** shows Corc's data folder in Finder, like Help ▸ Show Data Folder.

While Settings or Help is in front, Save, Save As, Quick Open, Find, Go to Line and the Sessions keys are unavailable. Click the main window first.
