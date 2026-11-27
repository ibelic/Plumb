# Changelog

Each version's section is the text of its GitHub release.

## 0.5.1 — 2026-11-27

- Quitting Plumb now also closes its ssh connections to remote hosts. Before, the shared connection stayed open in the background for 10 minutes after Plumb quit. A connection left behind by a crash or force quit closes itself after a minute.

## 0.5.0 — 2026-11-27

- **Remote folders over SSH**: File → **Open Remote…** (⇧⌘O). Pick a host from your `~/.ssh/config` (or type `user@host`), browse its folders like a local folder (double-click goes in, `..` goes up, git repositories are marked) and open one.
- A remote folder works like a local one: changes, diffs, commit, pull / push / sync, branches, the Explorer and editor, Markdown preview, GitHub Actions. Git and file operations run on the host through one shared ssh connection; nothing is installed there.
- Plumb checks a remote folder every few seconds and refreshes when something changed. If the host can't be reached, the tab says so and keeps trying, without freezing Plumb.
- Remote tabs show a server icon and the host's name, and come back with the session.
- ssh has to work without a password (a key in the agent or `~/.ssh/config`), as it does in Terminal.

## 0.4.0 — 2026-11-26

- **Pull, Push and Sync**, with how many commits each way: the button next to Commit says **↑ Push 2**, **↓ Pull 3** or **⇅ Sync ↓3 ↑2**. Pull keeps your uncommitted changes. Plumb fetches in the background (when a tab is shown, when it comes to the front, every 3 minutes), so the counts stay current. Repository menu: Pull ⇧⌘P, Push ⌘P, Fetch ⇧⌘T.
- **Choose what to commit**: a checkbox per changed file; only checked files are committed. An unchecked file stays unchecked while it's changed.
- **Right-click a changed file**: Open in Editor, Discard Changes… (a new file goes to the Trash), check all / none, Reveal in Finder.
- **Branches**: click the branch name (⌘B) to switch to a local branch or a colleague's remote one; **New Branch…** (⇧⌘N) takes your uncommitted changes along.
- Plumb is now MIT licensed.

## 0.3.0 — 2026-11-26

- **Plumb updates itself.** Plumb → **Check for Updates…**, and a daily check (switch it off with **Check for Updates Automatically**). A new version is offered with its release notes; **Install and Relaunch** downloads it, checks it (checksum, version, signature), then swaps the app and reopens it with your tabs as they were. The old version goes to the Trash.
- Updates don't need Open Anyway again. This version is the last one to install by hand.
- Releases also include `Plumb-<version>.zip.sha256`, which the updater uses.
- The active tab stands out more: tinted with the accent color, with an accent bar along its bottom.

## 0.2.0 — 2026-11-26

- **Explorer** (⇧⌘E, in the new activity bar on the left): the folder's files as a tree, colored by git status, with ignored files dimmed. New file, new folder, rename, move to Trash, reveal in Finder.
- **Editor**: click a file to edit it, with line numbers, syntax colors, ⌘S to save and ⌘F to find. Plumb asks before unsaved edits get lost, and reloads files that change on disk.
- **Markdown preview** in the editor: the Preview button or ⇧⌘V.
- **Any folder** opens. Without a repository, Source Control offers **Initialize Repository**.
- **Publish Branch**: a new branch is pushed and tracked; without an `origin`, Plumb creates a private or public GitHub repository for it (with the GitHub CLI).
- ⌘F also finds in diffs and workflow logs; `.env.example` and similar files get syntax colors.
- **About Plumb** shows the version.

## 0.1.0 — 2026-11-26

- First version: repositories in tabs, the changed files with whole-file diffs and syntax colors, Markdown preview, commit and push, and the GitHub Actions runs of the current branch.
