# Plumb

A small VS Code–style git client (with a file explorer and editor) for Apple Silicon Macs, written in ARM64 assembly.

- Opens each repository in its own **tab**, in a strip under the title bar; each tab is as wide as its folder name, with a badge counting its changed files (none when there are none). **⌘T** or the **+** asks for a folder and opens it next to the current tab. A tab's **×**, a middle click or **⌘W** closes it, and **⌃Tab** / **⌃⇧Tab** (or **⇧⌘]** / **⇧⌘[**) cycle through the tabs.
- The **?** at the right end of the tab strip (or **⇧⌘?**) shows all keyboard shortcuts with a short explanation.
- Remembers the session: on quit (and whenever tabs change) it saves the open tabs, which one was active, the window's position and size, and per tab the message you were typing, the sidebar width, the message box height and the file list height. The next launch reopens all of that without asking. Closing the window (or ⇧⌘W) keeps the tabs for next time; closing the last tab quits and the next launch asks for a folder. Plumb used to be called GitAsm; its first launch picks up GitAsm's saved session.
- An **activity bar** on the far left switches the sidebar between **Source Control** (**⌃⇧G**, everything below) and the **Explorer** (**⇧⌘E**).
- **Explorer**: the folder's files as a tree (folders first; `.git` and `.DS_Store` hidden), colored by git status like VS Code (modified, untracked, conflicts; a folder takes the color of the changes inside it), with git-ignored files dimmed. Click a folder to open or close it, a file to edit it. The header has New File, New Folder, Refresh and Collapse Folders; right-click adds Rename, Move to Trash and Reveal in Finder. It updates live as files change on disk.
- **Editor**: a plain-text editor with line numbers and syntax colors for the same ~25 languages as the diffs, no line wrapping, 4-column tabs, and Return keeps the line's indentation. **⌘S** saves (in place, in the encoding the file was read with); a "●" after the path means unsaved edits, and Plumb asks before they'd be lost (opening another file, closing the tab, quitting). A file that changes on disk is read again unless it has unsaved edits. **⌘F** finds (in diffs and logs too). Markdown files get a **Preview** button (or **⇧⌘V**, which also toggles Source Control's Preview) that shows them rendered; it stays on for the next Markdown file. Binary files and files over 4 MB aren't edited.
- **Remote folders** (File → **Open Remote…**, ⇧⌘O): a folder on another machine over SSH. The window lists the hosts from `~/.ssh/config` (and the files it `Include`s; you can also type `user@host`), connects to the one you pick and lists the folders of your home folder there, like a local folder: double-click goes into a folder, `..` goes up, git repositories are marked, and listing happens in the background so a slow host never freezes the window. Open opens the selected folder (or the one shown). Remote tabs have a server icon before their name. It reconnects to the last host and fills in the last folder you opened there. Everything works as for a local folder — changes, diffs, commit, pull / push / sync, branches, the Explorer and the editor, GitHub Actions — with git and the file operations running on that host through one shared ssh connection (closed when Plumb quits); the host needs only git and a POSIX shell, nothing gets installed there. Plumb checks the folder every 3 seconds (one small command) and refreshes when something changed. If the host can't be reached, the tab says so and keeps trying, and Plumb doesn't wait on it. Remote tabs come back with the session; their name shows the host. ssh has to work without a password (a key in the agent or in `~/.ssh/config`, and the host already known from connecting once in Terminal): Plumb runs it with `BatchMode`. The host has no Trash or Finder, so deleting a file or discarding a new one is final. Publish Branch creates the GitHub repository with your Mac's `gh`, and the host pushes to it with its own key.
- **Any folder** opens, not just repositories. In a folder without one, Source Control shows **Initialize Repository** (`git init`, on `main` unless `init.defaultBranch` says otherwise); its files then show up as changes to commit.
- **Publish Branch**: a branch without an upstream gets Publish Branch instead of Push. With an `origin` it pushes and sets the upstream; without one, it asks for a repository name and **private or public**, then runs `gh repo create NAME --private|--public --source . --remote origin --push` (needs the [GitHub CLI](https://cli.github.com), signed in).
- Lists the changed files in a repository and updates live as files change on disk. Each has a **checkbox**: only checked files are committed, and an unchecked one stays unchecked while it's changed (handy for local config). Right-click a file for **Open in Editor**, **Discard Changes…** (a new file goes to the Trash), check all / none, and **Reveal in Finder**.
- Shows each changed file whole, with removed lines in red, added lines in green, old and new line numbers, and syntax colors. Selecting a file jumps to its first change.
- **Preview** renders Markdown files.
- **Commit** commits the checked files (all of them: `git add -A` + `git commit`; some: just those paths). The button next to it does what the branch needs, with the number of commits: **↑ Push 2**, **↓ Pull 3**, **⇅ Sync ↓3 ↑2** (pull, then push) or **Publish Branch**. Pull keeps uncommitted changes (`--autostash`) and merges, unless your `pull.rebase` says to rebase. Plumb fetches in the background (when a tab is shown, when Plumb comes to the front, and every 3 minutes), so the counts stay current. The **Repository** menu has Pull (⇧⌘P), Push (⌘P) and Fetch (⇧⌘T).
- **Branches**: click the branch name (or ⌘B) for a menu of local branches and remote ones that have no local branch yet (picking one creates it, tracking the remote); **New Branch…** (⇧⌘N) starts one from the current branch, with your uncommitted changes.
- The commit message box takes several lines: Return starts a new line, **⌘Return** commits. Drag the grip in its lower-right corner to make it taller or shorter (double-click the grip to reset it); the height is remembered.
- **GitHub Actions** (below the file list) shows the workflow runs of the current branch, like VS Code's GitHub Actions view: runs expand into jobs and steps, with live status icons. Select a run, job or step to see its log on the right (it jumps to the first error, or to the step); while it's still running you see its jobs and steps update instead. Double-click (or right-click → Open on GitHub) opens it in the browser. It checks every 5 seconds while something is queued or running, and right after a push; otherwise once a minute.

## Install

Download `Plumb-<version>.dmg` from the [latest release](https://github.com/ibelic/Plumb/releases/latest), open it and drag Plumb to Applications. It needs an Apple Silicon Mac with macOS 13 or later.

Plumb isn't notarized by Apple, so macOS blocks its first launch: open **System Settings → Privacy & Security**, scroll down and click **Open Anyway** next to the message about Plumb (only once). Or run `xattr -dr com.apple.quarantine /Applications/Plumb.app`.

### Updates

From 0.3.0 on, Plumb updates itself. It checks GitHub for a newer release once a day (turn that off in the Plumb menu: **Check for Updates Automatically**) and when you choose **Plumb → Check for Updates…**. A new version is offered with its release notes: **Install and Relaunch** downloads it, checks its SHA-256 checksum, that it's Plumb at that version and that its signature is valid, then quits, swaps the app and opens the new version with your tabs as they were. The old version goes to the Trash. Updates don't need Open Anyway again. Plumb has to be in a folder your user can change (like Applications), not run from where it was downloaded. The check is one request to `api.github.com` (`PlumbUpdateURL` in `bundle/Info.plist`).

## Build and run

```sh
make                    # builds ./plumb (~220 KB)
./plumb ~/dev/myrepo    # last session + this repository (no argument: just the last session)
make app                # Plumb.app (with its icon), double-click to open or drag it to the Dock
make dist               # Plumb.app as dist/Plumb-<version>.dmg and .zip
make icon               # redraw icon/AppIcon.icns from icon/make_icon.m
make test               # unit tests for the buffer, syntax, Markdown and Actions-log modules
```

Requires the Xcode command line tools (`clang`, `git`). The GitHub Actions panel needs the [GitHub CLI](https://cli.github.com) (`brew install gh`, then `gh auth login`).

## Releases

The version is `CFBundleShortVersionString` in `bundle/Info.plist`. Every push to `main` builds and tests Plumb on GitHub ([`.github/workflows/release.yml`](.github/workflows/release.yml)); when that version has no release yet, the workflow also runs `make dist` and publishes release `v<version>` with the `.dmg` and `.zip`, and that version's section of [CHANGELOG.md](CHANGELOG.md) as its notes. So releasing is: bump the version, add its CHANGELOG section, push.

## How it's built

The app has no Objective-C or Swift (only the icon generator in `icon/` is Objective-C). The assembly talks to AppKit through the Objective-C runtime, the same way compiled Objective-C does. It uses selector and class references in `__objc_selrefs` / `__objc_classrefs` and constant `NSString`s in `__cfstring`, all generated by the macros in `macros.inc`. Its controller class is built at runtime with `objc_allocateClassPair`.

| File | What it does |
|---|---|
| `main.s` | App, window, file list, the resizable message box, refresh logic, commit/push on a background thread, FSEvents watching, light/dark colors |
| `tabs.s` | The tab strip (one view tree per repository, shown as the window's content; switching swaps the per-tab globals of `main.s` / `actions.s` in and out) and the saved session |
| `bundle/Info.plist` | The app's Info.plist; also linked into `./plumb`, so it shares the app's name and saved session |
| `icon/make_icon.m` | Draws the app icon (a git graph as circuit traces) into `icon/AppIcon.icns`; not part of the app itself |
| `update.s` | Updates from GitHub releases: the daily check (`curl` + `NSJSONSerialization`), the offer, download and checks (checksum, bundle id, version, `codesign`), and a detached shell script that swaps the app after Plumb quits |
| `remote.s` | The Open Remote Folder window: hosts from `~/.ssh/config` (and its `Include`s), the host's folders listed over ssh in the background |
| `explorer.s` | The Explorer tree (`NSOutlineView`, one object per tab with its state after it) and the editor: line numbers (`NSRulerView`), syntax colors as temporary attributes, save, new / rename / trash |
| `git.s` | Runs `git` (and `gh`) via `posix_spawnp` + pipes (no shell, no quoting), or for an `ssh://host/path` root over ssh (each argument single-quoted for the remote shell); parses `git status -z`, picks summary lines; `git init`, `gh repo create` |
| `actions.s` | GitHub Actions panel: `gh run list` / `gh run view` on a background thread, JSON via `NSJSONSerialization`, the `NSOutlineView` tree, polling, logs and live job/step status on the right |
| `ghlog.s` | `gh run view --log` output → text + color spans (job/step headers, `##[error]` blocks, ANSI colors), rendered like a diff |
| `diff.s` | `git diff -U100000` → line-numbered text + spans; full-width line backgrounds via `NSTextBlock` |
| `syntax.s` | Tokenizer for about 25 languages (C/JS/TS/Python/Go/Rust/Swift/…/YAML/JSON/HTML/SQL/asm/Markdown) |
| `markdown.s` | Markdown → HTML (GFM tables, task lists, fenced code with syntax colors), rendered by AppKit's HTML importer |
| `buf.s` | Growable byte buffers, HTML escaping, UTF-8 validation, byte → UTF-16 offset mapping |

## Good to know

- Only the active tab watches its folder and polls GitHub; the other tabs' badges are recounted when Plumb comes to the front and every minute. A tab you switch to refreshes right away. While a commit or push is running, you stay on its tab (switching or closing it just beeps).
- Push, pull and fetch can't answer password prompts. Use a credential helper (such as the macOS keychain) or an SSH agent. Git's full output is available by hovering over the status line.
- Markdown images are shown as placeholders and are never loaded.
- GitHub Actions uses whatever `gh` is signed in to, and finds the repository from the git remotes. If a repository has several GitHub remotes, run `gh repo set-default` in it once. Logs are only available after a run has finished (a GitHub limitation); huge logs show their last 4 MB.
- Test modes: `--snapshot out.png [--row N] [--preview] [--dark|--light] [--expand N] [--action-row N] [--msg TEXT] [--grip DY]` makes the app draw itself to a PNG (`--expand` opens GitHub Actions run N, `--action-row` selects a row of that tree, `--msg` fills the message box, `--grip` drags its grip DY points down, or up if negative; `--explorer` shows the Explorer, `--open FILE` opens FILE in the editor, `--type TEXT [--save]` types TEXT at the end of its line 2, then Return and "z", and saves). `--commit MSG [--push]` (types MSG and presses ⌘Return) and `--watch-log` run the commit/push and live-update paths without a window; `--init` first clicks Initialize Repository (in a folder without one), and `PLUMB_PUBLISH=private|public` answers Publish Branch's question. `--exclude PATH` unchecks a file (with `--commit`, or in a snapshot); `--fetch`, `--switch BRANCH` (`origin/x`: a remote one), `--new-branch NAME` and `--discard PATH` do that and print the status, branch, Push button and CHANGES lines. `--resolve-remote HOST:FOLDER` prints what Open Remote would open; `--pick-test HOST[:FOLDER] OUT.png` shows the Open Remote window for that host (starting in FOLDER), prints the hosts it found and the folders listed, goes into the first one that isn't a repository, prints its folders and draws the window to OUT.png. Any of these work on a remote root (`ssh://host/path`) too. `--update-test FEED_URL` (run from a copy of Plumb.app) checks FEED_URL (GitHub's release JSON, `file://` works) and installs a newer version without asking and without opening it, printing what happened. `--tabs-test out.png` restores a session from the `plumb.tabstest` defaults domain (so it never touches yours), switches, opens (`PLUMB_NEWTAB=dir`) and closes tabs, printing the state after each step, then quits. The test modes don't save a session. `--md FILE` prints the generated HTML.

## License

MIT: see [LICENSE](LICENSE).
