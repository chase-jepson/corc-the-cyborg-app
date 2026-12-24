# Files and Editor

The sidebar's **Files** tab shows the project's files. The files you open show in the editor under the sessions. The editor shows only while a file is open.

## The file tree

- The tree starts at the project's top-level files and folders, folders first. Click the arrow beside a folder to expand it; clicking its name only selects it. Click a file to open it in a tab. You can type in the file at once. This also works for a file that is already open.
- If the tree has your typing, the arrow keys move through it and open each file they reach. Your typing stays in the tree, so the next arrow key moves on.
- The buttons above the tree are Quick Open (⌘P), New File and New Folder. New items go in the project's top folder.
- Right-click a file or folder for **New File…**, **New Folder…**, **Rename…**, **Move to…** and **Move to Trash**.
- The tree hides `.git`, `.build`, `.swiftpm`, `node_modules`, `DerivedData` and `.DS_Store`. Add other exact file or folder names in Settings ▸ Files. Dotfiles such as `.env` show unless you hide them by name.
- Files ignored by Git still show in the tree, dimmed. You can open them from the tree or Quick Open; Find in Project skips their contents. Point at a dimmed entry to see why.
- The tree updates by itself when files change on disk.
- A link to a folder shows with a link icon, among the folders. Corc does not open it: its files are not in the tree, Quick Open or Search. Point at it to see where it leads. A link to a file opens like the file.
- A folder Corc can't read, for example one without permission, shows dimmed. Point at it to see why. The rest of the tree still shows.
- Switch between **Files**, **Search** and **Git** with the tabs at the top of the sidebar.

> **Move to Trash** moves a file or folder to the Trash, after you confirm. In the Finder, open the Trash and choose Put Back to restore it. A link goes to the Trash alone, not what it points to. If the file is open in a tab with no unsaved changes, the tab closes. A tab with unsaved changes stays open and shows that the file is not on disk. Save it, or use Save As, to keep the text. Tabs of files inside a trashed folder stay open.

> If the Trash cannot take the item, for example on a drive with no Trash, Corc says so and changes nothing. Then it offers **Delete Permanently**, a separate confirm. That erases the item for good, and you cannot undo it.

## Tabs and saving

- Each open file has a tab. Point at a tab to see the file's path in the project.
- A dot on a tab means unsaved changes. A tab's × shows on the tab under the pointer, and on the active tab unless it has unsaved changes. On a tab with unsaved changes, the × takes the dot's place while you point at the tab.
- Save with File ▸ Save (⌘S). It saves the active editor tab, even while a terminal has focus.
- Settings ▸ Editor ▸ Auto save is off by default. When you turn it on, Corc saves a second after typing stops. If the file changed on disk, is missing or needs your choice, your edits stay unsaved; press ⌘S to review it. Auto save never opens a save question on its own.
- If the file is read-only, Corc asks first: **Overwrite** (Return) or **Cancel** (Esc). Overwrite saves your changes, and the file keeps its permission mode: a file set read-only for everyone (mode 0444) stays read-only. An access control list on the file is not kept, and a file another user owned becomes yours. Cancel keeps your changes unsaved.
- A locked file does not save, and your changes stay unsaved. To unlock it, select it in the Finder, choose File ▸ Get Info and turn off Locked. Then save again.
- To save the active tab as a new file, choose File ▸ Save As… (⇧⌘S). The save panel starts in the file's folder, with the file's name. The tab then shows the new file, in the same place in the tab bar.
- Save As does not rename, move or delete the old file. It stays as it was last saved, without the changes you saved as the new file.
- Save As works on a tab with no unsaved changes too: it makes a copy. It also works on a read-only or locked file, because it does not write that file. The new file is a normal file you can edit.
- If you choose the tab's own file in the save panel, Save As saves it as ⌘S does, with the same questions and the same warning banner.
- If you choose another file that is read-only, Corc asks first: **Overwrite** (Return) or **Cancel** (Esc). Overwrite replaces that file with the tab's text, and the file keeps its permission mode. A locked file is not saved over.
- Save As does not save over a file that is open in another tab. Close that tab first, or choose another name.
- File ▸ Save As… is unavailable while the window shows a question or a sheet, for example a save question, Quick Open or the Agents sheet.
- Close a tab with its × button, with ⌘W, or with Window ▸ Close Tab. ⌘W closes the active tab even while a terminal has focus. If the tab has unsaved changes, Corc asks: **Save** (Return), **Don’t Save** (⌘D) or **Cancel** (Esc). Save closes the tab only when the file was saved. If the file changed on disk, the tab stays open with your changes and shows the warning banner (see below). If the file is read-only or gone, Corc asks first, as ⌘S does.
- When you close the last tab, the editor folds away and the sessions take its space. With no tab open, ⌘W closes the window. Sessions keep running, and Window ▸ Corc the Cyborg brings the window back.

A save keeps the file's permission bits and its extended attributes, such as Finder tags. Saving a file you opened through a link writes the file the link points to, and the link stays a link. When Save As replaces a link, it writes the file the link points to only when that file is inside the project. Otherwise it replaces the link itself.

## Tabs in each project

Each project keeps its own tabs while Corc runs.

- Switch to another project and back: its tabs, its active tab and its unsaved changes are still there. Switching never saves and never asks.
- A project with unsaved changes has a gray dot in the project menu (click the window title).
- When you switch tabs or projects, a file keeps its cursor and scroll position, but its undo history starts over. The text and the unsaved changes stay.
- Closing the window keeps every project's tabs, unsaved changes included. Window ▸ Corc the Cyborg brings them back.
- Quitting asks about the unsaved files in every project at once: **Save All** (Return), **Don’t Save** (⌘D) or **Cancel** (Esc). Cancel keeps Corc open. When the files come from more than one project, the alert lists them under each project's name, and names every project even when the list is cut short.
- Save All does not overwrite a read-only file or put back a gone one. Corc stays open and names those files. Save each one from the editor to choose.
- Unsaved changes live only in Corc until you save them. They are not kept after you quit.
- The next time you open Corc, each project reopens the files it had open, with the same active tab, as they are on disk. A project remembers up to 30 tabs. Files larger than 2 MB, and anything that is not a plain file, do not reopen.
- Removing a project from the project list forgets its tabs. If they have unsaved changes, Corc asks first: **Save All**, **Don’t Save** or **Cancel**.

When you come back to a project, a tab with no unsaved changes shows its file as it is on disk now. A tab with unsaved changes keeps them. If its file changed on disk meanwhile, saving it shows the warning banner (see below).

If a tab's file was deleted, renamed or moved outside Corc, or its folder is gone, the tab's name shows struck through and a note shows above the editor. The text stays in the tab. When you save it, Corc asks what to do:

- **Save Here Again** (Return) saves your text as a new file where the old one was, with the permission mode the file had — never more open than a new file, so a script stays runnable but nothing becomes writable by others. Finder tags and other extras of the old file do not come back. If its folder is gone too, Corc asks where to save it.
- **Save As…** saves it where you choose, as File ▸ Save As… does. The tab then shows the new file, in the same place in the tab bar.
- **Cancel** (Esc) keeps your changes unsaved.

For a link whose file is gone, Save Here Again saves the file the link points to, when that place is inside the project. If the link, or a folder on the way, now points outside the project, Corc asks where to save the file instead.

## When a file changed on disk

A tab with no unsaved changes reloads by itself when its file changes on disk. Its undo history starts over. A tab with unsaved changes keeps your edits. If you then save it, Corc shows a warning banner: "This file changed on disk since you opened it." Choose one:

- **Reload From Disk** replaces your version with the file on disk.
- **Keep Mine** saves your version over the one on disk.
- **Merge** combines your edits with the changes on disk, without saving. If both changed the same lines, Corc marks them with `<<<<<<<` lines. Fix them, then save.

To keep both versions, choose File ▸ Save As… (⇧⌘S) instead. Your version goes to the new file, and the tab shows it. The file on disk keeps its changes.

## Find in the open file

- ⌘F opens the find bar. Typing goes into its search field.
- With the bar open, ⌘F goes back to the search field and selects its text.
- Esc closes the bar, in the bar or in the file. So does the ×. Typing goes back to the file.
- Esc in a terminal goes to the terminal. The bar stays open.
- Return or ⌘G goes to the next match. ⇧⌘G goes to the previous one.
- Matching ignores case.

## Find in Project

⇧⌘F switches the sidebar to **Search**, and shows the sidebar if it was hidden. Type to search the saved files in the project.

- Turn on **Case Sensitive** when case matters.
- Click a result to open the file at that match.
- Search skips files over 5 MB and files that are not UTF-8 text.
- Search reads the files on disk, not unsaved changes.

## Quick Open and Go to Line

- ⌘P opens Quick Open. Type letters from a file's name or path, in order. Press Return to open the top match, or click a result. Esc closes it.
- ⌘L opens Go to Line. Type a line number and press Return.
- When you open a file or jump to a line, you can type in the editor at once. Esc takes you back to where you were typing.

## What the editor shows

- The editor colors syntax to match the theme: with Corc (default) it uses Corc's own light or dark colors, with System it follows macOS light or dark mode, and with other themes it uses the theme's own colors. Settings ▸ Editor ▸ Theme can make the editor light or dark in any theme.
- By default the editor shows line numbers and wraps long lines, at 13 points. Settings ▸ Editor turns wrapping or line numbers off and sets the font size, from 9 to 24 points. Changes apply to open files at once and keep unsaved changes, the cursor and undo.
- A file that is not valid UTF-8 opens read-only, to protect its exact bytes.
- ⌘Z undoes and ⇧⌘Z redoes.
