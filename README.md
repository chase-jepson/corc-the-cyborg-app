# Corc the Cyborg

Corc is a native macOS app that runs and supervises Claude Code and Codex CLI sessions. It puts the agents' terminals,
your files, git and usage in one project window.

![The Corc app icon](App/Resources/Assets.xcassets/AppIcon.appiconset/icon_128x128@2x.png)

Chase Jepson builds it for daily use on one Mac. This is a source release, not a supported product: there is no
notarized download, and the app changes when the two CLIs change.

Corc was called CommandOS. The Swift modules, the Xcode target and the settings keys still use that name.

## What it does

- A file tree and a code editor, with tabs, find, quick open and project search.
- Git: status, diff, stage, commit, push, branches, fetch, pull, history and stash.
- Live Claude and Codex terminals in a grid. Each agent can have its own git worktree.
- Session rotation: a session that is almost full hands its work to a fresh one. At first, this works with Claude only.
- Messages between agent sessions. At first, these work with Claude only.
- Usage readings and launch advice. Usage is off until you turn it on (see below).
- Playbooks: saved, scheduled audits of a project. Codex playbooks are off in the code.
- Themes, a Settings window and in-app Help.
- Corc, a small animated toad cyborg that shows what needs you.

Corc rotates a session and delivers a message by typing into the terminal. Typing into Codex is off by default, so both
work with Claude only until you turn on **Type into Codex sessions** in Settings ▸ Automation. A Codex session that is
already running must be relaunched after that.

## The usage check

Corc can show how much of your Claude and Codex plan limits you have used. This is off until you turn it on.

- **What it does:** about every 5 minutes, Corc starts the official `claude` and `codex` programs and asks each for your
  usage. A Codex account at 80% or more is asked every minute. Corc sends no prompt and does not read your sign-in.
- **What to know:** the Claude part uses an undocumented request named `get_usage`: it was not in the parts of Anthropic's
  public documentation checked in December 2026. It can stop working after an update. Check Anthropic's terms and decide
  if you want it.
- **To turn it on:** click **Usage** in the toolbar, then **Show Usage**. The same switch is in Settings ▸
  Notifications & Usage, where you can turn it off again.

Scheduled playbooks and handoffs between accounts need it on.

## Folders you open

Corc reads a folder's Git state when you open it. For these reads it turns off the programs that the Git settings of the
folder and its submodules can name: file monitors, diff tools, content filters, hooks, signature checkers, and the SSH
command that fetches a missing object. If Corc can't look up those settings, if Git's answer is cut short, or if a filter
or hook has a name outside plain ASCII, the read fails with an error.

A folder can also be made so that its submodules lead back to each other. Git then starts itself again and again. Corc checks
for this before it reads, stages, unstages, commits, stashes, switches, fetches, pulls or discards, and shows an error
instead. The same goes for more than 20 levels of submodules, and when the check itself fails halfway. This check may not
catch every case. In a terminal, and when an agent runs Git, nothing checks for it.

A pull in Corc does not stash your changes first, also when your Git settings say so (`merge.autoStash`). If it would overwrite
a file that you changed, it stops and says so.

What this means for you:

- **A folder's own filters are off for reads, also honest ones.** Files that need such a filter can show as changed when they
  are not. The exception is Git LFS, set up in the folder with its standard commands: it runs.
- **From your own Git settings,** content filters still run for reads. So do hooks that you name in your settings, unless the
  folder names a hook with the same name. Your file monitor, hook files, diff tools and signature checkers are off. Your
  file monitor is off for every Git command that Corc runs.
- **A folder's own Git aliases are off for reads.** Corc itself never uses an alias.
- **If the folder or a submodule names a Git LFS extension,** Git LFS is off for reads, your own setup too. This was tested
  with a stand-in, not with Git LFS itself.

Limits:

- This is tested with Git 2.54 and 2.55. Git older than 2.45 does not know the switch against fetching a missing object, so
  Corc also blocks every way to connect. That was tested with a stand-in, not with an older Git. A later Git could add a
  kind of setting that Corc does not know.
- A folder can make a read hang, for example with a settings file that never ends. No program of the folder runs then.
- If somebody changes the folder's settings while Corc reads it, that read is not protected against the change.
- When you stage, unstage, commit, switch, stash, fetch, pull, push or discard, or Corc makes or removes a worktree, Git uses
  the folder's hooks, filters and SSH command, as in a terminal.
- The agents run Git themselves, outside these limits.

So work only in folders you trust.

## Build it

You need:

- macOS 14 or later to run the app. This release was built only on macOS 27 with an Apple silicon Mac.
  `Scripts/install.sh` builds for Apple silicon only.
- Xcode, with its command-line tools.
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`.

```sh
cd App
xcodegen generate
xcodebuild -project CommandOS.xcodeproj -scheme CommandOS -configuration Debug \
  -derivedDataPath .build CODE_SIGNING_ALLOWED=NO build
```

The first build downloads one package, HighlighterSwift.

[App/README.md](App/README.md) explains the app target. Read its note on the data folder before you open a Debug build on
a Mac that also has an installed Corc. `Scripts/install.sh` builds a Release copy and puts it in `/Applications`.

To use agents, install [Claude Code](https://code.claude.com/docs) or
[Codex CLI](https://github.com/openai/codex) and sign in there. Corc starts the CLIs. They keep their own sign-in.

## Test it

Each package has its own tests:

```sh
cd Packages/GitPanelCore
swift test
```

The Git tests were run with Git 2.54 and 2.55. With another Git version, some of them skip, and others can fail.

`Scripts/gate.sh` runs the script checks and then every package. It needs `jq` and `node`, and it takes a long time. Some
tests start short-lived processes, draw off-screen windows or read the process list.

Known failure: `Scripts/scan-secrets.sh` flags 13 files that hold made-up test paths and similar harmless text. Two of the
104 tests in the `ProofHarnessTests` prototype fail because of it.

`Prototypes/` holds early experiments. The app does not use them, and some need a signing identity or real accounts.

## Layout

| Folder | What is in it |
| --- | --- |
| `App/` | The macOS app target: a thin SwiftUI and AppKit layer |
| `Packages/` | The logic, as tested Swift packages |
| `Vendor/SwiftTerm/` | The terminal engine, with two local patches |
| `Scripts/` | The gate, the installer, the snapshot tool and their tests |
| `Prototypes/` | Early proofs, kept for reference |
| `docs/` | Glossary, decisions, the snapshot tool and test evidence |

## Before you share a build

- Help ▸ Send Feedback… and Report an Issue… open this project's
  [GitHub issues](https://github.com/chase-jepson/corc-the-cyborg-app/issues). Change the address in
  `Packages/HelpCore/Sources/HelpCore/Feedback.swift`.
- Replace the Corc artwork (see [NOTICE](NOTICE)).

## What is left out

This repository starts from one commit. The earlier history, the planning notes and most of the test evidence are not
here. Code comments still cite some of them: a plan section (`§3.4`), a decision number (`CT-122`) or a file in
`docs/evidence` that you will not find. [docs/evidence/README.md](docs/evidence/README.md) says what was kept.

## License

The code is under the [MIT License](LICENSE). The Corc character, artwork and animations are not, and this
repository gives no license to reuse them. Chase Jepson made them with AI help: the first image came from ChatGPT, and
the vector art and animations were built from it with AI tools. Parts of them may have no copyright. Chase Jepson
reserves the rights that exist. [NOTICE](NOTICE) lists the files and what you may do with them.
[THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md) lists third-party material.
