# Terminal Tips

Each session is a full terminal. These tips cover what works differently from Terminal.app.

## The Option key

By default, Option acts as Meta: Option plus a letter sends Esc, then the letter. Claude Code needs this for keys like Option-P and Option-T. Settings ▸ Terminal ▸ Option key can make new sessions start with Compose Characters instead.

- Press ⌥⌘O to switch the focused session to typing accented characters. Then Option-E followed by E types é. Press ⌥⌘O again to switch back.
- The switch applies to that one session. While its Option key types accented characters, its header shows **⌥ Compose**. In a narrow session it shrinks to ⌥ alone, and a very narrow session has no room for it.
- A new or relaunched session starts with the Settings ▸ Terminal choice: Meta unless you changed it. Changing the setting never changes a running session.

These keys work in both modes:

| Keys | Action |
|---|---|
| ⌥← / ⌥→ | Move one word back or forward. |
| ⌥⌫ | Delete the word before the cursor. |
| ⌥↩ | Send Esc, then Return. Claude Code reads this as a new line in its prompt. |

## Select, copy and paste

- Drag to select. Double-click selects a word, and triple-click selects a line.
- When a full-screen program such as an agent takes over the mouse, hold Shift while you drag to select.
- ⌘C copies and ⌘V pastes in the focused session. There is no right-click menu.

## What the terminal does not do

- Links in the output do not open when you click them, even with Command held. Copy them instead.
- ⌘F finds text in the open editor file, not in terminal output.
- Programs cannot set the clipboard or the window title from inside the terminal.
- There is no font zoom key. Set the size in Settings ▸ Terminal.

## Font and colors

- By default, Corc uses the first Nerd Font it finds, such as MesloLGS, JetBrains Mono, Hack or FiraCode Nerd Font Mono. Without one, it uses the system monospaced font. Settings ▸ Terminal can pick another monospaced font and a size from 9 to 24 points.
- The theme sets the terminal colors (Settings ▸ General ▸ Appearance). With Corc (default), terminals use Corc's dark colors in macOS dark mode and its light colors in light mode. With System, text is grey on black in dark mode and near-black on white in light mode. Coral Dark, Aurora Dark and Harbor Light give terminals their own colors.
- When you switch themes, running terminals change colors at once. Claude sessions switch their own colors too. A running Codex session keeps the colors it started with until you relaunch it.
- In Harbor Light, and in Corc (default) and System in light mode, "white" text is dark grey so it stays readable. The 256-color palette is different: its whites and light greys stay light, close to the background, so text in those colors is faint. A program that draws black text on a colored background, like tmux's default status bar, can be hard to read there. Pick other colors in that program.
- Each session keeps its last 10,000 lines of scrollback. Settings ▸ Terminal sets from 1,000 to 50,000. A larger number reaches running sessions at once; a smaller one reaches only new sessions.

## Your environment

Corc reads your login environment, such as PATH and other exported variables, when it starts. Sessions, agents, git and the Command field's program lookup use it. After you change PATH in `~/.zprofile` or `~/.zshrc`, restart Corc. If your login shell fails or takes more than 10 seconds, Corc uses its own basic environment instead, and Settings ▸ Agents says why. If the shell was only slow, Corc tries once more in the background, for up to a minute. When that works, sessions, agents and git that start after it get your full environment. Sessions already open keep the basic one. See [Troubleshooting](troubleshooting.md).

Programs in a session see `TERM=xterm-256color` and `COLORTERM=truecolor`. They also see `COLORFGBG`, which says whether the terminal is light or dark when the session starts. It does not change when you switch themes; a session started after the switch gets the new value.

The size of a session reaches the program when you stop resizing, so full-screen programs redraw once per resize. A font or size change in Settings counts as one resize for every session. No other setting resizes a session.
