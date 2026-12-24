# Own Copies and Worktrees

An Own copy gives an agent its own checkout of your project. The agent works there instead of in your folder.

## What an Own copy is

- A clean checkout of the folder's last commit, on a new branch named `cos/<name>`.
- It lives next to your repository, in `<repo>.worktrees/<name>`, never inside it.
- Uncommitted and ignored files, like `.env` or `node_modules`, are not copied. Commit any changes the agent needs before you launch.
- It is a git worktree, so it needs git 2.36 or newer.

## Launch an agent in an Own copy

1. Click **New Session** in the toolbar, choose **Agent**, then **Own copy**.
2. Type a **Name** if you like. It names the branch and the folder. Leave it empty for a name like `cos/claude-0930-k3x9`.
3. Click **Launch**. "Creating copy…" shows above the grid while git works.

Corc turns the name into lowercase letters, digits and dashes, up to 40 characters. Names are never reused: a taken name gets `-2`, `-3` and so on.

The Your folder / Own copy picker switches to Own copy by itself when an agent that Corc launched is still running in this folder, or in a folder inside or above it. An agent you start yourself, in a shell session or in Terminal, does not count. Your own choice always wins.

The session header shows `⎇ cos/…`. Click it for **Show Changes** (opens the copy in the sidebar's Git tab), **Reveal in Finder** and **Copy Path**.

## Review and commit a copy's work

In the sidebar's **Git** tab, pick the copy from **Showing:**. The picker appears once the project has a copy. You can stage, commit and push from the copy there. See [Git](git.md).

## Remove copies

Click **Worktrees** in the toolbar, or choose Sessions ▸ Worktrees…. The number on the button is how many copies this project has.

- **This project's copies** lists the copies Corc made, with their exact path and status, like "Merged into main. Ready to remove." or "3 commits not in main." The branch named there is usually the one your folder was on when the copy was made.
- A copy that no saved session records shows "No saved session". Corc may have lost its record, or someone made the copy by hand. You can remove it when it is clean, but its branch always stays.
- **Other worktrees of this repository (read-only)** lists every other worktree, such as ones you made yourself or copies made from another project in the same repository. To remove a copy from another project, open that project.

To remove a copy:

1. Click **Remove…** on its row.
2. Read the confirmation. It names the exact folder it deletes.
3. Click **Remove Copy**, or **Remove anyway (branch and its N commits are kept)** when the branch has commits that are not merged.

The `cos/` branch stays unless you turn on **Also delete branch**, which appears only for a merged branch. After removal, that agent's conversation can no longer be relaunched.

## When removal is blocked

Corc will not remove a copy if that could lose work. Examples: uncommitted, untracked or ignored files, a running program or agent, a rebase in progress, submodules, or a file inside it open in the editor with unsaved changes. The row or the sheet says why. Fix it yourself, click **Refresh**, and try again.

While an editor tab has unsaved changes to a file in a copy, the copy's row names the project and the file, and offers no **Remove…**. Close the sheet, save or close the tab, then open the sheet again.

For an agent, Corc removes a copy by itself only when the launch fails before the agent starts. Otherwise an agent's copy stays until you remove it here.

## Playbook copies

A playbook run audits its own copy of the project's last commit, on a branch named `cos/playbook-<folder name>`, in `<repo>.worktrees/playbook-<folder name>`. While a kept copy holds that name, the next copy gets `-2`, `-3` and so on. See [Playbooks](playbooks.md).

- When the run ends and nothing in the copy changed, Corc removes the copy and its branch by itself. This includes a run that failed or timed out.
- After a fence breach, or when the copy was not clean, could not be checked or could not be removed, Corc keeps it for you to check. The Worktrees sheet lists it with this project's copies, like "Playbook Security kept this copy: …". Remove it there as usual.
- Removing a kept copy keeps the run's report and findings in Playbooks.
- While its run works, the row says "Playbook Security: its audit is running in this copy." It can't be removed then.
- After **Move Aside and Start Fresh**, a copy whose run was still going says "Playbook Security: its run is still using this copy." It can't be removed until that run ends.
- The Git panel's **Showing:** picker lists playbook copies too, so you can see what changed in a kept copy.
