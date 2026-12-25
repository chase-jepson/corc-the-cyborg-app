# Git

The sidebar's **Git** tab shows the project's changes and lets you stage, commit, push, pull and stash.

## The top of the panel

- **Showing:** picks the folder the panel works on: **Your folder**, or one of your agents' Own copies. It appears once the project has a copy. See [Own Copies and Worktrees](own-copies-and-worktrees.md).
- The branch menu shows the current branch. Pick another branch to switch to it, or choose **New Branch…** to start one from the current commit. A branch that is open in another copy is greyed out.
- Arrows next to the branch show how many commits you are ahead of and behind the upstream, as of the last fetch.
- The refresh button reads the changes again.
- The ⋯ menu holds **Fetch**, **Pull (Fast-Forward Only)**, **Stash Changes** and **Show Stashes…**. With stashes, the last item shows their count, like **Show Stashes (2)…**.
- Under the branch are the **Message** field, **Commit** and **Push**, then the **Changes** and **History** tabs.

What the ⋯ menu items do:

- **Fetch** fetches from `origin`.
- **Pull (Fast-Forward Only)** only fast-forwards. If your branch has moved apart from the upstream, it stops, and no merge commit is made. It does not stash your changes first, also when your Git settings ask for that (`merge.autoStash`). If it would overwrite a file you changed, it stops and says so.
- **Stash Changes** stashes changes to tracked files. Untracked files stay where they are, so with only untracked files it does nothing.
- **Show Stashes…** lists your stashes. **Apply** applies one and keeps it; **Pop** applies it and removes it.

## Changes

**Changes** lists files in sections: **Conflicted**, **Staged Changes**, **Changes** and **Untracked**. A clean folder shows "No Changes" and "Working tree clean".

- Click **Stage** or **Unstage** on a file. There is no Stage All, and no staging of part of a file.
- Select a file to see its diff below the list.
- The curved-arrow button on a file under **Changes** throws away its unstaged edits. The file goes back to its staged version, or to the last commit. Corc asks first, and you cannot undo it.
- Untracked files have no discard button.
- To resolve a conflict, edit the file to fix it, then click **Stage** on it under **Conflicted**.

## Commit and push

1. Stage the files you want.
2. Type a message in the **Message** field.
3. Click **Commit**. It is available once a file is staged and the message is not empty. Your git hooks run.
4. Click **Push**. The first push of a new branch sets its upstream on `origin`.

Your message draft stays with the folder while Corc runs. Quitting loses it.

Git's error messages appear in red under **Commit** and **Push**.

Git cannot ask for a password here. Use a credential helper or ssh-agent, as you would for any Mac git app.

## Folders from someone else

A folder's own Git settings can name programs for Git to start. When Corc reads a folder, it turns off the ones that the folder and its submodules name: file monitors, diff tools, content filters, hooks, signature checkers and aliases.

- Files that need the folder's own filter can show as changed when they are not. Git LFS, set up in the usual way, still runs.
- If Corc can't check those settings, or the submodules lead back to each other, the panel shows an error and Git does not run.
- When you stage, commit, switch, stash, fetch, pull, push or discard, or make or remove an Own copy, Git uses the folder's hooks and filters, as in a terminal. Agents and terminals do too. So work only in folders you trust.

## History

**History** lists the last 50 commits of the current branch: subject, short hash, author and date. It does not show a commit's diff. The list reloads when you switch to History.

## When the panel updates

The panel reads the changes again when files change, when you come back to Corc, and after each action. The branch list reloads when you switch or create a branch. The stash list reloads after each stash action and when you open Show Stashes.
