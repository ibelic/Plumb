# Changelog

Each version's section is the text of its GitHub release.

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
