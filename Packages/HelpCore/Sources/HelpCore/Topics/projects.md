# Projects

A project is a folder. Corc shows one project at a time. The project menu lists your 12 most recent: click the window title to open it.

## Open a project

- Choose File ▸ Open Project… (⌘O).
- Click the window title and choose **Open Project…**.
- Click **Open Project…** on the "No Project Open" screen.

The project you open moves to the top of the list. When the list passes 12, the oldest project drops off. A project with unsaved files never drops off this way.

## Switch projects

Click the window title, then click a project. The open project has a checkmark. The Project menu lists the same projects: ⌃⌘1–⌃⌘9 open the first nine.

- The project you leave keeps its editor tabs, unsaved changes included. Come back to it and they are still there. Switching never asks. See [Files and Editor](files-and-editor.md).
- Sessions keep running when you switch. Come back to the project to see them again.
- After a switch you can type at once: in the editor when the project has a file open, else in its focused session.
- **New Session** keeps what you last picked.

## See which project needs you

A project with an agent waiting on you has an orange dot in the project menu, in every theme. A project whose editor tabs hold unsaved changes has a gray dot there. Unsaved changes live only in Corc until you save them. While an agent waits in another project, an orange dot and that project's name show beside the window title. Click it to switch there.

## Remove a project from the list

Click the window title, choose **Remove from Recents**, then the project. Project ▸ Remove from Recents removes the open project. The folder on disk stays as it is. If you remove the open project, Corc switches to your next recent project.

Removing a project forgets its editor tabs. If they have unsaved changes, Corc asks first: **Save All**, **Don’t Save** or **Cancel**. Cancel removes nothing.

## Clear the list

Settings ▸ General ▸ **Clear Recent Projects…** removes projects from the list. It keeps the open project and projects with running sessions, and it changes nothing on disk. If a project it removes has unsaved files, Corc asks about them first.

## When a folder goes missing

A project whose folder is gone shows **Folder Not Found** after its name in the project menu. Corc checks at launch, when you switch projects, every few seconds while Corc is the active app, and each time you switch back to Corc from another app. When the open project's folder is renamed, moved or deleted, Corc sees it at once.

- Select the project to see **Folder Not Found**, with **Remove from Recents** and **Open Project…**.
- If it had unsaved tabs, they stay open under a warning banner. Copy what you need before you close them. The Files tab shows **Folder Not Found** with the same two buttons.
- While the folder is missing, Corc offers no **New Session**, **New Shell** or **New Agent** for the project. **Relaunch** is greyed out too, and so are **Launch** and **Sign In to Claude…** (or **Sign In to Codex…**) in a New Session popover or **Agents…** sheet that was already open.
- Reconnect the drive or move the folder back, then switch back to Corc. The project works again.

## At launch

Corc opens the project that was open when you quit. If that project's folder is gone, or it left the list, Corc opens the most recent project whose folder exists. Each project reopens the files it had open, without unsaved changes. Sessions from the last run do not come back by themselves. Shells are gone. Agents can be resumed: click **Agents** in the toolbar, open the **Sessions** tab, and use **Relaunch** under **Previous sessions**. See [Sessions](sessions.md).
