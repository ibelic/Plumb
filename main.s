// main.s — Plumb: a small VS Code–style git client in ARM64 assembly.
//
//   ┌ left pane ─────────────┐┌ right pane ─────────────────────────────┐
//   │ ⎇ main                 ││ src/server.js                 [Preview] │
//   │ ┌ commit message ────┐ ││─────────────────────────────────────────│
//   │ │ (several lines)   ◢│ ││   1   1   import http from "http";      │
//   │ └────────────────────┘ ││   3       - const port = 3000;   (red)  │
//   │ [✓ Commit] [↑ Push   ] ││       3   + const port = 8080;   (green)│
//   │ CHANGES   3            ││   ...                                   │
//   │ server.js  src      M  ││                                         │
//   │ guide.md   docs     U  ││                                         │
//   │────────────────────────││                                         │
//   │ GITHUB ACTIONS       ↻ ││  (or the log of the selected workflow   │
//   │ › ◉ Deploy #16         ││   run / job / step: actions.s)          │
//   │ › ✓ CI #16  v1.6 fix…  ││                                         │
//   │ ✓ Pushed               ││                                         │
//   └────────────────────────┘└─────────────────────────────────────────┘
//
// The message box is multi-line (Return = new line, ⌘Return = commit); drag
// the ◢ grip to change its height (double-click it for the default).
//
// Every repository is a tab in the strip under the title bar (⌘T opens
// another, tabs.s); the open tabs, window frame, layout and message text come
// back on the next launch.
//
// A narrow activity bar on the far left switches the sidebar between Source
// Control (all of the above) and the Explorer (explorer.s: the folder's
// files, and an editor for them on the right). A folder that isn't a git
// repository opens too: Source Control then offers Initialize Repository
// (git init), and once there is a commit, Push becomes Publish Branch (a new
// private or public GitHub repository, made with gh).
//
// Usage:  plumb [dir]                (last session, plus dir if given;
//                                     nothing saved: a folder picker opens)
// Tests:  plumb --tabs-test out.png    (tabs + session, see tabs.s)
//         plumb DIR --snapshot out.png [--row N] [--preview] [--dark]
//                   [--expand N] [--action-row N]   (GitHub Actions tree)
//                   [--msg TEXT] [--grip DY]   (message box text, drag its grip)
//                   [--explorer] [--open FILE]   (the Explorer, FILE in the editor)
//         plumb DIR --init [--commit MSG [--push]]   (headless: Initialize
//                   Repository, commit, push / publish; PLUMB_PUBLISH=private
//                   or public answers the publish question)
//         plumb --md file.md [--dark]      (prints the generated HTML)

        .include "macros.inc"
        .include "theme.inc"

// Left pane layout (y grows upward; the window starts 720 points tall).
.equ MSG_Y,      600                    // the message box: bottom at the start ...
.equ MSG_H,      76                     // ... default height, about four lines
.equ MSG_MIN,    40                     // the grip can't make it shorter than this
.equ GRIP_STRIP, 12                     // the strip at the box's bottom that holds the grip
.equ SPLIT_MIN,  150                    // nor squeeze the file list + Actions below this
.equ WIN_MIN_W,  804                    // smallest window content (with the default box)
.equ WIN_MIN_H,  460
.equ ACT_W,      44                     // the activity bar (Explorer / Source Control)

.macro USTR text                        // x0 = NSString from a UTF-8 literal
        CSTR    x0, "\text"
        bl      _nsstr_utf8
.endm

.macro METHOD name, imp, types          // class_addMethod(x20, @selector(name), imp, types)
        mov     x0, x20
        SEL     x1, "\name"
        ADDR    x2, \imp
        CSTR    x3, "\types"
        bl      _class_addMethod
.endm

.macro COLOR reg, idx                   // reg = g_colors[idx]
        ADDR    \reg, _g_colors
        ldr     \reg, [\reg, #(\idx * 8)]
.endm

.macro MENUITEM menu, title, sel, key
        mov     x0, \menu
        NSSTR   x2, "\title"
        SEL     x3, "\sel"
        NSSTR   x4, "\key"
        MSG     "addItemWithTitle:action:keyEquivalent:"
.endm

.macro ZBUF off                         // zero a 24-byte buf at [sp + off]
        stp     xzr, xzr, [sp, #\off]
        str     xzr, [sp, #(\off + 16)]
.endm

        .text

// ==================================================================== main
        .globl  _main
        .p2align 2
_main:
        ENTER   32
        mov     x19, x0                         // argc
        mov     x20, x1                         // argv
        bl      _objc_autoreleasePoolPush

        mov     x21, #1                         // ---- command line
Lm_arg:
        cmp     x21, x19
        b.hs    Lm_arg_done
        ldr     x22, [x20, x21, lsl #3]
        mov     x0, x22
        CSTR    x1, "--snapshot"
        bl      _strcmp
        cbnz    w0, 1f
        bl      Lm_value
        STORE   x0, g_snapshot
        b       Lm_arg_next
1:      mov     x0, x22
        CSTR    x1, "--row"
        bl      _strcmp
        cbnz    w0, 2f
        bl      Lm_value
        cbz     x0, Lm_arg_next
        bl      _atoi
        sxtw    x0, w0
        STORE   x0, g_snap_row
        b       Lm_arg_next
2:      mov     x0, x22
        CSTR    x1, "--md"
        bl      _strcmp
        cbnz    w0, 3f
        bl      Lm_value
        STORE   x0, g_mdtest
        b       Lm_arg_next
3:      mov     x0, x22
        CSTR    x1, "--preview"
        bl      _strcmp
        cbnz    w0, 4f
        mov     x9, #1
        STORE   x9, g_snap_preview
        b       Lm_arg_next
4:      mov     x0, x22
        CSTR    x1, "--dark"
        bl      _strcmp
        cbnz    w0, 41f
        mov     x9, #1
        STORE   x9, g_dark
        b       Lm_arg_next
41:     mov     x0, x22
        CSTR    x1, "--light"
        bl      _strcmp
        cbnz    w0, 42f
        mov     x9, #2
        STORE   x9, g_dark
        b       Lm_arg_next
42:     mov     x0, x22                         // --commit MSG (self-test)
        CSTR    x1, "--commit"
        bl      _strcmp
        cbnz    w0, 43f
        bl      Lm_value
        STORE   x0, g_auto_msg
        LOAD    x9, g_auto
        orr     x9, x9, #1
        STORE   x9, g_auto
        b       Lm_arg_next
43:     mov     x0, x22                         // --watch-log (self-test)
        CSTR    x1, "--watch-log"
        bl      _strcmp
        cbnz    w0, 44f
        mov     x9, #1
        STORE   x9, g_watchlog
        b       Lm_arg_next
44:     mov     x0, x22                         // --push (self-test)
        CSTR    x1, "--push"
        bl      _strcmp
        cbnz    w0, 45f
        LOAD    x9, g_auto
        orr     x9, x9, #2
        STORE   x9, g_auto
        b       Lm_arg_next
45:     mov     x0, x22                         // --expand N (snapshot: open Actions run N)
        CSTR    x1, "--expand"
        bl      _strcmp
        cbnz    w0, 46f
        bl      Lm_value
        cbz     x0, Lm_arg_next
        bl      _atoi
        sxtw    x0, w0
        STORE   x0, g_snap_expand
        b       Lm_arg_next
46:     mov     x0, x22                         // --action-row N (snapshot: select Actions row N)
        CSTR    x1, "--action-row"
        bl      _strcmp
        cbnz    w0, 47f
        bl      Lm_value
        cbz     x0, Lm_arg_next
        bl      _atoi
        sxtw    x0, w0
        STORE   x0, g_snap_acrow
        b       Lm_arg_next
47:     mov     x0, x22                         // --msg TEXT (snapshot: type into the message box)
        CSTR    x1, "--msg"
        bl      _strcmp
        cbnz    w0, 48f
        bl      Lm_value
        STORE   x0, g_snap_msg
        b       Lm_arg_next
48:     mov     x0, x22                         // --grip DY (snapshot: drag the box's grip DY down)
        CSTR    x1, "--grip"
        bl      _strcmp
        cbnz    w0, 49f
        bl      Lm_value
        cbz     x0, Lm_arg_next
        bl      _atoi
        sxtw    x0, w0
        STORE   x0, g_snap_grip
        b       Lm_arg_next
49:     mov     x0, x22                         // --tabs-test OUT.png (self-test, tabs.s)
        CSTR    x1, "--tabs-test"
        bl      _strcmp
        cbnz    w0, 50f
        bl      Lm_value
        STORE   x0, g_tabstest
        b       Lm_arg_next
50:     mov     x0, x22                         // --explorer (snapshot: the Explorer)
        CSTR    x1, "--explorer"
        bl      _strcmp
        cbnz    w0, 51f
        mov     x9, #1
        STORE   x9, g_snap_explorer
        b       Lm_arg_next
51:     mov     x0, x22                         // --open FILE (snapshot: FILE in the editor)
        CSTR    x1, "--open"
        bl      _strcmp
        cbnz    w0, 521f
        bl      Lm_value
        STORE   x0, g_snap_open
        b       Lm_arg_next
521:    mov     x0, x22                         // --type TEXT (snapshot: type in the editor)
        CSTR    x1, "--type"
        bl      _strcmp
        cbnz    w0, 522f
        bl      Lm_value
        STORE   x0, g_snap_type
        b       Lm_arg_next
522:    mov     x0, x22                         // --save (snapshot: ⌘S after --type)
        CSTR    x1, "--save"
        bl      _strcmp
        cbnz    w0, 52f
        mov     x9, #1
        STORE   x9, g_snap_save
        b       Lm_arg_next
52:     mov     x0, x22                         // --init (self-test: Initialize Repository)
        CSTR    x1, "--init"
        bl      _strcmp
        cbnz    w0, 53f
        LOAD    x9, g_auto
        orr     x9, x9, #4
        STORE   x9, g_auto
        b       Lm_arg_next
53:     mov     x0, x22                         // --update-test FEED_URL (self-test, update.s)
        CSTR    x1, "--update-test"
        bl      _strcmp
        cbnz    w0, 54f
        bl      Lm_value
        STORE   x0, _g_upd_test
        b       Lm_arg_next
54:     mov     x0, x22                         // --resolve-remote SPEC (self-test)
        CSTR    x1, "--resolve-remote"
        bl      _strcmp
        cbnz    w0, 540f
        bl      Lm_value
        STORE   x0, g_resolve_test
        b       Lm_arg_next
540:    mov     x0, x22                         // --pick-test HOST[:FOLDER] OUT.png (remote.s)
        CSTR    x1, "--pick-test"
        bl      _strcmp
        cbnz    w0, 541f
        bl      Lm_value
        STORE   x0, g_pk_test
        bl      Lm_value
        STORE   x0, g_pk_test_png
        b       Lm_arg_next
541:    mov     x0, x22                         // --exclude PATH (tests: uncheck it)
        CSTR    x1, "--exclude"
        bl      _strcmp
        cbnz    w0, 55f
        bl      Lm_value
        STORE   x0, g_snap_exclude
        b       Lm_arg_next
55:     mov     x0, x22                         // --switch BRANCH (self-test)
        CSTR    x1, "--switch"
        bl      _strcmp
        cbnz    w0, 56f
        bl      Lm_value
        STORE   x0, g_snap_switch
        b       Lm_auto_action
56:     mov     x0, x22                         // --new-branch NAME (self-test)
        CSTR    x1, "--new-branch"
        bl      _strcmp
        cbnz    w0, 57f
        bl      Lm_value
        STORE   x0, g_snap_newbranch
        b       Lm_auto_action
57:     mov     x0, x22                         // --discard PATH (self-test)
        CSTR    x1, "--discard"
        bl      _strcmp
        cbnz    w0, 58f
        bl      Lm_value
        STORE   x0, g_snap_discard
        b       Lm_auto_action
58:     mov     x0, x22                         // --fetch (self-test)
        CSTR    x1, "--fetch"
        bl      _strcmp
        cbnz    w0, 5f
        mov     x9, #1
        STORE   x9, g_snap_fetch
Lm_auto_action:                                 // (a headless self-test)
        LOAD    x9, g_auto
        orr     x9, x9, #8
        STORE   x9, g_auto
        b       Lm_arg_next
5:      mov     x0, x22
        CSTR    x1, "-psn_"                     // Finder's process serial number
        mov     x2, #5
        bl      _strncmp
        cbz     w0, Lm_arg_next
        STORE   x22, g_repo_arg
Lm_arg_next:
        add     x21, x21, #1
        b       Lm_arg
Lm_value:                                       // x0 = next argv entry (or 0)
        add     x21, x21, #1
        mov     x0, #0
        cmp     x21, x19
        b.hs    1f
        ldr     x0, [x20, x21, lsl #3]
1:      ret
Lm_arg_done:
        bl      _ssh_init                       // this Plumb's ssh sockets (git.s)

        // every git we start: never take optional locks (we poll often),
        // never prompt on a terminal, treat paths literally
        CSTR    x0, "GIT_OPTIONAL_LOCKS"
        CSTR    x1, "0"
        mov     w2, #1
        bl      _setenv
        CSTR    x0, "GIT_TERMINAL_PROMPT"
        CSTR    x1, "0"
        mov     w2, #1
        bl      _setenv
        CSTR    x0, "GIT_LITERAL_PATHSPECS"
        CSTR    x1, "1"
        mov     w2, #1
        bl      _setenv
        // gh (GitHub Actions panel): no update notices, never prompt, and find
        // Homebrew's gh even when Finder started us with a minimal PATH
        CSTR    x0, "GH_NO_UPDATE_NOTIFIER"
        CSTR    x1, "1"
        mov     w2, #1
        bl      _setenv
        CSTR    x0, "GH_PROMPT_DISABLED"
        CSTR    x1, "1"
        mov     w2, #1
        bl      _setenv
        CSTR    x0, "GH_SPINNER_DISABLED"
        CSTR    x1, "1"
        mov     w2, #1
        bl      _setenv
        ZBUF    0
        CSTR    x0, "PATH"
        bl      _getenv
        mov     x1, x0
        cbnz    x1, 1f
        CSTR    x1, "/usr/bin:/bin:/usr/sbin:/sbin"
1:      mov     x0, sp
        bl      _buf_puts
        mov     x0, sp
        CSTR    x1, ":/opt/homebrew/bin:/usr/local/bin"
        bl      _buf_puts
        mov     x0, sp
        bl      _buf_terminate
        mov     x1, x0
        CSTR    x0, "PATH"
        mov     w2, #1
        bl      _setenv
        mov     x0, sp
        bl      _buf_free
        LOAD    x9, g_snapshot                  // snapshot tests: gh runs synchronously
        cmp     x9, #0
        cset    x9, ne
        STORE   x9, _g_ac_sync

        LOAD    x0, g_mdtest
        cbz     x0, 1f
        bl      _md_test_mode                   // does not return

1:      CLS     x0, NSApplication
        MSG     "sharedApplication"
        STORE   x0, g_app
        bl      _is_test_mode                   // tests: no Dock icon
        LOAD    x9, g_tabstest
        orr     x0, x0, x9
        cmp     x0, #0
        cset    x2, ne                          // 0 regular, 1 accessory
        LOAD    x0, g_app
        MSG     "setActivationPolicy:"
        bl      _dock_icon
        LOAD    x9, g_dark                      // forced appearance (1 dark, 2 light)
        cbz     x9, 2f
        EXTERN  x2, _NSAppearanceNameDarkAqua
        cmp     x9, #1
        b.eq    11f
        EXTERN  x2, _NSAppearanceNameAqua
11:     CLS     x0, NSAppearance
        MSG     "appearanceNamed:"
        mov     x2, x0
        LOAD    x0, g_app
        MSG     "setAppearance:"
2:      bl      _make_controller
        bl      _build_menu
        bl      _theme_init
        bl      _tab_state_init
        LOAD    x9, g_resolve_test              // self-test: Open Remote's lookup
        cbz     x9, Lm_noresolve
        bl      _resolve_test
Lm_noresolve:
        LOAD    x9, g_pk_test                   // self-test: the Open Remote window
        cbz     x9, Lm_nopick
        bl      _remote_pick
        b       5f
Lm_nopick:
        LOAD    x9, _g_upd_test                 // self-test: no window, just the update
        cbz     x9, 0f
        bl      _upd_test_start
        b       5f
0:      bl      _is_test_mode
        cbnz    x0, 6f
        bl      _session_restore                // last session's tabs (or a folder picker)
        LOAD    x9, g_tabstest
        cbz     x9, 7f
        bl      _tabs_test_start                // self-test: drive the tabs, then quit
        b       5f
7:      bl      _upd_launch                     // updates: the daily check (update.s)
        bl      _fetch_launch                   // fetching every 3 minutes
        LOAD    x0, g_app
        mov     x2, #1
        MSG     "activateIgnoringOtherApps:"
        b       5f
6:      bl      _open_repo                      // tests: one tab, nothing saved
        bl      _git_root
        mov     x1, #-1
        bl      _tab_new
        LOAD    x0, g_open_norepo
        bl      _tab_set_norepo
        LOAD    x9, g_auto                      // --init: as if Initialize Repository
        tbz     x9, #2, 61f                     // was clicked
        bl      _m_init_repo
        LOAD    x9, g_norepo
        cbz     x9, 61f
        CSTR    x0, "self-test: git init failed"
        bl      _puts
        mov     w0, #1
        bl      _exit
61:     mov     x0, #1
        bl      _refresh
        bl      _test_exclude                   // --exclude PATH
        LOAD    x0, g_snapshot
        cbz     x0, 3f
        bl      _snapshot_mode                  // does not return
3:      bl      _start_watch
        LOAD    x9, g_watchlog
        cbnz    x9, 5f                          // self-test: headless, just watch
        bl      _auto_start                     // self-test: no window, just the event loop
5:      LOAD    x0, g_app
        MSG     "run"
        mov     x0, #0
        LEAVE

// ==================================================================== setup

// The controller: one runtime-built class that is the app delegate, the
// table's data source + delegate, the split view delegate and the target
// of every button / menu item.
        .p2align 2
_make_controller:
        ENTER
        CLS     x0, NSObject
        CSTR    x1, "PlumbController"
        mov     x2, #0
        bl      _objc_allocateClassPair
        mov     x20, x0
        METHOD  "numberOfRowsInTableView:", _m_num_rows, "q@:@"
        METHOD  "tableView:objectValueForTableColumn:row:", _m_cell_value, "@@:@@q"
        METHOD  "tableViewSelectionDidChange:", _m_sel_changed, "v@:@"
        METHOD  "splitView:shouldAdjustSizeOfSubview:", _m_split_adjust, "B@:@@"
        METHOD  "splitViewDidResizeSubviews:", _m_split_resized, "v@:@"
        METHOD  "applicationShouldTerminateAfterLastWindowClosed:", _m_yes, "B@:@"
        METHOD  "applicationDidBecomeActive:", _m_refresh, "v@:@"
        METHOD  "refresh:", _m_refresh, "v@:@"
        METHOD  "commit:", _m_commit, "v@:@"
        METHOD  "push:", _m_push, "v@:@"
        METHOD  "togglePreview:", _m_toggle_preview, "v@:@"
        METHOD  "bgCommit:", _m_bg_commit, "v@:@"
        METHOD  "bgPush:", _m_bg_push, "v@:@"
        METHOD  "opDone:", _m_op_done, "v@:@"
        METHOD  "bgPublish:", _m_bg_publish, "v@:@"
        METHOD  "bgPull:", _m_bg_pull, "v@:@"
        METHOD  "bgSync:", _m_bg_sync, "v@:@"
        METHOD  "bgSwitch:", _m_bg_switch, "v@:@"
        METHOD  "pull:", _m_pull, "v@:@"
        METHOD  "pushOnly:", _m_push_only, "v@:@"
        METHOD  "fetch:", _m_fetch, "v@:@"
        METHOD  "fetchBg:", _m_fetch_bg, "v@:@"
        METHOD  "fetchDone:", _m_fetch_done, "v@:@"
        METHOD  "fetchTick:", _m_fetch_tick, "v@:@"
        METHOD  "branchMenu:", _m_branch_menu, "v@:@"
        METHOD  "branchPick:", _m_branch_pick, "v@:@"
        METHOD  "newBranch:", _m_new_branch, "v@:@"
        METHOD  "tableView:setObjectValue:forTableColumn:row:", _m_set_cell, "v@:@@@q"
        METHOD  "fileOpen:", _m_file_open, "v@:@"
        METHOD  "fileDiscard:", _m_file_discard, "v@:@"
        METHOD  "fileCheckAll:", _m_file_check_all, "v@:@"
        METHOD  "fileUncheckAll:", _m_file_uncheck_all, "v@:@"
        METHOD  "fileReveal:", _m_file_reveal, "v@:@"
        METHOD  "openRemote:", _m_open_remote, "v@:@"
        METHOD  "remotePoll:", _m_remote_poll, "v@:@"
        METHOD  "remotePollBg:", _m_remote_poll_bg, "v@:@"
        METHOD  "remotePolled:", _m_remote_polled, "v@:@"
        METHOD  "initRepo:", _m_init_repo, "v@:@"
        METHOD  "showExplorer:", _m_show_explorer, "v@:@"
        METHOD  "showSCM:", _m_show_scm, "v@:@"
        METHOD  "saveFile:", _m_save_file, "v@:@"
        METHOD  "togglePreviewMD:", _m_md_preview, "v@:@"
        METHOD  "applicationShouldTerminate:", _m_should_terminate, "Q@:@"
        METHOD  "observeValueForKeyPath:ofObject:change:context:", _m_appearance_changed, "v@:@@@^v"
        mov     x0, x20                         // + the GitHub Actions outline (actions.s)
        bl      _ac_register
        mov     x0, x20                         // + window tabs and the session (tabs.s)
        bl      _tabs_register
        mov     x0, x20                         // + updates (update.s)
        bl      _upd_register
        mov     x0, x20
        bl      _objc_registerClassPair
        mov     x0, x20
        MSG     "new"
        STORE   x0, g_ctl
        mov     x2, x0
        LOAD    x0, g_app
        MSG     "setDelegate:"
        LOAD    x0, g_app                       // KVO: light/dark switches
        LOAD    x2, g_ctl
        NSSTR   x3, "effectiveAppearance"
        mov     x4, #0
        mov     x5, #0
        MSG     "addObserver:forKeyPath:options:context:"
        LEAVE

        .p2align 2
_build_menu:
        ENTER   16
        CLS     x0, NSMenu
        MSG     "new"
        mov     x19, x0                         // menu bar
        CLS     x0, NSMenuItem                  // app menu
        MSG     "new"
        mov     x20, x0
        mov     x0, x19
        mov     x2, x20
        MSG     "addItem:"
        CLS     x0, NSMenu
        MSG     "new"
        mov     x21, x0
        mov     x0, x20
        mov     x2, x21
        MSG     "setSubmenu:"
        MENUITEM x21, "About Plumb", "orderFrontStandardAboutPanel:", ""   // (the version)
        mov     x0, x21                         // Check for Updates… (update.s)
        bl      _upd_menu
        CLS     x0, NSMenuItem
        MSG     "separatorItem"
        mov     x2, x0
        mov     x0, x21
        MSG     "addItem:"
        mov     w9, #13                         // "Commit  ⌘Return" (Return = new line in the box)
        strh    w9, [sp]
        CLS     x0, NSString
        mov     x2, sp
        mov     x3, #1
        MSG     "stringWithCharacters:length:"
        mov     x4, x0
        mov     x0, x21
        NSSTR   x2, "Commit"
        SEL     x3, "commit:"
        MSG     "addItemWithTitle:action:keyEquivalent:"
        MENUITEM x21, "Refresh", "refresh:", "r"
        CLS     x0, NSMenuItem
        MSG     "separatorItem"
        mov     x2, x0
        mov     x0, x21
        MSG     "addItem:"
        MENUITEM x21, "Quit Plumb", "terminate:", "q"
        CLS     x0, NSMenuItem                  // File menu: tabs
        MSG     "new"
        mov     x20, x0
        mov     x0, x19
        mov     x2, x20
        MSG     "addItem:"
        CLS     x0, NSMenu
        MSG     "alloc"
        NSSTR   x2, "File"
        MSG     "initWithTitle:"
        mov     x21, x0
        mov     x0, x20
        mov     x2, x21
        MSG     "setSubmenu:"
        MENUITEM x21, "New Tab", "newTab:", "t"
        USTR    "Open Folder…"                  // (NSSTR is ASCII only)
        mov     x22, x0
        mov     x0, x21
        mov     x2, x22
        SEL     x3, "newTab:"
        NSSTR   x4, "o"
        MSG     "addItemWithTitle:action:keyEquivalent:"
        USTR    "Open Remote…"                  // a folder on an ssh host
        mov     x2, x0
        mov     x0, x21
        SEL     x3, "openRemote:"
        NSSTR   x4, "O"
        MSG     "addItemWithTitle:action:keyEquivalent:"
        CLS     x0, NSMenuItem
        MSG     "separatorItem"
        mov     x2, x0
        mov     x0, x21
        MSG     "addItem:"
        MENUITEM x21, "Save", "saveFile:", "s"
        CLS     x0, NSMenuItem
        MSG     "separatorItem"
        mov     x2, x0
        mov     x0, x21
        MSG     "addItem:"
        MENUITEM x21, "Close Tab", "closeTab:", "w"
        MENUITEM x21, "Close Window", "performClose:", "W"
        CLS     x0, NSMenuItem                  // Edit menu (copy/paste in the message box)
        MSG     "new"
        mov     x20, x0
        mov     x0, x19
        mov     x2, x20
        MSG     "addItem:"
        CLS     x0, NSMenu
        MSG     "alloc"
        NSSTR   x2, "Edit"
        MSG     "initWithTitle:"
        mov     x21, x0
        mov     x0, x20
        mov     x2, x21
        MSG     "setSubmenu:"
        MENUITEM x21, "Undo", "undo:", "z"
        MENUITEM x21, "Redo", "redo:", "Z"
        CLS     x0, NSMenuItem
        MSG     "separatorItem"
        mov     x2, x0
        mov     x0, x21
        MSG     "addItem:"
        MENUITEM x21, "Cut", "cut:", "x"
        MENUITEM x21, "Copy", "copy:", "c"
        MENUITEM x21, "Paste", "paste:", "v"
        MENUITEM x21, "Select All", "selectAll:", "a"
        CLS     x0, NSMenuItem                  // find bar (editor, diff, logs)
        MSG     "separatorItem"
        mov     x2, x0
        mov     x0, x21
        MSG     "addItem:"
        USTR    "Find…"
        mov     x2, x0
        mov     x0, x21
        SEL     x3, "performTextFinderAction:"
        NSSTR   x4, "f"
        MSG     "addItemWithTitle:action:keyEquivalent:"
        mov     x2, #1                          // NSTextFinderActionShowFindInterface
        MSG     "setTag:"
        MENUITEM x21, "Find Next", "performTextFinderAction:", "g"
        mov     x2, #2                          // NSTextFinderActionNextMatch
        MSG     "setTag:"
        MENUITEM x21, "Find Previous", "performTextFinderAction:", "G"
        mov     x2, #3                          // NSTextFinderActionPreviousMatch
        MSG     "setTag:"
        CLS     x0, NSMenuItem                  // View menu: the sidebar
        MSG     "new"
        mov     x20, x0
        mov     x0, x19
        mov     x2, x20
        MSG     "addItem:"
        CLS     x0, NSMenu
        MSG     "alloc"
        NSSTR   x2, "View"
        MSG     "initWithTitle:"
        mov     x21, x0
        mov     x0, x20
        mov     x2, x21
        MSG     "setSubmenu:"
        MENUITEM x21, "Explorer", "showExplorer:", "E"
        MENUITEM x21, "Source Control", "showSCM:", "g"
        mov     x2, #0x60000                    // control | shift
        MSG     "setKeyEquivalentModifierMask:"
        CLS     x0, NSMenuItem
        MSG     "separatorItem"
        mov     x2, x0
        mov     x0, x21
        MSG     "addItem:"
        MENUITEM x21, "Markdown Preview", "togglePreviewMD:", "V"
        CLS     x0, NSMenuItem                  // Repository menu
        MSG     "new"
        mov     x20, x0
        mov     x0, x19
        mov     x2, x20
        MSG     "addItem:"
        CLS     x0, NSMenu
        MSG     "alloc"
        NSSTR   x2, "Repository"
        MSG     "initWithTitle:"
        mov     x21, x0
        mov     x0, x20
        mov     x2, x21
        MSG     "setSubmenu:"
        MENUITEM x21, "Pull", "pull:", "P"
        MENUITEM x21, "Push", "pushOnly:", "p"
        MENUITEM x21, "Fetch", "fetch:", "T"
        CLS     x0, NSMenuItem
        MSG     "separatorItem"
        mov     x2, x0
        mov     x0, x21
        MSG     "addItem:"
        USTR    "Switch Branch…"
        mov     x2, x0
        mov     x0, x21
        SEL     x3, "branchMenu:"
        NSSTR   x4, "b"
        MSG     "addItemWithTitle:action:keyEquivalent:"
        USTR    "New Branch…"
        mov     x2, x0
        mov     x0, x21
        SEL     x3, "newBranch:"
        NSSTR   x4, "N"
        MSG     "addItemWithTitle:action:keyEquivalent:"
        CLS     x0, NSMenuItem                  // Window menu
        MSG     "new"
        mov     x20, x0
        mov     x0, x19
        mov     x2, x20
        MSG     "addItem:"
        CLS     x0, NSMenu
        MSG     "alloc"
        NSSTR   x2, "Window"
        MSG     "initWithTitle:"
        mov     x21, x0
        mov     x0, x20
        mov     x2, x21
        MSG     "setSubmenu:"
        MENUITEM x21, "Minimize", "performMiniaturize:", "m"
        MENUITEM x21, "Zoom", "performZoom:", ""
        CLS     x0, NSMenuItem
        MSG     "separatorItem"
        mov     x2, x0
        mov     x0, x21
        MSG     "addItem:"
        mov     w9, #9                          // ⌃⇧⇥ / ⌃⇥ (tabs.s's key monitor does the
        strh    w9, [sp]                        // work; ⇧⌘[ and ⇧⌘] too)
        CLS     x0, NSString
        mov     x2, sp
        mov     x3, #1
        MSG     "stringWithCharacters:length:"
        mov     x22, x0
        mov     x0, x21
        NSSTR   x2, "Show Previous Tab"
        SEL     x3, "previousTab:"
        mov     x4, x22
        MSG     "addItemWithTitle:action:keyEquivalent:"
        mov     x2, #0x60000                    // control | shift
        MSG     "setKeyEquivalentModifierMask:"
        mov     x0, x21
        NSSTR   x2, "Show Next Tab"
        SEL     x3, "nextTab:"
        mov     x4, x22
        MSG     "addItemWithTitle:action:keyEquivalent:"
        mov     x2, #0x40000                    // control
        MSG     "setKeyEquivalentModifierMask:"
        LOAD    x0, g_app
        mov     x2, x21
        MSG     "setWindowsMenu:"
        CLS     x0, NSMenuItem                  // Help menu: the shortcuts popover
        MSG     "new"
        mov     x20, x0
        mov     x0, x19
        mov     x2, x20
        MSG     "addItem:"
        CLS     x0, NSMenu
        MSG     "alloc"
        NSSTR   x2, "Help"
        MSG     "initWithTitle:"
        mov     x21, x0
        mov     x0, x20
        mov     x2, x21
        MSG     "setSubmenu:"
        MENUITEM x21, "Keyboard Shortcuts", "gaShowHelp:", "?"
        LOAD    x0, g_app
        mov     x2, x21
        MSG     "setHelpMenu:"
        LOAD    x0, g_app
        mov     x2, x19
        MSG     "setMainMenu:"
        LEAVE

// Colors (light/dark aware), fonts and text attribute dictionaries.
        .p2align 2
_theme_init:
        ENTER   16
        EXTERN  x0, _NSAppearanceNameAqua
        str     x0, [sp]
        EXTERN  x0, _NSAppearanceNameDarkAqua
        str     x0, [sp, #8]
        CLS     x0, NSArray
        mov     x2, sp
        mov     x3, #2
        MSG     "arrayWithObjects:count:"
        MSG     "retain"
        STORE   x0, g_appearance_names
        // one dynamic NSColor per entry of the block table
        mov     x19, #0
        ADDR    x20, l_color_blocks
        ADDR    x21, _g_colors
1:      mov     x9, #40
        madd    x3, x19, x9, x20                // &block[i]
        mov     x2, #0
        CLS     x0, NSColor
        MSG     "colorWithName:dynamicProvider:"
        MSG     "retain"
        str     x0, [x21, x19, lsl #3]
        add     x19, x19, #1
        cmp     x19, #COL_COUNT
        b.lo    1b
        CLS     x0, NSColor
        MSG     "labelColor"
        str     x0, [x21, #(COL_TEXT * 8)]
        CLS     x0, NSColor
        MSG     "secondaryLabelColor"
        str     x0, [x21, #(COL_DIM * 8)]
        // fonts
        CLS     x0, NSFont
        FLOAT   d0, 12
        movi    d1, #0                          // NSFontWeightRegular
        MSG     "monospacedSystemFontOfSize:weight:"
        MSG     "retain"
        STORE   x0, _g_mono_font
        CLS     x0, NSDictionary                // width of one monospace character
        LOAD    x2, _g_mono_font
        EXTERN  x3, _NSFontAttributeName
        MSG     "dictionaryWithObject:forKey:"
        mov     x2, x0
        NSSTR   x0, "0"
        MSG     "sizeWithAttributes:"
        ADDR    x9, _g_char_w
        str     d0, [x9]
        // attribute dictionaries for the file list and messages
        CLS     x0, NSFont
        FLOAT   d0, 13
        MSG     "systemFontOfSize:"
        mov     x19, x0
        mov     x0, x19
        COLOR   x1, COL_TEXT
        bl      _attrs
        STORE   x0, g_attr_name
        mov     x0, x19
        COLOR   x1, COL_DIM
        bl      _attrs
        STORE   x0, g_attr_msg
        mov     x0, x19
        COLOR   x1, COL_DIM
        bl      _attrs
        mov     x20, x0
        STORE   x20, g_attr_name_del            // deleted files: dim + strikethrough
        CLS     x0, NSNumber
        mov     x2, #1
        MSG     "numberWithInteger:"
        mov     x2, x0
        EXTERN  x3, _NSStrikethroughStyleAttributeName
        mov     x0, x20
        MSG     "setObject:forKey:"
        CLS     x0, NSFont
        FLOAT   d0, 11
        MSG     "systemFontOfSize:"
        COLOR   x1, COL_DIM
        bl      _attrs
        STORE   x0, g_attr_dir
        CLS     x0, NSFont
        FLOAT   d0, 12
        MSG     "boldSystemFontOfSize:"
        mov     x19, x0
        mov     x0, x19
        COLOR   x1, COL_ST_M
        bl      _attrs
        STORE   x0, g_attr_st_m
        mov     x0, x19
        COLOR   x1, COL_ST_A
        bl      _attrs
        STORE   x0, g_attr_st_a
        mov     x0, x19
        COLOR   x1, COL_ST_D
        bl      _attrs
        STORE   x0, g_attr_st_d
        mov     x0, x19
        COLOR   x1, COL_ST_C
        bl      _attrs
        STORE   x0, g_attr_st_c
        LEAVE

// NSMutableDictionary *attrs(NSFont *font, NSColor *color)   (retained)
        .globl  _attrs
        .p2align 2
_attrs:
        ENTER
        mov     x19, x0
        mov     x20, x1
        CLS     x0, NSMutableDictionary
        MSG     "new"
        mov     x21, x0
        mov     x2, x19
        EXTERN  x3, _NSFontAttributeName
        MSG     "setObject:forKey:"
        mov     x0, x21
        mov     x2, x20
        EXTERN  x3, _NSForegroundColorAttributeName
        MSG     "setObject:forKey:"
        mov     x0, x21
        LEAVE

// Dynamic color provider. Each entry of l_color_blocks is a global block
// literal followed by two packed 0xRRGGBBAA colors (light, dark); AppKit
// calls this with the appearance it is drawing for.
// NSColor *dyn_color_invoke(block *self, NSAppearance *appearance)
        .p2align 2
_dyn_color_invoke:
        ENTER
        mov     x19, x0
        mov     x20, x1
        LOAD    x9, g_last_appearance           // same appearance as last call?
        cmp     x9, x20
        b.ne    1f
        LOAD    x21, g_last_dark
        b       2f
1:      mov     x0, x20
        LOAD    x2, g_appearance_names
        MSG     "bestMatchFromAppearancesWithNames:"
        EXTERN  x2, _NSAppearanceNameDarkAqua
        MSG     "isEqualToString:"
        and     x21, x0, #1
        STORE   x20, g_last_appearance
        STORE   x21, g_last_dark
2:      ldp     w9, w10, [x19, #32]             // light, dark
        cmp     x21, #0
        csel    w9, w9, w10, eq
        mov     w10, #255
        ucvtf   d4, w10
        ubfx    w10, w9, #24, #8
        ucvtf   d0, w10
        fdiv    d0, d0, d4
        ubfx    w10, w9, #16, #8
        ucvtf   d1, w10
        fdiv    d1, d1, d4
        ubfx    w10, w9, #8, #8
        ucvtf   d2, w10
        fdiv    d2, d2, d4
        and     w10, w9, #0xff
        ucvtf   d3, w10
        fdiv    d3, d3, d4
        CLS     x0, NSColor
        MSG     "colorWithSRGBRed:green:blue:alpha:"
        LEAVE

// u64 is_dark(void)       1 if the app currently uses a dark appearance
        .p2align 2
_is_dark:
        ENTER
        LOAD    x0, g_app
        MSG     "effectiveAppearance"
        LOAD    x2, g_appearance_names
        MSG     "bestMatchFromAppearancesWithNames:"
        EXTERN  x2, _NSAppearanceNameDarkAqua
        MSG     "isEqualToString:"
        and     x0, x0, #1
        LEAVE

// Pick the folder (test modes): command-line dir, or a folder picker. Its
// repository's root, or (no repository) the folder itself, g_open_norepo = 1.
// Exits if it isn't a folder.
        .p2align 2
_open_repo:
        ENTER   32
        ZBUF    0
        LOAD    x19, g_repo_arg
        cbnz    x19, 1f
        LOAD    x9, g_snapshot
        CSTR    x19, "."
        cbnz    x9, 1f
        bl      _choose_folder
        mov     x19, x0
        cbnz    x19, 1f
        mov     w0, #0
        bl      _exit
1:      mov     x0, x19
        mov     x1, sp
        bl      _resolve_folder
        tbnz    x0, #63, Lor_bad
        STORE   x0, g_open_norepo
        ldr     x0, [sp]
        bl      _git_set_root
        mov     x0, sp
        bl      _buf_free
        LEAVE
Lor_bad:
        bl      _is_test_mode
        cbz     x0, 2f
        CSTR    x0, "plumb: not a folder"
        bl      _puts
        mov     w0, #1
        bl      _exit
2:      CLS     x0, NSAlert
        MSG     "new"
        mov     x20, x0
        NSSTR   x2, "Folder not found"
        MSG     "setMessageText:"
        mov     x0, x19
        bl      _nsstr_utf8
        mov     x2, x0
        mov     x0, x20
        MSG     "setInformativeText:"
        mov     x0, x20
        MSG     "runModal"
        mov     w0, #1
        bl      _exit

// const char *choose_folder(void)       NSOpenPanel; 0 if cancelled
        .globl  _choose_folder
        .p2align 2
_choose_folder:
        ENTER
        LOAD    x0, g_app
        mov     x2, #1
        MSG     "activateIgnoringOtherApps:"
        CLS     x0, NSOpenPanel
        MSG     "openPanel"
        mov     x19, x0
        mov     x2, #1
        MSG     "setCanChooseDirectories:"
        mov     x0, x19
        mov     x2, #0
        MSG     "setCanChooseFiles:"
        mov     x0, x19
        NSSTR   x2, "Choose a git repository, or a folder to start one in"
        MSG     "setMessage:"
        mov     x0, x19
        NSSTR   x2, "Open"
        MSG     "setPrompt:"
        mov     x0, x19
        MSG     "runModal"
        cmp     x0, #1                          // NSModalResponseOK
        b.ne    1f
        mov     x0, x19
        MSG     "URL"
        MSG     "fileSystemRepresentation"
        LEAVE
1:      mov     x0, #0
        LEAVE

// i64 resolve_folder(const char *path, buf *out)    what a tab for path shows:
//   0  a git work tree, out = its root
//   1  a folder that isn't in one (yet), out = its real path
//  -1  not a folder
        .globl  _resolve_folder
        .p2align 2
_resolve_folder:
        ENTER   1184                            // [sp] real path   [sp + 1024] struct stat
        mov     x19, x0
        mov     x20, x1
        mov     x0, x19                         // "ssh://…" (a remote tab, as saved):
        bl      _is_remote_root                 // as it is, without asking the host
        cbz     x0, 0f
        mov     x0, x20
        bl      _buf_clear
        mov     x0, x20
        mov     x1, x19
        bl      _buf_puts
        mov     x0, x20
        bl      _buf_terminate
        mov     x0, #0
        LEAVE
0:      mov     x0, x19
        mov     x1, x20
        bl      _git_toplevel
        cbnz    x0, 1f
        mov     x0, #0
        LEAVE
1:      mov     x0, x20
        bl      _buf_clear
        mov     x0, x19
        mov     x1, sp
        bl      _realpath$DARWIN_EXTSN
        cbz     x0, 8f
        mov     x0, sp
        add     x1, sp, #1024
        bl      _stat
        cbnz    w0, 8f
        ldrh    w9, [sp, #1028]                 // st_mode
        and     w9, w9, #0xf000
        cmp     w9, #0x4000                     // S_IFDIR
        b.ne    8f
        mov     x0, x20
        mov     x1, sp
        bl      _buf_puts
        mov     x0, x20
        bl      _buf_terminate
        mov     x0, #1
        LEAVE
8:      mov     x0, #-1
        LEAVE

// ==================================================================== window

        .p2align 2
// The one window (tabs.s adds the tab strip and shows a tab's view tree in it)
        .globl  _make_window
        .p2align 2
_make_window:
        ENTER
        CLS     x0, NSWindow                    // our own tabs, not AppKit's window tabs
        mov     x2, #0
        MSG     "setAllowsAutomaticWindowTabbing:"
        CLS     x0, NSWindow
        MSG     "alloc"
        RECT    0, 0, 1100, 720
        mov     x2, #15                         // titled|closable|miniaturizable|resizable
        mov     x3, #2                          // buffered
        mov     x4, #0
        MSG     "initWithContentRect:styleMask:backing:defer:"
        mov     x19, x0
        STORE   x19, g_window
        LOAD    x2, g_ctl                       // windowShouldClose: (tabs.s)
        MSG     "setDelegate:"
        mov     x0, x19                         // closing it quits; the session still
        mov     x2, #0                          // needs it then
        MSG     "setReleasedWhenClosed:"
        mov     x0, x19
        mov     x2, #2                          // NSWindowTabbingModeDisallowed
        MSG     "setTabbingMode:"
        mov     x0, x19
        NSSTR   x2, "Plumb"
        MSG     "setTitle:"
        SIZE    WIN_MIN_W, WIN_MIN_H
        mov     x0, x19
        MSG     "setContentMinSize:"
        mov     x0, x19
        MSG     "center"
        LEAVE

// A tab's view tree: the activity bar and the left | right split in a root
// view (g_tab_root) that tabs.s makes the window's content view while the
// tab is shown. The sidebar holds three views (Source Control, Initialize
// Repository, Explorer) and the right pane two (diff / log, editor);
// mode_apply shows the ones that fit.
        .globl  _build_window
        .p2align 2
_build_window:
        ENTER
        CLS     x0, NSView
        MSG     "alloc"
        RECT    0, 0, 1100, 720
        MSG     "initWithFrame:"
        mov     x20, x0
        STORE   x20, g_tab_root
        mov     x2, #18
        MSG     "setAutoresizingMask:"

        CLS     x0, NSSplitView                 // left | right
        MSG     "alloc"
        RECT    0, 0, 1100, 720
        MSG     "initWithFrame:"
        mov     x21, x0
        STORE   x21, g_main_split
        mov     x2, #1
        MSG     "setVertical:"
        mov     x0, x21
        mov     x2, #2                          // thin divider
        MSG     "setDividerStyle:"
        mov     x0, x21
        LOAD    x2, g_ctl
        MSG     "setDelegate:"
        mov     x0, x21
        mov     x2, #18                         // width + height sizable
        MSG     "setAutoresizingMask:"
        mov     x0, x20
        mov     x2, x21
        MSG     "addSubview:"
        CLS     x0, NSView
        MSG     "alloc"
        RECT    0, 0, 300, 720
        MSG     "initWithFrame:"
        mov     x22, x0
        STORE   x22, g_left
        CLS     x0, NSView
        MSG     "alloc"
        RECT    301, 0, 799, 720
        MSG     "initWithFrame:"
        mov     x23, x0
        mov     x0, x21
        mov     x2, x22
        MSG     "addSubview:"
        mov     x0, x21
        mov     x2, x23
        MSG     "addSubview:"
        mov     x0, x21
        MSG     "adjustSubviews"
        mov     x0, x21
        FLOAT   d0, 300
        mov     x2, #0
        MSG     "setPosition:ofDividerAtIndex:"
        mov     x0, x22                         // the sidebar's views
        bl      _fill_view
        STORE   x0, g_scm_view
        mov     x0, x22
        bl      _fill_view
        STORE   x0, g_init_view
        mov     x0, x22
        bl      _fill_view
        STORE   x0, g_ex_side
        mov     x0, x23                         // the right pane's
        bl      _fill_view
        STORE   x0, g_right_scm
        mov     x0, x23
        bl      _fill_view
        STORE   x0, g_right_ed
        LOAD    x0, g_scm_view
        bl      _build_left
        LOAD    x0, g_init_view
        bl      _build_init
        LOAD    x0, g_right_scm
        bl      _build_right
        bl      _git_root
        mov     x2, x0
        LOAD    x0, g_ex_side
        LOAD    x1, g_right_ed
        mov     x3, #1
        bl      _ex_new
        STORE   x0, g_explorer
        mov     x0, x20                         // the activity bar, left of the split
        bl      _build_activity
        LOAD    x0, g_main_split
        RECT    ACT_W, 0, (1100 - ACT_W), 720
        MSG     "setFrame:"
        bl      _mode_apply
        LEAVE

// NSView *fill_view(NSView *parent)     a view as big as parent, resizing with it
        .p2align 2
_fill_view:
        ENTER   32
        mov     x19, x0
        MSG     "bounds"
        stp     d0, d1, [sp]
        stp     d2, d3, [sp, #16]
        CLS     x0, NSView
        MSG     "alloc"
        ldp     d0, d1, [sp]
        ldp     d2, d3, [sp, #16]
        MSG     "initWithFrame:"
        mov     x20, x0
        mov     x2, #18
        MSG     "setAutoresizingMask:"
        mov     x0, x19
        mov     x2, x20
        MSG     "addSubview:"
        mov     x0, x20
        LEAVE

// build_activity(NSView *root)     the activity bar: Source Control, Explorer
        .p2align 2
_build_activity:
        ENTER
        mov     x19, x0
        CLS     x0, NSView
        MSG     "alloc"
        RECT    0, 0, ACT_W, 720
        MSG     "initWithFrame:"
        mov     x20, x0
        mov     x1, x19
        mov     x2, #20                         // full height, at the left
        RECT    0, 0, ACT_W, 720
        bl      _place
        CLS     x0, NSBox                       // a line along its right edge
        MSG     "alloc"
        RECT    0, 0, 1, 720
        MSG     "initWithFrame:"
        mov     x21, x0
        mov     x2, #2                          // NSBoxSeparator
        MSG     "setBoxType:"
        mov     x0, x21
        mov     x1, x20
        mov     x2, #17
        RECT    (ACT_W - 1), 0, 1, 720
        bl      _place
        USTR    "Source Control (⌃⇧G)"
        mov     x2, x0
        mov     x0, x20
        NSSTR   x1, "arrow.triangle.branch"
        SEL     x3, "showSCM:"
        mov     x4, #676
        bl      _act_button
        STORE   x0, g_act_scm
        USTR    "Explorer (⇧⌘E)"
        mov     x2, x0
        mov     x0, x20
        NSSTR   x1, "doc.on.doc"
        SEL     x3, "showExplorer:"
        mov     x4, #632
        bl      _act_button
        STORE   x0, g_act_ex
        CLS     x0, NSBox                       // the mark next to the shown one
        MSG     "alloc"
        RECT    0, 0, 2, 28
        MSG     "initWithFrame:"
        mov     x21, x0
        STORE   x21, g_act_mark
        mov     x2, #4                          // NSBoxCustom
        MSG     "setBoxType:"
        mov     x0, x21
        mov     x2, #0                          // NSNoTitle
        MSG     "setTitlePosition:"
        mov     x0, x21
        movi    d0, #0
        MSG     "setBorderWidth:"
        CLS     x0, NSColor
        MSG     "controlAccentColor"
        mov     x2, x0
        mov     x0, x21
        MSG     "setFillColor:"
        mov     x0, x21
        mov     x1, x20
        mov     x2, #8
        RECT    0, 678, 2, 28
        bl      _place
        LEAVE

// NSButton *act_button(NSView *bar, NSString *symbol, NSString *tip, SEL action, u64 y)
        .p2align 2
_act_button:
        ENTER
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        mov     x23, x4
        CLS     x0, NSImage
        mov     x2, x20
        mov     x3, x21
        MSG     "imageWithSystemSymbolName:accessibilityDescription:"
        mov     x24, x0
        CLS     x0, NSImageSymbolConfiguration
        FLOAT   d0, 18
        movi    d1, #0
        MSG     "configurationWithPointSize:weight:"
        mov     x2, x0
        mov     x0, x24
        MSG     "imageWithSymbolConfiguration:"
        cbz     x0, 1f
        mov     x24, x0
1:      mov     x2, x24
        LOAD    x3, g_ctl
        mov     x4, x22
        CLS     x0, NSButton
        MSG     "buttonWithImage:target:action:"
        mov     x24, x0
        mov     x2, #0
        MSG     "setBordered:"
        mov     x0, x24
        mov     x2, x21
        MSG     "setToolTip:"
        FLOAT   d0, 6
        ucvtf   d1, x23
        FLOAT   d2, 32
        FLOAT   d3, 32
        mov     x0, x24
        mov     x1, x19
        mov     x2, #8                          // stick to the top
        bl      _place
        mov     x0, x24
        LEAVE

// mode_apply()     show the sidebar (and right pane) for g_mode / g_norepo
        .globl  _mode_apply
        .p2align 2
_mode_apply:
        ENTER
        LOAD    x19, g_mode                     // 1: Explorer
        LOAD    x20, g_norepo
        orr     x2, x19, x20                    // Source Control: a repository's
        LOAD    x0, g_scm_view
        MSG     "setHidden:"
        eor     x9, x20, #1                     // or Initialize Repository
        orr     x2, x19, x9
        LOAD    x0, g_init_view
        MSG     "setHidden:"
        eor     x2, x19, #1
        LOAD    x0, g_ex_side
        MSG     "setHidden:"
        mov     x2, x19
        LOAD    x0, g_right_scm
        MSG     "setHidden:"
        eor     x2, x19, #1
        LOAD    x0, g_right_ed
        MSG     "setHidden:"
        LOAD    x21, g_act_scm                  // the shown one's button stands out
        LOAD    x22, g_act_ex
        cbz     x19, 1f
        mov     x21, x22
        LOAD    x22, g_act_scm
1:      CLS     x0, NSColor
        MSG     "labelColor"
        mov     x2, x0
        mov     x0, x21
        MSG     "setContentTintColor:"
        CLS     x0, NSColor
        MSG     "tertiaryLabelColor"
        mov     x2, x0
        mov     x0, x22
        MSG     "setContentTintColor:"
        mov     x0, x21
        MSG     "frame"
        FLOAT   d4, 2
        fadd    d1, d1, d4
        movi    d0, #0
        LOAD    x0, g_act_mark
        MSG     "setFrameOrigin:"
        LOAD    x0, g_explorer
        mov     x1, x19
        bl      _ex_show
        LEAVE

// NSView *default_focus()      where typing goes in the shown sidebar
        .globl  _default_focus
        .p2align 2
_default_focus:
        LOAD    x9, g_mode
        cbz     x9, 1f
        LOAD    x0, g_explorer
        b       _ex_focus_view
1:      LOAD    x0, g_msg_field
        LOAD    x9, g_norepo
        cbz     x9, 2f
        LOAD    x0, g_init_btn
2:      ret

// - showExplorer: / showSCM:      the activity bar, ⇧⌘E / ⌃⇧G
        .p2align 2
_m_show_explorer:
        mov     x0, #1
        b       _set_mode
        .p2align 2
_m_show_scm:
        mov     x0, #0
        b       _set_mode

// set_mode(u64 mode)     0 Source Control, 1 Explorer
        .p2align 2
_set_mode:
        ENTER
        mov     x19, x0
        LOAD    x9, g_tab_root
        cbz     x9, 9f
        STORE   x19, g_mode
        bl      _mode_apply
        bl      _default_focus
        mov     x2, x0
        LOAD    x0, g_window
        MSG     "makeFirstResponder:"
        bl      _session_save
9:      LEAVE

// tab_set_norepo(u64 flag)     the active tab's folder isn't a git repository
// (1), or is one (0)
        .globl  _tab_set_norepo
        .p2align 2
_tab_set_norepo:
        ENTER
        mov     x19, x0
        STORE   x19, g_norepo
        bl      _git_root
        mov     x1, x0
        eor     x2, x19, #1
        LOAD    x0, g_explorer
        bl      _ex_set_root
        bl      _remote_gate                    // a remote host that hasn't answered
        eor     x1, x0, #1                      // yet: the Explorer waits for it
        LOAD    x0, g_explorer
        bl      _ex_hold
        cbz     x19, 1f
        USTR    "This folder isn't a git repository yet."
        bl      _make_message
        bl      _set_content
1:      bl      _mode_apply
        LEAVE

// build_init(pane)      Source Control for a folder without a repository
        .p2align 2
_build_init:
        ENTER
        mov     x19, x0
        NSSTR   x0, "SOURCE CONTROL"
        mov     x1, #11
        mov     x2, #1
        bl      _make_label
        mov     x20, x0
        COLOR   x2, COL_DIM
        MSG     "setTextColor:"
        mov     x0, x20
        mov     x1, x19
        mov     x2, #10
        RECT    14, 694, 272, 16
        bl      _place
        USTR    "The folder currently open doesn't have a Git repository. You can initialize a repository, which will enable source control features powered by Git."
        mov     x2, x0
        CLS     x0, NSTextField
        MSG     "wrappingLabelWithString:"
        mov     x20, x0
        CLS     x0, NSFont
        FLOAT   d0, 12
        MSG     "systemFontOfSize:"
        mov     x2, x0
        mov     x0, x20
        MSG     "setFont:"
        mov     x0, x20
        mov     x1, x19
        mov     x2, #10
        RECT    14, 610, 272, 72
        bl      _place
        USTR    "Initialize Repository"
        mov     x2, x0
        LOAD    x3, g_ctl
        SEL     x4, "initRepo:"
        CLS     x0, NSButton
        MSG     "buttonWithTitle:target:action:"
        mov     x20, x0
        STORE   x20, g_init_btn
        CLS     x0, NSColor
        MSG     "controlAccentColor"
        mov     x2, x0
        mov     x0, x20
        MSG     "setBezelColor:"
        mov     x0, x20
        mov     x1, x19
        mov     x2, #10
        RECT    12, 570, 276, 32
        bl      _place
        LEAVE

// - initRepo:      Initialize Repository: git init, then it's a repository
        .p2align 2
_m_init_repo:
        ENTER   32
        LOAD    x9, g_norepo
        cbz     x9, 9f
        LOAD    x9, g_busy
        cbnz    x9, 9f
        ZBUF    0
        mov     x0, sp
        bl      _git_init
        cbz     x0, 2f
        bl      _is_test_mode                   // failed: say why
        cbz     x0, 1f
        ldr     x0, [sp]
        cbz     x0, 8f
        bl      _puts
        b       8f
1:      ldp     x0, x1, [sp]
        bl      _nsstr_bytes
        mov     x20, x0
        USTR    "Couldn't initialize a repository."
        mov     x1, x20
        bl      _show_alert
        b       8f
2:      bl      _git_root                       // a remote root stays as it is
        bl      _is_remote_root
        cbnz    x0, 3f
        mov     x0, sp                          // its root (git resolves symlinks)
        bl      _buf_clear
        bl      _git_root
        mov     x1, sp
        bl      _git_toplevel
        cbnz    x0, 3f
        bl      _git_root
        ldr     x1, [sp]
        bl      _strcmp
        cbz     w0, 3f
        ldr     x0, [sp]
        bl      _git_set_root
        bl      _tab_root_changed
3:      mov     x0, #0
        bl      _tab_set_norepo
        LOAD    x0, g_window
        LOAD    x2, g_msg_field
        MSG     "makeFirstResponder:"
        mov     x0, #1
        bl      _refresh
        USTR    "✓ Initialized a git repository"
        mov     x1, #COL_OK
        bl      _set_status
        bl      _session_save
8:      mov     x0, sp
        bl      _buf_free
9:      LEAVE

// - saveFile:      ⌘S: the editor's file
        .p2align 2
_m_save_file:
        ENTER
        LOAD    x0, g_explorer
        bl      _ex_save
        LEAVE

// - (NSApplicationTerminateReply)applicationShouldTerminate:    unsaved edits?
        .p2align 2
_m_should_terminate:
        ENTER
        bl      _ex_confirm_all                 // 1 = NSTerminateNow, 0 = Cancel
        LEAVE

// view *place(view, parent, autoresizingMask, d0-d3 = frame)
        .globl  _place
        .p2align 2
_place:
        ENTER
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        MSG     "setFrame:"
        mov     x0, x19
        mov     x2, x21
        MSG     "setAutoresizingMask:"
        mov     x0, x20
        mov     x2, x19
        MSG     "addSubview:"
        mov     x0, x19
        LEAVE

// NSTextField *make_label(NSString *text, u64 size, u64 bold)
        .globl  _make_label
        .p2align 2
_make_label:
        ENTER
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        CLS     x0, NSTextField
        mov     x2, x19
        MSG     "labelWithString:"
        mov     x22, x0
        ucvtf   d0, x20
        CLS     x0, NSFont
        cbz     x21, 1f
        MSG     "boldSystemFontOfSize:"
        b       2f
1:      MSG     "systemFontOfSize:"
2:      mov     x2, x0
        mov     x0, x22
        MSG     "setFont:"
        mov     x0, x22
        mov     x2, #4                          // truncate tail
        MSG     "setLineBreakMode:"
        mov     x0, x22
        LEAVE

// Autoresizing masks: 1 MinX, 2 Width, 4 MaxX, 8 MinY, 16 Height, 32 MaxY
// (y grows upward, so "stick to the top" = flexible MinY = 8).
        .p2align 2
_build_left:
        ENTER
        mov     x19, x0
        NSSTR   x2, ""                          // the branch: click to switch
        LOAD    x3, g_ctl
        SEL     x4, "branchMenu:"
        CLS     x0, NSButton
        MSG     "buttonWithTitle:target:action:"
        mov     x20, x0
        STORE   x20, g_branch_lbl
        mov     x2, #0
        MSG     "setBordered:"
        mov     x0, x20
        mov     x2, #0                          // NSTextAlignmentLeft
        MSG     "setAlignment:"
        CLS     x0, NSFont
        FLOAT   d0, 13
        MSG     "boldSystemFontOfSize:"
        mov     x2, x0
        mov     x0, x20
        MSG     "setFont:"
        mov     x0, x20
        MSG     "cell"
        mov     x2, #4                          // long names end in "…"
        MSG     "setLineBreakMode:"
        USTR    "Switch to another branch, or create one (⌘B)"
        mov     x2, x0
        mov     x0, x20
        MSG     "setToolTip:"
        mov     x0, x20
        mov     x1, x19
        mov     x2, #10
        RECT    14, 688, 272, 20
        bl      _place

        mov     x0, x19                         // commit message (+ its grip)
        bl      _make_msg_box

        USTR    "✓ Commit"
        mov     x2, x0
        LOAD    x3, g_ctl
        SEL     x4, "commit:"
        CLS     x0, NSButton
        MSG     "buttonWithTitle:target:action:"
        mov     x20, x0
        STORE   x20, g_commit_btn
        CLS     x0, NSColor
        MSG     "controlAccentColor"
        mov     x2, x0
        mov     x0, x20
        MSG     "setBezelColor:"
        mov     x0, x20
        mov     x1, x19
        mov     x2, #14                         // grows with the sidebar (+ right margin)
        RECT    8, (MSG_Y - 40), 140, 32
        bl      _place

        USTR    "↑ Push"
        mov     x2, x0
        LOAD    x3, g_ctl
        SEL     x4, "push:"
        CLS     x0, NSButton
        MSG     "buttonWithTitle:target:action:"
        STORE   x0, g_push_btn
        mov     x1, x19
        mov     x2, #11                         // grows with the sidebar (+ left margin)
        RECT    152, (MSG_Y - 40), 140, 32
        bl      _place

        NSSTR   x0, "CHANGES"
        mov     x1, #11
        mov     x2, #1
        bl      _make_label
        mov     x20, x0
        STORE   x20, g_changes_lbl
        COLOR   x2, COL_DIM
        MSG     "setTextColor:"
        mov     x0, x20
        mov     x1, x19
        mov     x2, #10
        RECT    14, (MSG_Y - 66), 272, 16
        bl      _place

        CLS     x0, NSSplitView                 // file list above, GitHub Actions below
        MSG     "alloc"
        RECT    0, 32, 300, (MSG_Y - 70 - 32)
        MSG     "initWithFrame:"
        mov     x20, x0
        STORE   x20, g_left_split
        mov     x2, #0                          // stacked
        MSG     "setVertical:"
        mov     x0, x20
        mov     x2, #2                          // thin divider
        MSG     "setDividerStyle:"
        mov     x0, x20                         // the file list keeps its height when
        LOAD    x2, g_ctl                       // the window (or tab bar) resizes it
        MSG     "setDelegate:"
        mov     x0, x20
        mov     x1, x19
        mov     x2, #18
        RECT    0, 32, 300, (MSG_Y - 70 - 32)
        bl      _place
        bl      _build_table
        mov     x2, x0
        mov     x0, x20
        MSG     "addSubview:"
        CLS     x0, NSView
        MSG     "alloc"
        RECT    0, 0, 300, 250
        MSG     "initWithFrame:"
        mov     x21, x0
        mov     x0, x20
        mov     x2, x21
        MSG     "addSubview:"
        mov     x0, x20
        MSG     "adjustSubviews"
        mov     x0, x20
        FLOAT   d0, 290
        mov     x2, #0
        MSG     "setPosition:ofDividerAtIndex:"
        mov     x0, x21
        LOAD    x1, g_ctl
        bl      _ac_build

        NSSTR   x0, ""                          // status line at the bottom
        mov     x1, #11
        mov     x2, #0
        bl      _make_label
        STORE   x0, g_status_lbl
        mov     x1, x19
        mov     x2, #34
        RECT    14, 8, 272, 18
        bl      _place
        LEAVE

// ------------------------------------------------------------ message box
//
// AppKit's multi-line text control is an NSTextView inside an NSScrollView
// (NSTextField is for single lines). AppKit has no resize grip for it, unlike
// a web <textarea>, so PlumbGrip draws one in the lower-right corner and
// changes the box's height when dragged; the buttons, CHANGES and the file
// list / Actions split move down (or up) to make room.
//
// The box (g_msg_scroll) is an NSBox; the scroll view sits in it above a
// GRIP_STRIP-high strip, and the grip in that strip. Nothing else covers the
// grip, so its resize cursor wins (over the text's I-beam, or the scroller's
// arrow when the scroller covered that corner).

// make_msg_box(pane)
        .p2align 2
_make_msg_box:
        ENTER
        mov     x19, x0
        CLS     x0, NSBox                       // the box: border, background
        MSG     "alloc"
        RECT    0, 0, 276, MSG_H
        MSG     "initWithFrame:"
        mov     x25, x0
        STORE   x25, g_msg_scroll
        mov     x2, #4                          // NSBoxCustom
        MSG     "setBoxType:"
        mov     x0, x25
        mov     x2, #0                          // NSNoTitle
        MSG     "setTitlePosition:"
        mov     x0, x25
        fmov    d0, #1.0
        MSG     "setBorderWidth:"
        mov     x0, x25
        fmov    d0, #4.0
        MSG     "setCornerRadius:"
        mov     x0, x25
        movi    d0, #0
        movi    d1, #0
        MSG     "setContentViewMargins:"
        CLS     x0, NSColor
        MSG     "tertiaryLabelColor"
        mov     x2, x0
        mov     x0, x25
        MSG     "setBorderColor:"
        CLS     x0, NSColor
        MSG     "textBackgroundColor"
        mov     x2, x0
        mov     x0, x25
        MSG     "setFillColor:"
        CLS     x0, NSTextView
        MSG     "scrollableTextView"            // scroll view + text view, wired up
        mov     x20, x0
        mov     x2, #0                          // the box draws border and background
        MSG     "setBorderType:"
        mov     x0, x20
        mov     x2, #0
        MSG     "setDrawsBackground:"
        mov     x0, x20
        mov     x2, #1
        MSG     "setAutohidesScrollers:"
        mov     x0, x20
        MSG     "documentView"
        mov     x21, x0
        STORE   x21, g_msg_field
        mov     x2, #0
        MSG     "setDrawsBackground:"
        mov     x0, x25                         // in the box, above the grip's strip
        MSG     "contentView"
        mov     x26, x0
        MSG     "bounds"
        fmov    d4, #1.0
        fadd    d0, d0, d4
        FLOAT   d4, (GRIP_STRIP + 1)            // (the grip ends at GRIP_STRIP + 1)
        fadd    d1, d1, d4
        fmov    d4, #2.0
        fsub    d2, d2, d4
        FLOAT   d4, (GRIP_STRIP + 2)
        fsub    d3, d3, d4
        mov     x0, x20
        mov     x1, x26
        mov     x2, #18
        bl      _place
        CLS     x0, NSFont
        FLOAT   d0, 13
        MSG     "systemFontOfSize:"
        mov     x22, x0
        mov     x2, x22
        mov     x0, x21
        MSG     "setFont:"
        mov     x0, x21
        mov     x2, #0
        MSG     "setRichText:"
        mov     x0, x21
        mov     x2, #1
        MSG     "setAllowsUndo:"
        mov     x0, x21                         // a commit message is not prose:
        mov     x2, #0                          // no smart quotes, dashes or autocorrect
        MSG     "setAutomaticQuoteSubstitutionEnabled:"
        mov     x0, x21
        mov     x2, #0
        MSG     "setAutomaticDashSubstitutionEnabled:"
        mov     x0, x21
        mov     x2, #0
        MSG     "setAutomaticTextReplacementEnabled:"
        mov     x0, x21
        mov     x2, #0
        MSG     "setAutomaticSpellingCorrectionEnabled:"
        mov     x0, x21
        SIZE    1, 4
        MSG     "setTextContainerInset:"
        mov     x0, x21                         // placeholder: NSTextView has one, but
        SEL     x2, "setPlaceholderAttributedString:"   // not in the public headers
        MSG     "respondsToSelector:"
        cbz     x0, 1f
        CLS     x0, NSColor
        MSG     "placeholderTextColor"
        mov     x1, x0
        mov     x0, x22
        bl      _attrs
        mov     x23, x0
        USTR    "Message (⌘Return to commit)"
        mov     x24, x0
        CLS     x0, NSAttributedString
        MSG     "alloc"
        mov     x2, x24
        mov     x3, x23
        MSG     "initWithString:attributes:"
        mov     x2, x0
        mov     x0, x21
        MSG     "setPlaceholderAttributedString:"
1:      mov     x0, x25
        mov     x1, x19
        mov     x2, #10                         // width + stick to the top
        RECT    12, MSG_Y, 276, MSG_H
        bl      _place

        bl      _grip_class                     // the grip, on top of the box's corner
        MSG     "alloc"
        RECT    0, 0, 12, 12
        MSG     "initWithFrame:"
        mov     x20, x0
        STORE   x20, g_grip
        mov     x1, x19
        mov     x2, #9                          // stick to the right and the top
        RECT    0, 0, 12, 12
        bl      _place
        bl      _msg_place_grip
        CLS     x0, NSTrackingArea              // cursorUpdate: while the mouse is over it
        MSG     "alloc"
        movi    d0, #0
        movi    d1, #0
        movi    d2, #0
        movi    d3, #0
        mov     x2, #0x224                      // cursorUpdate | activeInKeyWindow | inVisibleRect
        mov     x3, x20
        mov     x4, #0
        MSG     "initWithRect:options:owner:userInfo:"
        mov     x21, x0
        mov     x0, x20
        mov     x2, x21
        MSG     "addTrackingArea:"
        mov     x0, x21
        MSG     "release"
        LOAD    x9, g_grip_cursor
        cbnz    x9, 4f
        CLS     x0, NSCursor                    // up/down resize cursor (macOS 15+ API,
        SEL     x2, "frameResizeCursorFromPosition:inDirections:"   // else the old one)
        MSG     "respondsToSelector:"
        cbz     x0, 2f
        CLS     x0, NSCursor
        mov     x2, #4                          // NSCursorFrameResizePositionBottom
        mov     x3, #3                          // NSCursorFrameResizeDirectionsAll
        MSG     "frameResizeCursorFromPosition:inDirections:"
        b       3f
2:      CLS     x0, NSCursor
        MSG     "resizeUpDownCursor"
3:      MSG     "retain"
        STORE   x0, g_grip_cursor
4:      LEAVE

// Class PlumbGrip : NSView
        .p2align 2
_grip_class:
        ENTER
        LOAD    x0, g_grip_cls                  // one class for every tab's grip
        cbnz    x0, 9f
        CLS     x0, NSView
        CSTR    x1, "PlumbGrip"
        mov     x2, #0
        bl      _objc_allocateClassPair
        mov     x20, x0
        METHOD  "drawRect:", _m_grip_draw, "v@:{CGRect={CGPoint=dd}{CGSize=dd}}"
        METHOD  "mouseDown:", _m_grip_down, "v@:@"
        METHOD  "mouseDragged:", _m_grip_drag, "v@:@"
        METHOD  "mouseUp:", _m_grip_up, "v@:@"
        METHOD  "cursorUpdate:", _m_grip_cursor, "v@:@"
        METHOD  "resetCursorRects", _m_grip_rects, "v@:"
        METHOD  "acceptsFirstMouse:", _m_yes, "B@:@"
        mov     x0, x20
        bl      _objc_registerClassPair
        STORE   x20, g_grip_cls
        mov     x0, x20
9:      LEAVE

// Two short diagonals, like the corner of a text area.
        .p2align 2
_m_grip_draw:
        ENTER
        COLOR   x0, COL_DIM
        MSG     "set"
        RECT    3, 1, 11, 9                     // from (3,1) to (11,9)
        CLS     x0, NSBezierPath
        MSG     "strokeLineFromPoint:toPoint:"
        RECT    7, 1, 11, 5
        CLS     x0, NSBezierPath
        MSG     "strokeLineFromPoint:toPoint:"
        LEAVE

// - resetCursorRects: the resize cursor over all of it
        .p2align 2
_m_grip_rects:
        ENTER
        mov     x19, x0
        MSG     "bounds"
        LOAD    x2, g_grip_cursor
        mov     x0, x19
        MSG     "addCursorRect:cursor:"
        LEAVE

        .p2align 2
_m_grip_cursor:
        LOAD    x0, g_grip_cursor
        SEL     x1, "set"
        b       _objc_msgSend

// mouseDown: remember where the drag starts; a double-click resets the height.
        .p2align 2
_m_grip_down:
        ENTER
        mov     x19, x2
        mov     x0, x19
        MSG     "clickCount"
        cmp     x0, #2
        b.lo    1f
        FLOAT   d0, MSG_H
        bl      _msg_set_height
        bl      _session_save
        b       9f
1:      mov     x0, x19
        MSG     "locationInWindow"
        ADDR    x9, g_grip_y0
        str     d1, [x9]
        LOAD    x0, g_msg_scroll
        MSG     "frame"
        ADDR    x9, g_grip_h0
        str     d3, [x9]
9:      LEAVE

// mouseDragged: dragging down makes the box taller (window y grows upward).
        .p2align 2
_m_grip_drag:
        ENTER
        mov     x0, x2
        MSG     "locationInWindow"
        ADDR    x9, g_grip_y0
        ldr     d2, [x9]
        ADDR    x9, g_grip_h0
        ldr     d0, [x9]
        fsub    d2, d2, d1
        fadd    d0, d0, d2
        bl      _msg_set_height
        LOAD    x0, g_grip_cursor
        MSG     "set"
        LEAVE

        .p2align 2
_m_grip_up:
        b       _session_save                   // the height is part of the session

// msg_place_grip()       the grip sits just inside the box's lower-right corner
        .p2align 2
_msg_place_grip:
        ENTER
        LOAD    x0, g_msg_scroll
        MSG     "frame"
        fadd    d0, d0, d2
        FLOAT   d4, 13
        fsub    d0, d0, d4
        fmov    d4, #1.0
        fadd    d1, d1, d4
        FLOAT   d2, 12
        FLOAT   d3, 12
        LOAD    x0, g_grip
        MSG     "setFrame:"
        LEAVE

// msg_set_height(d0 = height)       (also used by tab_apply)
// Keeps the box's top where it is, clamps the height to [MSG_MIN, as much as
// leaves SPLIT_MIN for the split below], and moves everything below it.
        .p2align 2
_msg_set_height:
        ENTER   48
        str     d0, [sp, #32]
        LOAD    x0, g_msg_scroll
        MSG     "frame"
        stp     d0, d1, [sp]
        stp     d2, d3, [sp, #16]
        LOAD    x0, g_left_split
        MSG     "frame"                         // d3 = the split's height
        ldr     d4, [sp, #24]                   // the box's height now
        fadd    d5, d4, d3
        FLOAT   d6, SPLIT_MIN
        fsub    d5, d5, d6                      // tallest allowed
        FLOAT   d6, MSG_MIN
        fmax    d5, d5, d6
        ldr     d0, [sp, #32]
        frinta  d0, d0
        fmax    d0, d0, d6
        fmin    d0, d0, d5
        fsub    d7, d0, d4                      // how much taller (or shorter)
        fcmp    d7, #0.0
        b.eq    9f
        str     d0, [sp, #32]
        str     d7, [sp, #40]
        ldp     d0, d1, [sp]                    // same top, new height
        fadd    d1, d1, d4
        ldr     d3, [sp, #32]
        fsub    d1, d1, d3
        ldr     d2, [sp, #16]
        LOAD    x0, g_msg_scroll
        MSG     "setFrame:"
        bl      _msg_place_grip
        LOAD    x0, g_commit_btn
        ldr     d0, [sp, #40]
        bl      _move_down
        LOAD    x0, g_push_btn
        ldr     d0, [sp, #40]
        bl      _move_down
        LOAD    x0, g_changes_lbl
        ldr     d0, [sp, #40]
        bl      _move_down
        LOAD    x0, g_left_split                // the split gives up what the box gains
        MSG     "frame"
        ldr     d7, [sp, #40]
        fsub    d3, d3, d7
        LOAD    x0, g_left_split
        MSG     "setFrame:"
        bl      _win_min_size
9:      LEAVE

// win_min_size()     the window can't get so short that the active tab's
// file list / Actions split would vanish under its message box
        .globl  _win_min_size
        .p2align 2
_win_min_size:
        ENTER
        LOAD    x0, g_msg_scroll
        MSG     "frame"
        FLOAT   d1, MSG_H
        fsub    d1, d3, d1
        movi    d2, #0
        fmax    d1, d1, d2
        FLOAT   d2, WIN_MIN_H
        fadd    d1, d1, d2
        FLOAT   d0, WIN_MIN_W
        LOAD    x0, g_window
        MSG     "setContentMinSize:"
        LEAVE

// move_down(view, d0 = points)
        .p2align 2
_move_down:
        ENTER   16
        mov     x19, x0
        str     d0, [sp]
        MSG     "frame"
        ldr     d4, [sp]
        fsub    d1, d1, d4
        mov     x0, x19
        MSG     "setFrameOrigin:"
        LEAVE

        .p2align 2
_build_table:
        ENTER
        CLS     x0, NSScrollView
        MSG     "alloc"
        RECT    0, 0, 300, 550
        MSG     "initWithFrame:"
        mov     x19, x0
        mov     x2, #1
        MSG     "setHasVerticalScroller:"
        mov     x0, x19
        mov     x2, #0
        MSG     "setBorderType:"
        CLS     x0, NSTableView
        MSG     "alloc"
        RECT    0, 0, 300, 550
        MSG     "initWithFrame:"
        mov     x20, x0
        STORE   x20, g_table
        CLS     x0, NSTableColumn               // checkbox: commit this file?
        MSG     "alloc"
        NSSTR   x2, "chk"
        MSG     "initWithIdentifier:"
        mov     x23, x0
        STORE   x23, g_col_chk
        FLOAT   d0, 18
        MSG     "setWidth:"
        mov     x0, x23
        mov     x2, #0
        MSG     "setResizingMask:"
        CLS     x0, NSButtonCell
        MSG     "new"
        mov     x24, x0
        mov     x2, #3                          // NSButtonTypeSwitch
        MSG     "setButtonType:"
        mov     x0, x24
        NSSTR   x2, ""
        MSG     "setTitle:"
        mov     x0, x24
        mov     x2, #1                          // NSControlSizeSmall
        MSG     "setControlSize:"
        mov     x0, x23
        mov     x2, x24
        MSG     "setDataCell:"
        mov     x0, x20
        mov     x2, x23
        MSG     "addTableColumn:"
        CLS     x0, NSTableColumn
        MSG     "alloc"
        NSSTR   x2, "name"
        MSG     "initWithIdentifier:"
        mov     x21, x0
        FLOAT   d0, 232
        MSG     "setWidth:"
        mov     x0, x21
        mov     x2, #1                          // autoresizing
        MSG     "setResizingMask:"
        mov     x0, x21
        mov     x2, #0
        MSG     "setEditable:"
        CLS     x0, NSTableColumn
        MSG     "alloc"
        NSSTR   x2, "st"
        MSG     "initWithIdentifier:"
        mov     x22, x0
        STORE   x22, g_col_stat
        FLOAT   d0, 18
        MSG     "setWidth:"
        mov     x0, x22
        mov     x2, #0
        MSG     "setResizingMask:"
        mov     x0, x22
        mov     x2, #0
        MSG     "setEditable:"
        mov     x0, x20
        mov     x2, x21
        MSG     "addTableColumn:"
        mov     x0, x20
        mov     x2, x22
        MSG     "addTableColumn:"
        mov     x0, x20
        mov     x2, #0
        MSG     "setHeaderView:"
        mov     x0, x20
        FLOAT   d0, 20
        MSG     "setRowHeight:"
        mov     x0, x20
        mov     x2, #1                          // the name column (the only one that
        MSG     "setColumnAutoresizingStyle:"   // resizes) takes the slack
        CLS     x0, NSMenu                      // right-click menu
        MSG     "new"
        mov     x24, x0
        USTR    "Open in Editor"
        mov     x1, x0
        mov     x0, x24
        SEL     x2, "fileOpen:"
        bl      _menu_add
        USTR    "Discard Changes…"
        mov     x1, x0
        mov     x0, x24
        SEL     x2, "fileDiscard:"
        bl      _menu_add
        mov     x0, x24
        bl      _menu_sep
        NSSTR   x1, "Check All (commit every file)"
        mov     x0, x24
        SEL     x2, "fileCheckAll:"
        bl      _menu_add
        NSSTR   x1, "Uncheck All"
        mov     x0, x24
        SEL     x2, "fileUncheckAll:"
        bl      _menu_add
        mov     x0, x24
        bl      _menu_sep
        NSSTR   x1, "Reveal in Finder"
        mov     x0, x24
        SEL     x2, "fileReveal:"
        bl      _menu_add
        mov     x0, x20
        mov     x2, x24
        MSG     "setMenu:"
        mov     x0, x20
        mov     x2, #1                          // NSTableViewStyleFullWidth
        MSG     "setStyle:"
        mov     x0, x20
        LOAD    x2, g_ctl
        MSG     "setDataSource:"
        mov     x0, x20
        LOAD    x2, g_ctl
        MSG     "setDelegate:"
        mov     x0, x19
        mov     x2, x20
        MSG     "setDocumentView:"
        mov     x0, x19
        LEAVE

        .p2align 2
_build_right:
        ENTER
        mov     x19, x0
        NSSTR   x0, ""                          // file path
        mov     x1, #13
        mov     x2, #1
        bl      _make_label
        STORE   x0, g_path_lbl
        mov     x1, x19
        mov     x2, #10
        RECT    14, 688, 650, 20
        bl      _place

        NSSTR   x2, "Preview"                   // Markdown preview toggle
        LOAD    x3, g_ctl
        SEL     x4, "togglePreview:"
        CLS     x0, NSButton
        MSG     "buttonWithTitle:target:action:"
        mov     x20, x0
        STORE   x20, g_preview_btn
        mov     x2, #1                          // NSButtonTypePushOnPushOff
        MSG     "setButtonType:"
        mov     x0, x20
        mov     x2, #1
        MSG     "setHidden:"
        mov     x0, x20
        mov     x1, x19
        mov     x2, #9
        RECT    689, 683, 100, 30
        bl      _place

        CLS     x0, NSBox                       // separator line
        MSG     "alloc"
        RECT    0, 0, 100, 1
        MSG     "initWithFrame:"
        mov     x20, x0
        mov     x2, #2                          // NSBoxSeparator
        MSG     "setBoxType:"
        mov     x0, x20
        mov     x1, x19
        mov     x2, #10
        RECT    0, 676, 799, 1
        bl      _place

        CLS     x0, NSTextView                  // the diff / preview text view
        MSG     "scrollableTextView"
        mov     x20, x0
        MSG     "documentView"
        mov     x21, x0
        STORE   x21, g_text_view
        MSG     "layoutManager"                 // switch to TextKit 1 (NSTextBlock support)
        mov     x0, x21
        mov     x2, #0
        MSG     "setEditable:"
        mov     x0, x21
        mov     x2, #1
        MSG     "setSelectable:"
        mov     x0, x21                         // ⌘F: find in the diff / log
        mov     x2, #1
        MSG     "setUsesFindBar:"
        mov     x0, x21
        mov     x2, #1
        MSG     "setIncrementalSearchingEnabled:"
        mov     x0, x21
        SIZE    8, 10
        MSG     "setTextContainerInset:"
        mov     x0, x20
        mov     x2, #0
        MSG     "setBorderType:"
        mov     x0, x20
        mov     x1, x19
        mov     x2, #18
        RECT    0, 0, 799, 676
        bl      _place
        LEAVE

// ==================================================================== refresh

// void refresh(u64 force)
// Re-reads `git status`; rebuilds the list only if it changed. Then updates
// branch / diff base and re-renders the selected file if its diff changed.
        .globl  _refresh
        .p2align 2
_refresh:
        LOAD    x9, g_tab_root                  // no tab is active (one is closing)
        cbnz    x9, 1f
        ret
1:      ENTER   32
        mov     x19, x0
        bl      _remote_gate                    // a remote host that isn't reachable
        cbz     x0, Lrf_out                     // (yet): remote_poll refreshes later
        LOAD    x9, g_norepo                    // no repository: just the Explorer
        cbz     x9, 2f
        LOAD    x0, g_explorer
        bl      _ex_refresh
        LEAVE
2:      ZBUF    0
        mov     x0, sp
        bl      _git_status
        cbnz    x19, 1f
        mov     x0, sp
        ADDR    x1, g_status_raw
        bl      _buf_eq
        cbz     x0, 1f
        mov     x0, sp
        bl      _buf_free
        b       Lrf_rest
1:      ADDR    x0, g_status_raw                // adopt the new status
        bl      _buf_free
        ADDR    x9, g_status_raw
        ldp     x10, x11, [sp]
        stp     x10, x11, [x9]
        ldr     x10, [sp, #16]
        str     x10, [x9, #16]
        ADDR    x0, g_entries
        bl      _buf_clear
        ADDR    x0, g_status_raw
        ADDR    x1, g_entries
        bl      _git_parse_status
        STORE   x0, g_count
        LOAD    x0, g_explorer                  // the Explorer's colors
        ADDR    x1, g_entries
        bl      _ex_set_status
        bl      _rebuild_rows
        bl      _update_changes_label
        LOAD    x0, g_table
        MSG     "reloadData"
        bl      _restore_selection
        LOAD    x9, g_watchlog
        cbz     x9, Lrf_rest
        LOAD    x0, g_changes_lbl               // self-test: log list changes
        MSG     "stringValue"
        MSG     "UTF8String"
        bl      _puts
        mov     x0, #0
        bl      _fflush
Lrf_rest:
        bl      _update_branch
        bl      _update_base
        bl      _update_buttons
        bl      _show_selected
        LOAD    x0, g_explorer                  // new files, deleted ones, edits
        bl      _ex_refresh                     // made elsewhere
        LEAVE
Lrf_out:
        LEAVE

// Commit needs changes, Push something to send (git_can_push). A branch
// without an upstream gets Publish Branch instead. While a commit / push
// runs both stay off (set_busy); opDone refreshes after it.
        .p2align 2
_update_buttons:
        LOAD    x9, g_busy
        cbz     x9, 1f
        ret
1:      ENTER   32
        bl      _commit_count                   // the checked files
        cmp     x0, #0
        cset    x2, ne
        LOAD    x0, g_commit_btn
        MSG     "setEnabled:"
        ADDR    x0, g_counts
        bl      _git_can_push
        mov     x19, x0
        STORE   x19, g_push_kind
        cmp     x19, #0
        cset    x2, ne
        LOAD    x0, g_push_btn
        MSG     "setEnabled:"
        ZBUF    0                               // the title, with the counts
        mov     x21, #0                         // tooltip
        cmp     x19, #2
        b.hs    Lub_publish
        cbz     x19, Lub_push
        ADDR    x9, g_counts
        ldp     x22, x23, [x9]                  // ahead, behind
        cbz     x23, Lub_ahead
        cbz     x22, Lub_behind
        mov     x0, sp                          // both: "⇅ Sync ↓3 ↑2"
        CSTR    x1, "⇅ Sync ↓"
        bl      _buf_puts
        mov     x0, sp
        mov     x1, x23
        bl      _buf_put_dec
        mov     x0, sp
        CSTR    x1, " ↑"
        bl      _buf_puts
        mov     x0, sp
        mov     x1, x22
        bl      _buf_put_dec
        USTR    "Pull the remote's new commits, then push yours"
        mov     x21, x0
        b       Lub_set
Lub_behind:
        mov     x0, sp                          // "↓ Pull 3"
        CSTR    x1, "↓ Pull "
        bl      _buf_puts
        mov     x0, sp
        mov     x1, x23
        bl      _buf_put_dec
        USTR    "Get the remote's new commits (git pull)"
        mov     x21, x0
        b       Lub_set
Lub_ahead:
        mov     x0, sp                          // "↑ Push 2"
        CSTR    x1, "↑ Push "
        bl      _buf_puts
        mov     x0, sp
        mov     x1, x22
        bl      _buf_put_dec
        USTR    "Push your commits to the remote"
        mov     x21, x0
        b       Lub_set
Lub_publish:
        mov     x0, sp
        CSTR    x1, "☁︎ Publish Branch"
        bl      _buf_puts
        USTR    "Push this branch and track it (a new GitHub repository if there's no origin yet)"
        mov     x21, x0
        b       Lub_set
Lub_push:
        mov     x0, sp                          // nothing to push or pull
        CSTR    x1, "↑ Push"
        bl      _buf_puts
Lub_set:
        ldp     x0, x1, [sp]
        bl      _nsstr_bytes
        mov     x20, x0
        mov     x0, sp
        bl      _buf_free
        LOAD    x0, g_push_title                // changed?
        cbz     x0, 1f
        mov     x2, x20
        MSG     "isEqualToString:"
        tst     w0, #0xff
        b.ne    9f
1:      LOAD    x0, g_push_title
        bl      _objc_release
        mov     x0, x20
        bl      _objc_retain
        STORE   x0, g_push_title
        LOAD    x0, g_push_btn
        mov     x2, x20
        MSG     "setTitle:"
        LOAD    x0, g_push_btn
        mov     x2, x21
        MSG     "setToolTip:"
9:      LEAVE

// u64 commit_count()     the changed files that are checked (they get committed)
        .p2align 2
_commit_count:
        ENTER
        LOAD    x19, g_count
        LOAD    x0, g_excluded
        MSG     "count"                         // (only files still changed are in it)
        subs    x0, x19, x0
        csel    x0, x0, xzr, hs
        LEAVE

// Attributed strings for every row of the file list.
        .p2align 2
_rebuild_rows:
        ENTER   16
        LOAD    x0, g_names
        MSG     "release"
        LOAD    x0, g_codes
        MSG     "release"
        CLS     x0, NSMutableArray
        MSG     "new"
        STORE   x0, g_names
        CLS     x0, NSMutableArray
        MSG     "new"
        STORE   x0, g_codes
        LOAD    x0, g_checks                    // checkboxes: unchecked files stay
        MSG     "release"                       // unchecked while they're changed
        CLS     x0, NSMutableArray
        MSG     "new"
        STORE   x0, g_checks
        CLS     x0, NSMutableSet
        MSG     "new"
        mov     x28, x0                         // the unchecked ones still changed
        ADDR    x9, g_entries
        ldp     x19, x20, [x9]
        add     x20, x19, x20
Lrr_loop:
        cmp     x19, x20
        b.hs    Lrr_done
        ldr     x21, [x19]                      // path
        ldp     w22, w23, [x19, #8]             // length, status code
        add     x19, x19, #16
        mov     x0, x21                         // checked?
        mov     x1, x22
        bl      _nsstr_bytes
        mov     x24, x0
        LOAD    x0, g_excluded
        mov     x2, x24
        MSG     "containsObject:"
        and     x25, x0, #1
        cbz     x25, 1f
        mov     x0, x28
        mov     x2, x24
        MSG     "addObject:"
1:      eor     x2, x25, #1
        CLS     x0, NSNumber
        MSG     "numberWithBool:"
        mov     x2, x0
        LOAD    x0, g_checks
        MSG     "addObject:"
        mov     x24, x22                        // find the last '/'
1:      cbz     x24, 2f
        sub     x9, x24, #1
        ldrb    w10, [x21, x9]
        cmp     w10, #'/'
        b.eq    2f
        mov     x24, x9
        b       1b
2:      add     x0, x21, x24                    // file name
        sub     x1, x22, x24
        bl      _nsstr_bytes
        mov     x25, x0
        LOAD    x26, g_attr_name
        cmp     w23, #'D'
        b.ne    3f
        LOAD    x26, g_attr_name_del
3:      CLS     x0, NSMutableAttributedString
        MSG     "alloc"
        mov     x2, x25
        mov     x3, x26
        MSG     "initWithString:attributes:"
        mov     x26, x0
        cbz     x24, 4f
        mov     x0, x21                         // "  dir" in a dimmer, smaller font
        sub     x1, x24, #1
        bl      _nsstr_bytes
        mov     x2, x0
        NSSTR   x0, "  "
        MSG     "stringByAppendingString:"
        mov     x2, x0
        CLS     x0, NSAttributedString
        mov     x25, x2
        MSG     "alloc"
        mov     x2, x25
        LOAD    x3, g_attr_dir
        MSG     "initWithString:attributes:"
        mov     x27, x0
        mov     x0, x26
        mov     x2, x27
        MSG     "appendAttributedString:"
        MSGTO   x27, "release"
4:      LOAD    x0, g_names
        mov     x2, x26
        MSG     "addObject:"
        MSGTO   x26, "release"
        strb    w23, [sp]                       // status letter
        mov     x0, sp
        mov     x1, #1
        bl      _nsstr_bytes
        mov     x25, x0
        LOAD    x27, g_attr_st_m
        cmp     w23, #'D'
        b.ne    5f
        LOAD    x27, g_attr_st_d
5:      cmp     w23, #'A'
        b.eq    6f
        cmp     w23, #'U'
        b.ne    7f
6:      LOAD    x27, g_attr_st_a
7:      cmp     w23, #'C'
        b.ne    8f
        LOAD    x27, g_attr_st_c
8:      CLS     x0, NSAttributedString
        MSG     "alloc"
        mov     x2, x25
        mov     x3, x27
        MSG     "initWithString:attributes:"
        mov     x26, x0
        LOAD    x0, g_codes
        mov     x2, x26
        MSG     "addObject:"
        MSGTO   x26, "release"
        b       Lrr_loop
Lrr_done:
        LOAD    x0, g_excluded
        bl      _objc_release
        STORE   x28, g_excluded
        LEAVE

        .p2align 2
_update_changes_label:
        ENTER   32
        ZBUF    0
        mov     x0, sp
        CSTR    x1, "CHANGES   "
        bl      _buf_puts
        bl      _commit_count                   // "CHANGES   5 of 6" when some are
        LOAD    x9, g_count                     // unchecked
        cmp     x0, x9
        b.eq    1f
        mov     x1, x0
        mov     x0, sp
        bl      _buf_put_dec
        mov     x0, sp
        CSTR    x1, " of "
        bl      _buf_puts
1:      mov     x0, sp
        LOAD    x1, g_count
        bl      _buf_put_dec
        ldp     x0, x1, [sp]
        bl      _nsstr_bytes
        mov     x2, x0
        LOAD    x0, g_changes_lbl
        MSG     "setStringValue:"
        mov     x0, sp
        bl      _buf_free
        bl      _strip_layout                   // the tab's badge (tabs.s)
        LEAVE

        .p2align 2
_update_branch:
        ENTER   32
        ZBUF    0
        mov     x0, sp
        bl      _git_branch
        ldp     x0, x1, [sp]
        bl      _nsstr_bytes
        mov     x19, x0
        USTR    "⎇  "
        mov     x2, x19
        MSG     "stringByAppendingString:"
        mov     x19, x0
        USTR    "  ▾"                           // (a menu)
        mov     x2, x0
        mov     x0, x19
        MSG     "stringByAppendingString:"
        mov     x2, x0
        LOAD    x0, g_branch_lbl
        MSG     "setTitle:"
        ldp     x0, x1, [sp]                    // the Actions panel follows the branch
        bl      _ac_set_branch
        mov     x0, sp
        bl      _buf_free
        LEAVE

// Diff base: HEAD, or the empty tree in a repository without commits.
        .p2align 2
_update_base:
        ENTER
        ADDR    x0, g_base
        bl      _buf_clear
        bl      _git_has_head
        cbz     x0, 1f
        ADDR    x0, g_base
        CSTR    x1, "HEAD"
        bl      _buf_puts
        ADDR    x0, g_base
        bl      _buf_terminate
        LEAVE
1:      ADDR    x0, g_base
        bl      _git_empty_tree
        LEAVE

// Re-select the previously selected file (by path) after the list changed.
        .p2align 2
_restore_selection:
        ENTER
        LOAD    x19, g_sel_path
        cbz     x19, Lrs_none
        mov     x0, x19
        bl      _strlen
        mov     x20, x0
        ADDR    x9, g_entries
        ldp     x21, x22, [x9]
        add     x22, x21, x22
        mov     x23, #0                         // row
1:      cmp     x21, x22
        b.hs    Lrs_none
        ldr     w9, [x21, #8]
        cmp     x9, x20
        b.ne    2f
        ldr     x0, [x21]
        mov     x1, x19
        mov     x2, x20
        bl      _memcmp
        cbz     w0, 3f
2:      add     x21, x21, #16
        add     x23, x23, #1
        b       1b
3:      CLS     x0, NSIndexSet
        mov     x2, x23
        MSG     "indexSetWithIndex:"
        mov     x2, x0
        LOAD    x0, g_table
        mov     x3, #0
        MSG     "selectRowIndexes:byExtendingSelection:"
        LEAVE
Lrs_none:
        LOAD    x0, g_table
        mov     x2, #0
        MSG     "deselectAll:"
        LEAVE

// ==================================================================== content

// Show the selected file: its diff, or (for Markdown with Preview on) the
// rendered document. Skips work when nothing changed since last time.
        .globl  _show_selected
        .p2align 2
_show_selected:
        LOAD    x9, _g_right_actions            // the pane shows a GitHub Actions item
        LOAD    x10, g_norepo                   // (or no repository: tab_set_norepo's note)
        orr     x9, x9, x10
        cbz     x9, 1f
        ret
1:      ENTER   32
        bl      _remote_gate                    // (not while the host is unreachable)
        cbnz    x0, Lss_go
        LEAVE
Lss_go: ZBUF    0
        str     xzr, [sp, #24]                  // scroll-to-top flag
        LOAD    x0, g_table
        MSG     "selectedRow"
        mov     x19, x0
        tbnz    x19, #63, Lss_none
        LOAD    x9, g_count
        cmp     x19, x9
        b.hs    Lss_none
        ADDR    x9, g_entries
        ldr     x9, [x9]
        add     x20, x9, x19, lsl #4
        ldr     x21, [x20]                      // path
        ldp     w22, w23, [x20, #8]             // length, code
        LOAD    x24, g_sel_path                 // same file as before?
        cbz     x24, Lss_new
        mov     x0, x24
        bl      _strlen
        cmp     x0, x22
        b.ne    Lss_new
        mov     x0, x24
        mov     x1, x21
        mov     x2, x22
        bl      _memcmp
        cbz     w0, Lss_same
Lss_new:
        mov     x0, x24
        bl      _free
        mov     x0, x21
        mov     x1, x22
        bl      _strndup
        mov     x24, x0
        STORE   x24, g_sel_path
        mov     x9, #-1
        STORE   x9, g_view_mode                 // force a re-render
        mov     x9, #1
        str     x9, [sp, #24]
        mov     x0, x21
        mov     x1, x22
        bl      _nsstr_bytes
        mov     x2, x0
        LOAD    x0, g_path_lbl
        MSG     "setStringValue:"
Lss_same:
        STORE   x23, g_sel_code
        mov     x0, x24                         // Markdown (and still exists)?
        bl      _is_markdown
        mov     x25, x0
        cmp     w23, #'D'
        csel    x25, xzr, x25, eq
        cmp     x25, #0
        cset    x2, eq
        LOAD    x0, g_preview_btn
        MSG     "setHidden:"
        LOAD    x9, g_preview_on
        and     x26, x25, x9                    // 1 = preview mode
        cbnz    x26, 1f
        mov     x0, x24                         // diff vs. HEAD
        mov     x1, x23
        LOAD    x2, g_base
        mov     x3, sp
        bl      _git_diff_file
        b       2f
1:      mov     x0, x24                         // the Markdown source
        mov     x1, sp
        bl      _read_repo_file
2:      LOAD    x9, g_view_mode
        cmp     x9, x26
        b.ne    3f
        mov     x0, sp
        ADDR    x1, g_view_raw
        bl      _buf_eq
        cbz     x0, 3f
        mov     x0, sp                          // unchanged: nothing to do
        bl      _buf_free
        LEAVE
3:      ADDR    x0, g_view_raw
        bl      _buf_free
        ADDR    x9, g_view_raw
        ldp     x10, x11, [sp]
        stp     x10, x11, [x9]
        ldr     x10, [sp, #16]
        str     x10, [x9, #16]
        STORE   x26, g_view_mode
        cbnz    x26, 4f
        mov     x0, x24
        mov     x1, x23
        bl      _render_diff
        b       5f
4:      mov     x0, x24
        bl      _render_markdown
5:      bl      _set_content
        ldr     x9, [sp, #24]                   // newly selected file:
        cbz     x9, 6f
        LOAD    x9, g_view_mode                 //   diff -> jump to the first change
        cbnz    x9, 7f
        LOAD    x0, _g_first_change
        tbnz    x0, #63, 7f
        bl      _scroll_to_char
        LEAVE
7:      LOAD    x0, g_text_view                 //   otherwise -> top
        mov     x2, #0
        mov     x3, #0
        MSG     "scrollRangeToVisible:"
6:      LEAVE

// scroll_to_char(u64 utf16_index)   put that character's line near the top
        .globl  _scroll_to_char
        .p2align 2
_scroll_to_char:
        ENTER
        mov     x19, x0
        LOAD    x0, g_text_view
        MSG     "layoutManager"
        mov     x20, x0
        LOAD    x0, g_text_view
        MSG     "textContainer"
        mov     x21, x0
        LOAD    x0, g_text_view                 // lay out a screenful past the target,
        MSG     "textStorage"                   // so the view is tall enough to scroll there
        MSG     "length"
        mov     x9, #20000
        add     x3, x19, x9
        cmp     x3, x0
        csel    x3, x3, x0, lo
        mov     x2, #0
        mov     x0, x20
        MSG     "ensureLayoutForCharacterRange:"
        mov     x0, x20
        mov     x2, x19
        mov     x3, #1
        mov     x4, #0
        MSG     "glyphRangeForCharacterRange:actualCharacterRange:"
        mov     x2, x0                          // NSRange comes back in x0/x1
        mov     x3, x1
        mov     x4, x21
        mov     x0, x20
        MSG     "boundingRectForGlyphRange:inTextContainer:"
        FLOAT   d4, 90                          // a few lines of context above
        fsub    d1, d1, d4
        movi    d0, #0
        fmax    d1, d1, d0
        LOAD    x0, g_text_view
        MSG     "scrollPoint:"
        LEAVE
Lss_none:
        LOAD    x0, g_sel_path
        bl      _free
        STORE   xzr, g_sel_path
        ADDR    x0, g_view_raw
        bl      _buf_clear
        mov     x9, #2
        STORE   x9, g_view_mode
        LOAD    x0, g_path_lbl
        NSSTR   x2, ""
        MSG     "setStringValue:"
        LOAD    x0, g_preview_btn
        mov     x2, #1
        MSG     "setHidden:"
        LOAD    x9, g_count
        cbnz    x9, 1f
        USTR    "No changes — the working tree is clean."
        b       2f
1:      USTR    "Select a file on the left to see its changes."
2:      bl      _make_message
        bl      _set_content
        LEAVE

// NSAttributedString *render_diff(const char *path, u64 code)
        .p2align 2
_render_diff:
        ENTER   80
        ZBUF    0                               // text
        ZBUF    24                              // spans
        ZBUF    48                              // lines
        mov     x19, x0
        mov     x20, x1
        mov     x9, #-1
        STORE   x9, _g_first_change
        bl      _strlen
        mov     x1, x0
        mov     x0, x19
        bl      _syn_lang_for_path
        mov     x2, x0
        ADDR    x9, g_view_raw
        ldp     x0, x1, [x9]
        mov     x3, sp
        add     x4, sp, #24
        add     x5, sp, #48
        bl      _diff_build
        cbz     x0, 4f
        cmp     x0, #1
        b.ne    1f
        USTR    "Binary file — no text to show."
        b       3f
1:      cmp     x0, #3
        b.ne    2f
        USTR    "This change is too large to display."
        b       3f
2:      cmp     x20, #'U'
        b.ne    21f
        USTR    "Empty file."
        b       3f
21:     USTR    "No text changes (only file mode or metadata changed)."
3:      bl      _make_message
        b       5f
4:      mov     x0, sp
        add     x1, sp, #24
        add     x2, sp, #48
        bl      _diff_attributed
5:      mov     x21, x0
        mov     x0, sp
        bl      _buf_free
        add     x0, sp, #24
        bl      _buf_free
        add     x0, sp, #48
        bl      _buf_free
        mov     x0, x21
        LEAVE

// NSAttributedString *render_markdown(const char *path)
// The Markdown file the right pane shows (g_view_raw), rendered.
        .p2align 2
_render_markdown:
        ENTER
        bl      _nsstr_utf8
        mov     x19, x0
        bl      _git_root                       // base URL = the file itself
        bl      _nsstr_utf8
        mov     x2, x19
        MSG     "stringByAppendingPathComponent:"
        mov     x2, x0
        ADDR    x9, g_view_raw
        ldp     x0, x1, [x9]
        bl      _md_attributed
        LEAVE

// NSAttributedString *md_attributed(const u8 *text, u64 len, NSString *path)
// Markdown -> HTML (markdown.s) -> AppKit's HTML importer. path (the file's
// absolute path) is the base URL for relative links.
        .globl  _md_attributed
        .p2align 2
_md_attributed:
        ENTER   32
        ZBUF    0
        mov     x22, x0
        mov     x23, x1
        mov     x19, x2
        lsr     x9, x23, #21                    // the HTML import runs on the main
        cbz     x9, 2f                          // thread: cap the preview at 2 MB
        USTR    "This Markdown file is too large to preview."
        bl      _make_message
        LEAVE
2:      bl      _is_dark
        mov     x3, x0
        mov     x0, x22
        mov     x1, x23
        mov     x2, sp
        bl      _md_to_html
        CLS     x0, NSData
        ldp     x2, x3, [sp]
        MSG     "dataWithBytes:length:"
        mov     x20, x0
        mov     x0, x19                         // a remote file ("ssh:/host/…") has
        NSSTR   x2, "ssh:"                      // no local base: "/"
        MSG     "hasPrefix:"
        tst     w0, #0xff
        b.eq    3f
        NSSTR   x19, "/"
3:      CLS     x0, NSURL
        mov     x2, x19
        MSG     "fileURLWithPath:"
        mov     x21, x0
        CLS     x0, NSAttributedString
        MSG     "alloc"
        mov     x2, x20
        mov     x3, x21
        mov     x4, #0
        MSG     "initWithHTML:baseURL:documentAttributes:"
        mov     x20, x0
        mov     x0, sp
        bl      _buf_free
        cbz     x20, 1f
        MSGTO   x20, "autorelease"
        LEAVE
1:      USTR    "Could not render this Markdown file."
        bl      _make_message
        LEAVE

// NSAttributedString *make_message(NSString *text)      dim, proportional
        .globl  _make_message
        .p2align 2
_make_message:
        ENTER
        mov     x19, x0
        CLS     x0, NSAttributedString
        MSG     "alloc"
        mov     x2, x19
        LOAD    x3, g_attr_msg
        MSG     "initWithString:attributes:"
        MSG     "autorelease"
        LEAVE

// void set_content(NSAttributedString *s)
        .globl  _set_content
        .p2align 2
_set_content:
        ENTER
        mov     x19, x0
        LOAD    x0, g_text_view
        MSG     "textStorage"
        mov     x2, x19
        MSG     "setAttributedString:"
        LEAVE

// u64 is_markdown(const char *path)       .md / .markdown (any case)
        .globl  _is_markdown
        .p2align 2
_is_markdown:
        ENTER
        mov     x19, x0
        bl      _strlen
        mov     x20, x0
        cmp     x20, #3
        b.lo    2f
        sub     x9, x20, #3
        add     x0, x19, x9
        CSTR    x1, ".md"
        bl      _strcasecmp
        cbz     w0, 1f
        cmp     x20, #9
        b.lo    2f
        sub     x9, x20, #9
        add     x0, x19, x9
        CSTR    x1, ".markdown"
        bl      _strcasecmp
        cbz     w0, 1f
2:      mov     x0, #0
        LEAVE
1:      mov     x0, #1
        LEAVE

// i64 read_file(const char *path, buf *out)       0 ok, -1 error
        .p2align 2
_read_file:
        ENTER
        mov     x20, x1
        mov     w1, #0                          // O_RDONLY
        bl      _open
        mov     w19, w0
        tbnz    w19, #31, 3f
1:      mov     x0, x20
        mov     x1, #65536
        bl      _buf_reserve
        mov     x1, x0
        mov     w0, w19
        mov     x2, #65536
        bl      _read
        cmp     x0, #0
        b.le    2f
        ldr     x1, [x20, #8]
        add     x1, x1, x0
        str     x1, [x20, #8]
        lsr     x9, x1, #24                     // stop at 16 MB
        cbz     x9, 1b
2:      mov     w0, w19
        bl      _close
        mov     x0, x20
        bl      _buf_terminate
        mov     x0, #0
        LEAVE
3:      mov     x0, #-1
        LEAVE

// i64 read_repo_file(const char *relpath, buf *out)
        .p2align 2
_read_repo_file:
        ENTER   64                              // [sp] path   [sp + 32] argv
        ZBUF    0
        mov     x19, x0
        mov     x20, x1
        bl      _git_root                       // on a remote host: cat it there
        bl      _is_remote_root
        cbz     x0, 1f
        CSTR    x9, "cat"
        str     x9, [sp, #32]
        CSTR    x9, "--"
        str     x9, [sp, #40]
        str     x19, [sp, #48]
        str     xzr, [sp, #56]
        bl      _git_root
        add     x1, sp, #32
        mov     x2, x20
        mov     x3, #0
        bl      _git_run_in
        cmp     x0, #0
        csetm   x19, ne                         // 0 ok, -1 error
        b       2f
1:      bl      _git_root
        mov     x1, x0
        mov     x0, sp
        bl      _buf_puts
        mov     x0, sp
        mov     w1, #'/'
        bl      _buf_putc
        mov     x0, sp
        mov     x1, x19
        bl      _buf_puts
        mov     x0, sp
        bl      _buf_terminate
        mov     x1, x20
        bl      _read_file
        mov     x19, x0
2:      mov     x0, sp
        bl      _buf_free
        mov     x0, x19
        LEAVE

// ==================================================================== controller methods
// (id self, SEL _cmd, args...) — self/_cmd unused, state lives in globals.

        .p2align 2
_m_num_rows:
        ENTER
        mov     x0, x2
        ADDR    x1, g_count
        bl      _table_var
        ldr     x0, [x0]
        LEAVE

// - (id)tableView:(NSTableView *)t objectValueForTableColumn:(NSTableColumn *)c row:(NSInteger)row
        .p2align 2
_m_cell_value:
        ENTER
        mov     x19, x2
        mov     x20, x3
        mov     x21, x4
        mov     x0, x19
        ADDR    x1, g_count
        bl      _table_var
        ldr     x9, [x0]
        cmp     x21, x9
        b.hs    1f
        mov     x0, x19
        ADDR    x1, g_col_chk
        bl      _table_var
        ldr     x9, [x0]
        ADDR    x22, g_checks                   // the checkbox
        cmp     x20, x9
        b.eq    3f
        mov     x0, x19
        ADDR    x1, g_col_stat
        bl      _table_var
        ldr     x9, [x0]
        ADDR    x22, g_names
        cmp     x20, x9
        b.ne    3f
        ADDR    x22, g_codes
3:      mov     x1, x22
2:      mov     x0, x19
        bl      _table_var
        ldr     x0, [x0]
        mov     x2, x21
        MSG     "objectAtIndex:"
        LEAVE
1:      mov     x0, #0
        LEAVE

// u64 *table_var(NSTableView *t, void *var)
// The table of a tab in the background (it can still redraw, e.g. when its
// tab is dragged into its own window) must read that tab's rows, not the
// active tab's: tabs.s keeps them.
        .p2align 2
_table_var:
        ENTER
        mov     x19, x0
        mov     x20, x1
        LOAD    x9, g_table
        cmp     x19, x9
        b.ne    1f
        mov     x0, x20
        LEAVE
1:      ADDR    x0, g_table
        mov     x1, x19
        bl      _tab_of_view
        cbz     x0, 2f
        mov     x1, x20
        bl      _tab_var
        LEAVE
2:      ADDR    x0, Lzero
        LEAVE

        .p2align 2
_m_sel_changed:
        ENTER
        LOAD    x0, g_table                     // a file was picked while the right
        MSG     "selectedRow"                   // pane showed GitHub Actions: take it back
        tbnz    x0, #63, 1f
        LOAD    x9, _g_right_actions
        cbz     x9, 1f
        STORE   xzr, _g_right_actions
        bl      _ac_deselect
1:      bl      _show_selected
        LEAVE

// main.s side of switching the right pane to GitHub Actions (actions.s):
// forget the shown file and deselect it.
        .globl  _files_leave
        .p2align 2
_files_leave:
        ENTER
        LOAD    x0, g_sel_path
        bl      _free
        STORE   xzr, g_sel_path
        ADDR    x0, g_view_raw
        bl      _buf_clear
        mov     x9, #-1
        STORE   x9, g_view_mode
        LOAD    x0, g_preview_btn
        mov     x2, #1
        MSG     "setHidden:"
        LOAD    x0, g_table
        mov     x2, #0
        MSG     "deselectAll:"
        LEAVE

// set_path_title(NSString *s)      the title above the right pane
        .globl  _set_path_title
        .p2align 2
_set_path_title:
        ENTER
        mov     x2, x0
        LOAD    x0, g_path_lbl
        MSG     "setStringValue:"
        LEAVE

        .globl  _scroll_to_top
        .p2align 2
_scroll_to_top:
        ENTER
        LOAD    x0, g_text_view
        mov     x2, #0
        mov     x3, #0
        MSG     "scrollRangeToVisible:"
        LEAVE

// - (BOOL)splitView:shouldAdjustSizeOfSubview:  keep the left pane's width
        .p2align 2
_m_split_adjust:                                // the left pane keeps its width
        ENTER
        mov     x19, x3
        mov     x0, x2
        MSG     "subviews"
        mov     x2, #0
        MSG     "objectAtIndex:"
        cmp     x0, x19
        cset    x0, ne
        LEAVE

// The sidebar changed width: the file name column takes up the difference
// (NSTableView doesn't always do this itself, e.g. before it was ever drawn).
        .p2align 2
_m_split_resized:
        LOAD    x0, g_table
        SEL     x1, "sizeToFit"
        b       _objc_msgSend

        .p2align 2
_m_yes:
        mov     x0, #1
        ret

        .p2align 2
_m_refresh:
        ENTER
        LOAD    x9, g_tab_root
        cbz     x9, 9f
        mov     x0, #1
        bl      _refresh
        mov     x0, #0                          // GitHub Actions too (unless just done)
        bl      _ac_poll
        bl      _fetch_auto                     // the remote (unless just done)
        bl      _badges_refresh                 // and the other tabs' badges
9:      LEAVE

// KVO on NSApp.effectiveAppearance. Diff colors are dynamic and follow on
// their own; the Markdown preview's CSS is baked in, so re-render it.
        .p2align 2
_m_appearance_changed:
        ENTER
        LOAD    x9, g_view_mode
        cmp     x9, #1
        b.ne    1f
        mov     x9, #-1
        STORE   x9, g_view_mode
        LOAD    x9, g_window                    // not before the UI exists
        cbz     x9, 1f
        bl      _show_selected
1:      bl      _ex_appearance_all              // and the editors' previews
        LEAVE

// - togglePreviewMD:      ⇧⌘V: the Markdown preview of the shown pane
        .p2align 2
_m_md_preview:
        ENTER
        LOAD    x9, g_tab_root
        cbz     x9, 8f
        LOAD    x9, g_mode
        cbz     x9, 1f
        LOAD    x0, g_explorer                  // the editor's file
        bl      _ex_toggle_preview
        cbz     x0, 8f
        LEAVE
1:      LOAD    x0, g_preview_btn               // the changed file's (as if clicked)
        MSG     "isHidden"
        tst     w0, #0xff
        b.ne    8f
        LOAD    x0, g_preview_btn
        mov     x2, #0
        MSG     "performClick:"
        LEAVE
8:      bl      _NSBeep
        LEAVE

        .p2align 2
_m_toggle_preview:
        ENTER
        mov     x0, x2
        MSG     "state"
        cmp     x0, #0
        cset    x9, ne
        STORE   x9, g_preview_on
        bl      _show_selected
        LEAVE

// Commit button / ⌘Return (the Commit menu item).
        .p2align 2
_m_commit:
        ENTER
        LOAD    x9, g_busy
        cbnz    x9, 9f
        LOAD    x9, g_norepo                    // no repository (yet)
        cbz     x9, 0f
        bl      _NSBeep
        b       9f
0:      LOAD    x0, g_msg_field
        MSG     "string"
        mov     x2, x0
        CLS     x0, NSString                    // a copy: the text view's string is live
        MSG     "stringWithString:"
        mov     x19, x0
        CLS     x0, NSCharacterSet
        MSG     "whitespaceAndNewlineCharacterSet"
        mov     x2, x0
        mov     x0, x19
        MSG     "stringByTrimmingCharactersInSet:"
        mov     x19, x0
        MSG     "length"
        cbnz    x0, 1f
        USTR    "Write a commit message first."
        mov     x1, #COL_ERR
        bl      _set_status
        bl      _NSBeep
        LOAD    x0, g_window
        LOAD    x2, g_msg_field
        MSG     "makeFirstResponder:"
        b       9f
1:      bl      _commit_count
        cbnz    x0, 2f
        USTR    "Nothing to commit."
        LOAD    x9, g_count
        cbz     x9, 11f
        USTR    "No files are checked for this commit."
11:     mov     x1, #COL_DIM
        bl      _set_status
        b       9f
2:      mov     x9, #1
        STORE   x9, g_op_kind
        USTR    "Committing…"
        bl      _set_busy
        CLS     x0, NSMutableArray              // [message] (everything), or
        MSG     "array"                         // [message, the checked files]
        mov     x20, x0
        mov     x2, x19
        MSG     "addObject:"
        LOAD    x0, g_excluded
        MSG     "count"
        cbz     x0, 4f
        CLS     x0, NSMutableArray
        MSG     "array"
        mov     x21, x0
        mov     x22, #0
3:      LOAD    x9, g_count
        cmp     x22, x9
        b.hs    31f
        LOAD    x0, g_checks
        mov     x2, x22
        MSG     "objectAtIndex:"
        MSG     "boolValue"
        tst     w0, #0xff
        b.eq    32f
        mov     x0, x22
        bl      _entry_path
        mov     x2, x0
        mov     x0, x21
        MSG     "addObject:"
32:     add     x22, x22, #1
        b       3b
31:     mov     x0, x20
        mov     x2, x21
        MSG     "addObject:"
4:      LOAD    x0, g_ctl
        SEL     x2, "bgCommit:"
        mov     x3, x20
        MSG     "performSelectorInBackground:withObject:"
9:      LEAVE

        .p2align 2
_m_push:
        ENTER
        LOAD    x9, g_busy
        cbnz    x9, 9f
        LOAD    x9, g_norepo
        cbnz    x9, 9f
        LOAD    x9, g_push_kind                 // no origin yet: a new GitHub repository
        cmp     x9, #3
        b.ne    1f
        bl      _publish_github
        b       9f
1:      cmp     x9, #1                          // with an upstream: push, pull or both
        b.ne    2f
        ADDR    x9, g_counts
        ldp     x10, x11, [x9]                  // ahead, behind
        cbz     x11, 2f
        cbz     x10, 3f
        bl      _do_sync
        b       9f
3:      bl      _do_pull
        b       9f
2:      bl      _do_push
9:      LEAVE

// - pushOnly:      Repository > Push (⌘P): push, never pull
        .p2align 2
_m_push_only:
        ENTER
        bl      _repo_ready
        cbz     x0, 9f
        LOAD    x9, g_push_kind
        cmp     x9, #3
        b.ne    1f
        bl      _publish_github
        b       9f
1:      cmp     x9, #2
        b.eq    2f
        ADDR    x10, g_counts                   // commits to push?
        ldr     x10, [x10]
        cbz     x10, 3f
2:      bl      _do_push
        b       9f
3:      USTR    "Nothing to push."
        mov     x1, #COL_DIM
        bl      _set_status
9:      LEAVE

// - pull:      Repository > Pull (⇧⌘P)
        .p2align 2
_m_pull:
        ENTER
        bl      _repo_ready
        cbz     x0, 9f
        ADDR    x9, g_counts                    // only with an upstream
        ldr     x9, [x9, #16]
        cbnz    x9, 1f
        USTR    "This branch isn't on the remote yet, so there's nothing to pull. Publish it first."
        mov     x1, #COL_ERR
        bl      _set_status
        b       9f
1:      bl      _do_pull
9:      LEAVE

// u64 repo_ready()     a repository tab that isn't busy (else a beep)
        .p2align 2
_repo_ready:
        ENTER
        LOAD    x9, g_tab_root
        cbz     x9, 8f
        LOAD    x9, g_busy
        cbnz    x9, 8f
        LOAD    x9, g_norepo
        cbnz    x9, 8f
        mov     x0, #1
        LEAVE
8:      bl      _NSBeep
        mov     x0, #0
        LEAVE

// do_push() / do_pull() / do_sync()     start it on a background thread
        .p2align 2
_do_push:
        mov     x0, #2
        CSTR    x1, "Pushing…"
        SEL     x2, "bgPush:"
        mov     x3, #0
        b       _start_op
        .p2align 2
_do_pull:
        mov     x0, #4
        CSTR    x1, "Pulling…"
        SEL     x2, "bgPull:"
        mov     x3, #0
        b       _start_op
        .p2align 2
_do_sync:
        mov     x0, #5
        CSTR    x1, "Pulling, then pushing…"
        SEL     x2, "bgSync:"
        mov     x3, #0
        b       _start_op

// start_op(u64 kind, const char *busy_text, SEL background, id arg = x3)
        .p2align 2
_start_op:
        ENTER
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        STORE   x19, g_op_kind
        mov     x0, x20
        bl      _nsstr_utf8
        bl      _set_busy
        LOAD    x0, g_ctl
        mov     x2, x21
        mov     x3, x22
        MSG     "performSelectorInBackground:withObject:"
        LEAVE

// Background thread: git pull
        .p2align 2
_m_bg_pull:
        ENTER   32
        bl      _objc_autoreleasePoolPush
        mov     x20, x0
        ZBUF    0
        mov     x0, sp
        bl      _git_pull
        mov     x1, sp
        mov     x2, #1                          // summary: the last line
        bl      _finish_op
        mov     x0, sp
        bl      _buf_free
        mov     x0, x20
        bl      _objc_autoreleasePoolPop
        LEAVE

// Background thread: git pull, then (if that worked) git push
        .p2align 2
_m_bg_sync:
        ENTER   48
        bl      _objc_autoreleasePoolPush
        mov     x20, x0
        ZBUF    0
        ZBUF    24
        mov     x0, sp
        bl      _git_pull
        cbnz    x0, 1f
        add     x0, sp, #24
        bl      _git_push
        mov     x19, x0
        mov     x0, sp                          // both outputs, for the tooltip
        ldp     x1, x2, [sp, #24]
        bl      _buf_put
        mov     x0, sp
        bl      _buf_terminate
        mov     x0, x19
1:      mov     x1, sp
        mov     x2, #1
        bl      _finish_op
        mov     x0, sp
        bl      _buf_free
        add     x0, sp, #24
        bl      _buf_free
        mov     x0, x20
        bl      _objc_autoreleasePoolPop
        LEAVE

// Background thread: git switch [--track] BRANCH     [name, remote?]
        .p2align 2
_m_bg_switch:
        ENTER   32
        mov     x19, x2
        bl      _objc_autoreleasePoolPush
        mov     x20, x0
        ZBUF    0
        mov     x0, x19
        mov     x2, #1
        MSG     "objectAtIndex:"
        MSG     "boolValue"
        and     x21, x0, #1
        mov     x0, x19
        mov     x2, #0
        MSG     "objectAtIndex:"
        MSG     "UTF8String"
        mov     x1, x21
        mov     x2, sp
        bl      _git_switch
        mov     x1, sp
        mov     x2, #0                          // summary: "Switched to branch 'x'"
        bl      _finish_op
        mov     x0, sp
        bl      _buf_free
        mov     x0, x20
        bl      _objc_autoreleasePoolPop
        LEAVE

// publish_github()     Publish Branch without an origin: ask for the name and
// private / public, then gh repo create … --push on a background thread
        .p2align 2
_publish_github:
        ENTER   64                              // [sp] buf   [sp + 24] name, public?
        ZBUF    0
        bl      _git_root
        bl      _nsstr_utf8
        MSG     "lastPathComponent"
        str     x0, [sp, #24]                   // the folder's name
        CSTR    x0, "PLUMB_PUBLISH"             // self-test: the answer, no dialog
        bl      _getenv
        cbz     x0, 1f
        CSTR    x1, "public"
        bl      _strcmp
        cmp     w0, #0
        cset    x19, eq
        b       4f
1:      mov     x0, sp                          // signed in to gh as?
        bl      _gh_user
        USTR    "A new repository will be created on GitHub, and this branch pushed to it."
        mov     x20, x0
        ldr     x9, [sp, #8]
        cbz     x9, 2f
        USTR    "A new repository will be created on GitHub for "
        mov     x20, x0
        ldp     x0, x1, [sp]
        bl      _nsstr_bytes
        mov     x2, x0
        mov     x0, x20
        MSG     "stringByAppendingString:"
        mov     x20, x0
        USTR    ", and this branch pushed to it."
        mov     x2, x0
        mov     x0, x20
        MSG     "stringByAppendingString:"
        mov     x20, x0
2:      NSSTR   x0, "Publish Branch to GitHub"
        mov     x1, x20
        ldr     x2, [sp, #24]
        NSSTR   x3, "Publish Private"
        NSSTR   x4, "Publish Public"
        NSSTR   x5, "Cancel"
        add     x6, sp, #32
        bl      _prompt_text
        cmp     x0, #2
        b.hs    8f                              // cancelled
        mov     x19, x0                         // 0 private, 1 public
        ldr     x0, [sp, #32]
        MSG     "length"
        cbz     x0, 7f
        ldr     x0, [sp, #32]
        str     x0, [sp, #24]
4:      CLS     x0, NSNumber
        mov     x2, x19
        MSG     "numberWithUnsignedLongLong:"
        str     x0, [sp, #32]
        CLS     x0, NSArray
        add     x2, sp, #24
        mov     x3, #2
        MSG     "arrayWithObjects:count:"
        mov     x20, x0
        mov     x9, #3
        STORE   x9, g_op_kind
        USTR    "Publishing to GitHub…"
        bl      _set_busy
        LOAD    x0, g_ctl
        SEL     x2, "bgPublish:"
        mov     x3, x20
        MSG     "performSelectorInBackground:withObject:"
        b       8f
7:      bl      _NSBeep
8:      mov     x0, sp
        bl      _buf_free
        LEAVE

// Background thread: gh repo create NAME --private|--public --source . --push
        .p2align 2
_m_bg_publish:
        ENTER   32
        mov     x19, x2
        bl      _objc_autoreleasePoolPush
        mov     x20, x0
        ZBUF    0
        mov     x0, x19
        mov     x2, #0
        MSG     "objectAtIndex:"
        MSG     "UTF8String"
        mov     x21, x0
        mov     x0, x19
        mov     x2, #1
        MSG     "objectAtIndex:"
        MSG     "unsignedLongLongValue"
        mov     x1, x0
        mov     x0, x21
        mov     x2, sp
        bl      _gh_publish
        mov     x1, sp
        mov     x2, #1                          // summary: "Published to <url>"
        bl      _finish_op
        mov     x0, sp
        bl      _buf_free
        mov     x0, x20
        bl      _objc_autoreleasePoolPop
        LEAVE

// Background thread: git add -A && git commit -m <message>
        .p2align 2
_m_bg_commit:
        ENTER   32
        mov     x19, x2                         // [message] or [message, paths]
        bl      _objc_autoreleasePoolPush
        mov     x20, x0
        ZBUF    0
        mov     x0, x19
        mov     x2, #0
        MSG     "objectAtIndex:"
        MSG     "UTF8String"
        mov     x21, x0
        mov     x0, x19
        MSG     "count"
        cmp     x0, #2
        b.lo    1f
        mov     x0, x19                         // just the checked files
        mov     x2, #1
        MSG     "objectAtIndex:"
        mov     x22, x0
        MSG     "count"
        mov     x23, x0
        lsl     x0, x23, #3
        add     x0, x0, #8
        bl      _malloc
        mov     x24, x0
        mov     x25, #0
3:      cmp     x25, x23
        b.hs    4f
        mov     x0, x22
        mov     x2, x25
        MSG     "objectAtIndex:"
        MSG     "UTF8String"
        str     x0, [x24, x25, lsl #3]
        add     x25, x25, #1
        b       3b
4:      mov     x0, x21
        mov     x1, x24
        mov     x2, x23
        mov     x3, sp
        bl      _git_commit_paths
        mov     x21, x0
        mov     x0, x24
        bl      _free
        mov     x0, x21
        b       2f
1:      mov     x0, x21                         // everything
        mov     x1, sp
        bl      _git_commit_all
2:      mov     x1, sp
        mov     x2, #0                          // summary: first line ("[main 1a2b3c] msg")
        bl      _finish_op
        mov     x0, sp
        bl      _buf_free
        mov     x0, x20
        bl      _objc_autoreleasePoolPop
        LEAVE

// Background thread: git push
        .p2align 2
_m_bg_push:
        ENTER   32
        bl      _objc_autoreleasePoolPush
        mov     x20, x0
        ZBUF    0
        mov     x0, sp
        bl      _git_push
        mov     x1, sp
        mov     x2, #1                          // summary: last line ("main -> main")
        bl      _finish_op
        mov     x0, sp
        bl      _buf_free
        mov     x0, x20
        bl      _objc_autoreleasePoolPop
        LEAVE

// finish_op(i64 status, buf *output, u64 want_last)   (background thread)
// Hands [summary line, full output] to -opDone: on the main thread.
        .p2align 2
_finish_op:
        ENTER   16
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        STORE   x19, g_op_status
        cbz     x19, 1f                         // a rejected push gets a plain explanation
        ldr     x0, [x20]
        cbz     x0, 1f
        CSTR    x1, "[rejected]"
        bl      _strstr
        cbz     x0, 1f
        USTR    "Push rejected: the remote has newer commits. Pull first."
        b       2f
1:      mov     x0, x20
        mov     x1, x19
        mov     x2, x21
        bl      _git_summary
        bl      _nsstr_bytes
2:      str     x0, [sp]
        ldp     x0, x1, [x20]
        bl      _nsstr_bytes
        str     x0, [sp, #8]
        CLS     x0, NSArray
        mov     x2, sp
        mov     x3, #2
        MSG     "arrayWithObjects:count:"
        mov     x3, x0
        LOAD    x0, g_ctl
        SEL     x2, "opDone:"
        mov     x4, #0
        MSG     "performSelectorOnMainThread:withObject:waitUntilDone:"
        LEAVE

// - (void)opDone:(NSArray *)result      main thread
        .p2align 2
_m_op_done:
        ENTER
        mov     x19, x2
        mov     x0, x19
        mov     x2, #0
        MSG     "objectAtIndex:"
        mov     x20, x0                         // summary
        mov     x0, x19
        mov     x2, #1
        MSG     "objectAtIndex:"
        mov     x21, x0                         // full output
        STORE   xzr, g_busy                     // the refresh below sets the buttons
        LOAD    x22, g_op_kind
        LOAD    x9, g_op_status
        cbnz    x9, Lod_fail
        cmp     x22, #1
        b.ne    1f
        LOAD    x0, g_msg_field                 // committed: clear the message box
        NSSTR   x2, ""
        MSG     "setString:"
1:      cmp     x22, #2                         // pushed / published / synced:
        b.eq    10f                             // workflows start, watch them
        cmp     x22, #3
        b.eq    10f
        cmp     x22, #5
        b.ne    11f
10:     bl      _ac_after_push
11:     mov     x0, x20
        MSG     "length"
        cbnz    x0, 2f
        NSSTR   x20, "Committed"                // (git said nothing)
        cmp     x22, #1
        b.eq    2f
        NSSTR   x20, "Pushed"
        cmp     x22, #2
        b.eq    2f
        NSSTR   x20, "Published"
        cmp     x22, #3
        b.eq    2f
        NSSTR   x20, "Pulled"
        cmp     x22, #4
        b.eq    2f
        NSSTR   x20, "Synced"
        cmp     x22, #5
        b.eq    2f
        NSSTR   x20, "Switched"
2:      USTR    "✓ "
        mov     x2, x20
        MSG     "stringByAppendingString:"
        mov     x1, #COL_OK
        bl      _set_status
        b       Lod_tip
Lod_fail:
        mov     x0, x20
        MSG     "length"
        cbnz    x0, 3f
        NSSTR   x20, "git failed"
3:      mov     x0, x20
        mov     x1, #COL_ERR
        bl      _set_status
Lod_tip:
        LOAD    x0, g_status_lbl                // hover for git's full output
        mov     x2, x21
        MSG     "setToolTip:"
        mov     x0, #1
        bl      _refresh
        LOAD    x9, g_auto
        cbz     x9, 9f
        bl      _auto_report                    // self-test: print, continue or exit
9:      LEAVE

// Self-test (--commit MSG / --push): drives the same handlers the buttons
// use. The commit puts MSG in the message box and presses ⌘Return, which
// the main menu turns into commit:.
        .p2align 2
_auto_start:
        ENTER   16
        LOAD    x0, g_snap_switch               // --switch BRANCH ("origin/x": remote)
        cbz     x0, 10f
        bl      _nsstr_utf8
        mov     x19, x0
        NSSTR   x2, "origin/"
        MSG     "hasPrefix:"
        and     x1, x0, #1
        mov     x0, x19
        bl      _switch_branch                  // (opDone reports)
        LEAVE
10:     LOAD    x0, g_snap_newbranch            // --new-branch NAME
        cbz     x0, 11f
        bl      _nsstr_utf8
        bl      _create_branch
        bl      _auto_report
        LEAVE
11:     LOAD    x0, g_snap_discard              // --discard PATH (no question)
        cbz     x0, 12f
        bl      _nsstr_utf8
        mov     x19, x0
        bl      _row_of_path
        tbnz    x0, #63, 13f
        ADDR    x9, g_entries
        ldr     x9, [x9]
        add     x9, x9, x0, lsl #4
        ldr     w1, [x9, #12]
        mov     x0, x19
        bl      _discard_file
13:     bl      _auto_report
        LEAVE
12:     LOAD    x9, g_snap_fetch                // --fetch (fetchDone reports)
        cbz     x9, 14f
        mov     x0, #1
        bl      _fetch_start
        LEAVE
14:     LOAD    x9, g_auto
        tbz     x9, #0, 1f
        LOAD    x0, g_auto_msg
        bl      _nsstr_utf8
        mov     x2, x0
        LOAD    x0, g_msg_field
        MSG     "setString:"
        mov     w9, #13                         // "\r"
        strh    w9, [sp, #8]
        CLS     x0, NSString
        add     x2, sp, #8
        mov     x3, #1
        MSG     "stringWithCharacters:length:"
        mov     x6, x0                          // characters
        mov     x7, x0                          // charactersIgnoringModifiers
        strb    wzr, [sp]                       // isARepeat (stack argument)
        mov     w9, #36                         // keyCode: Return
        strh    w9, [sp, #2]
        mov     x2, #10                         // NSEventTypeKeyDown
        movi    d0, #0
        movi    d1, #0
        mov     x3, #0x100000                   // NSEventModifierFlagCommand
        movi    d2, #0
        mov     x4, #0
        mov     x5, #0
        CLS     x0, NSEvent
        MSG     "keyEventWithType:location:modifierFlags:timestamp:windowNumber:context:characters:charactersIgnoringModifiers:isARepeat:keyCode:"
        mov     x19, x0
        LOAD    x0, g_app
        MSG     "mainMenu"
        mov     x2, x19
        MSG     "performKeyEquivalent:"
        cbnz    x0, 3f
        CSTR    x0, "self-test: ⌘Return did not reach the Commit menu item"
        bl      _puts
3:      LOAD    x9, g_busy                      // refused (no message / nothing to commit)?
        cbnz    x9, 2f
        bl      _auto_report
        LEAVE
1:      LOAD    x9, g_auto
        tbz     x9, #1, 4f
        bl      _m_push
2:      LEAVE
4:      bl      _auto_report                    // (--init alone)
        LEAVE

        .p2align 2
_auto_report:
        ENTER
        LOAD    x0, g_status_lbl
        MSG     "stringValue"
        MSG     "UTF8String"
        bl      _puts
        LOAD    x0, g_status_lbl
        MSG     "toolTip"
        cbz     x0, 1f
        MSG     "UTF8String"
        bl      _puts
1:      LOAD    x9, g_op_kind
        LOAD    x10, g_auto
        cmp     x9, #1
        b.ne    2f
        tbz     x10, #1, 2f
        STORE   xzr, g_op_kind
        bl      _m_push                         // commit done, now push
        LEAVE
2:      LOAD    x0, g_branch_lbl                // the branch, what Push would do,
        MSG     "title"                         // the changes
        MSG     "UTF8String"
        bl      _puts
        LOAD    x0, g_push_btn
        MSG     "title"
        MSG     "UTF8String"
        bl      _puts
        LOAD    x0, g_changes_lbl
        MSG     "stringValue"
        MSG     "UTF8String"
        bl      _puts
        mov     w0, #0
        bl      _exit

// test_exclude()      --exclude PATH: uncheck that changed file
        .p2align 2
_test_exclude:
        ENTER
        LOAD    x0, g_snap_exclude
        cbz     x0, 9f
        bl      _nsstr_utf8
        bl      _row_of_path
        tbnz    x0, #63, 8f
        mov     x1, x0
        mov     x0, #0
        bl      _set_checked
        bl      _checks_changed
        b       9f
8:      CSTR    x0, "self-test: --exclude: no such changed file"
        bl      _puts
9:      LEAVE

// i64 row_of_path(NSString *path)     its row in the file list, or -1
        .p2align 2
_row_of_path:
        ENTER
        mov     x19, x0
        mov     x20, #0
1:      LOAD    x9, g_count
        cmp     x20, x9
        b.hs    8f
        mov     x0, x20
        bl      _entry_path
        mov     x2, x19
        MSG     "isEqualToString:"
        tst     w0, #0xff
        b.ne    2f
        add     x20, x20, #1
        b       1b
2:      mov     x0, x20
        LEAVE
8:      mov     x0, #-1
        LEAVE

// set_status(NSString *text, u64 colorIndex)
        .p2align 2
_set_status:
        ENTER
        mov     x19, x0
        mov     x20, x1
        LOAD    x0, g_status_lbl
        mov     x2, x19
        MSG     "setStringValue:"
        ADDR    x9, _g_colors
        ldr     x2, [x9, x20, lsl #3]
        LOAD    x0, g_status_lbl
        MSG     "setTextColor:"
        LOAD    x0, g_status_lbl
        mov     x2, #0
        MSG     "setToolTip:"
        LEAVE

// set_busy(NSString *text)        disable buttons while git runs
        .p2align 2
_set_busy:
        ENTER
        mov     x19, x0
        mov     x9, #1
        STORE   x9, g_busy
        LOAD    x0, g_commit_btn
        mov     x2, #0
        MSG     "setEnabled:"
        LOAD    x0, g_push_btn
        mov     x2, #0
        MSG     "setEnabled:"
        mov     x0, x19
        mov     x1, #COL_DIM
        bl      _set_status
        LEAVE

// ==================================================================== repository
//
// The file list's checkboxes (an unchecked file stays out of the commit, and
// stays unchecked while it's changed) and its right-click menu, the branch
// button's menu, and fetching: the active tab fetches when it's shown, when
// Plumb comes to the front and every 3 minutes (not more than once a minute),
// so the Push button can say how far behind the remote the branch is.

// NSMenuItem *menu_add(NSMenu *menu, NSString *title, SEL action or 0)
// (the controller is the target)
        .p2align 2
_menu_add:
        ENTER
        mov     x3, x2
        mov     x2, x1
        NSSTR   x4, ""
        MSG     "addItemWithTitle:action:keyEquivalent:"
        mov     x19, x0
        LOAD    x2, g_ctl
        MSG     "setTarget:"
        mov     x0, x19
        LEAVE

// menu_sep(NSMenu *menu)
        .p2align 2
_menu_sep:
        ENTER
        mov     x19, x0
        CLS     x0, NSMenuItem
        MSG     "separatorItem"
        mov     x2, x0
        mov     x0, x19
        MSG     "addItem:"
        LEAVE

// NSString *entry_path(u64 row)      the changed file in that row
        .p2align 2
_entry_path:
        ADDR    x9, g_entries
        ldr     x9, [x9]
        add     x9, x9, x0, lsl #4
        ldr     x0, [x9]
        ldr     w1, [x9, #8]
        b       _nsstr_bytes

// i64 menu_row()     the row a right-click is about (else the selected one), or -1
        .p2align 2
_menu_row:
        ENTER
        LOAD    x0, g_table
        MSG     "clickedRow"
        tbz     x0, #63, 1f
        LOAD    x0, g_table
        MSG     "selectedRow"
1:      LOAD    x9, g_count
        cmp     x0, x9
        b.lo    2f
        mov     x0, #-1
2:      LEAVE

// NSMutableSet *excluded_set()     the unchecked files (made on first use)
        .p2align 2
_excluded_set:
        ENTER
        LOAD    x0, g_excluded
        cbnz    x0, 9f
        CLS     x0, NSMutableSet
        MSG     "new"
        STORE   x0, g_excluded
9:      LEAVE

// - tableView:setObjectValue:forTableColumn:row:      a checkbox was clicked
        .p2align 2
_m_set_cell:
        ENTER
        mov     x19, x3                         // its new state
        mov     x20, x4
        mov     x21, x5
        LOAD    x9, g_table
        cmp     x2, x9
        b.ne    9f
        LOAD    x9, g_col_chk
        cmp     x20, x9
        b.ne    9f
        LOAD    x9, g_count
        cmp     x21, x9
        b.hs    9f
        LOAD    x9, g_busy                      // (not while committing)
        cbnz    x9, 9f
        mov     x0, x19
        MSG     "boolValue"
        and     x0, x0, #1
        mov     x1, x21
        bl      _set_checked
        bl      _checks_changed
9:      LEAVE

// set_checked(u64 on, u64 row)
        .p2align 2
_set_checked:
        ENTER
        mov     x19, x0
        mov     x20, x1
        mov     x0, x20
        bl      _entry_path
        mov     x21, x0
        bl      _excluded_set
        mov     x2, x21
        cbz     x19, 1f
        MSG     "removeObject:"
        b       2f
1:      MSG     "addObject:"
2:      CLS     x0, NSNumber
        mov     x2, x19
        MSG     "numberWithBool:"
        mov     x3, x0
        LOAD    x0, g_checks
        mov     x2, x20
        MSG     "replaceObjectAtIndex:withObject:"
        LEAVE

// checks_changed()      the label, the Commit button, the list
        .p2align 2
_checks_changed:
        ENTER
        bl      _update_changes_label
        LOAD    x9, g_busy
        cbnz    x9, 1f
        bl      _commit_count
        cmp     x0, #0
        cset    x2, ne
        LOAD    x0, g_commit_btn
        MSG     "setEnabled:"
1:      LOAD    x0, g_table
        mov     x2, #1
        MSG     "setNeedsDisplay:"
        LEAVE

// - fileCheckAll: / fileUncheckAll:      right-click menu
        .p2align 2
_m_file_check_all:
        mov     x0, #1
        b       _check_all
        .p2align 2
_m_file_uncheck_all:
        mov     x0, #0
        b       _check_all
        .p2align 2
_check_all:
        ENTER
        mov     x19, x0
        LOAD    x9, g_busy
        cbnz    x9, 9f
        mov     x20, #0
1:      LOAD    x9, g_count
        cmp     x20, x9
        b.hs    2f
        mov     x0, x19
        mov     x1, x20
        bl      _set_checked
        add     x20, x20, #1
        b       1b
2:      bl      _checks_changed
9:      LEAVE

// - fileOpen:      Open in Editor: the Explorer, with that file
        .p2align 2
_m_file_open:
        ENTER
        bl      _menu_row
        tbnz    x0, #63, 8f
        bl      _entry_path
        mov     x19, x0
        mov     x0, #1
        bl      _set_mode
        LOAD    x0, g_explorer
        mov     x1, x19
        bl      _ex_open
        LOAD    x0, g_explorer
        bl      _ex_file
        cbz     x0, 8f
        mov     x2, x19
        MSG     "isEqualToString:"
        tst     w0, #0xff
        b.eq    8f                              // (a deleted file)
        LOAD    x0, g_explorer
        bl      _ex_focus
        LEAVE
8:      bl      _NSBeep
        LEAVE

// - fileReveal:      Reveal in Finder
        .p2align 2
_m_file_reveal:
        ENTER
        bl      _git_root                       // (not on a remote host)
        bl      _is_remote_root
        cbz     x0, 0f
        bl      _NSBeep
        b       9f
0:      bl      _menu_row
        tbnz    x0, #63, 9f
        bl      _entry_path
        mov     x19, x0
        bl      _git_root
        bl      _nsstr_utf8
        mov     x2, x19
        MSG     "stringByAppendingPathComponent:"
        mov     x19, x0
        CLS     x0, NSWorkspace
        MSG     "sharedWorkspace"
        mov     x2, x19
        NSSTR   x3, ""
        MSG     "selectFile:inFileViewerRootedAtPath:"
9:      LEAVE

// - fileDiscard:      Discard Changes… (asks first)
        .p2align 2
_m_file_discard:
        ENTER
        bl      _repo_ready
        cbz     x0, 9f
        bl      _menu_row
        tbnz    x0, #63, 9f
        mov     x19, x0
        ADDR    x9, g_entries
        ldr     x9, [x9]
        add     x9, x9, x19, lsl #4
        ldr     w20, [x9, #12]                  // its status letter
        mov     x0, x19
        bl      _entry_path
        mov     x21, x0
        cmp     w20, #'C'
        b.ne    1f
        USTR    "Resolve the conflict first: edit the file (Open in Editor), then commit it."
        mov     x1, #COL_ERR
        bl      _set_status
        b       9f
1:      CLS     x0, NSAlert
        MSG     "new"
        mov     x22, x0
        USTR    "Discard the changes to “"
        mov     x23, x0
        mov     x0, x21
        MSG     "lastPathComponent"
        mov     x2, x0
        mov     x0, x23
        MSG     "stringByAppendingString:"
        mov     x23, x0
        USTR    "”?"
        mov     x2, x0
        mov     x0, x23
        MSG     "stringByAppendingString:"
        mov     x2, x0
        mov     x0, x22
        MSG     "setMessageText:"
        NSSTR   x2, "Its changes are lost for good: this can't be undone."
        cmp     w20, #'U'
        b.ne    2f
        NSSTR   x2, "It's a new file: it goes to the Trash."
2:      cmp     w20, #'A'
        b.ne    3f
        NSSTR   x2, "It's a new file: git forgets it, and it goes to the Trash."
3:      mov     x24, x2
        cmp     w20, #'U'                       // a new file on a remote host has no
        b.eq    4f                              // Trash to go to
        cmp     w20, #'A'
        b.ne    5f
4:      bl      _git_root
        bl      _is_remote_root
        cbz     x0, 5f
        NSSTR   x24, "It's a new file on the server: it's deleted for good."
5:      mov     x2, x24
        mov     x0, x22
        MSG     "setInformativeText:"
        mov     x0, x22
        NSSTR   x2, "Discard Changes"
        MSG     "addButtonWithTitle:"
        mov     x0, x22
        NSSTR   x2, "Cancel"
        MSG     "addButtonWithTitle:"
        mov     x0, x22
        MSG     "runModal"
        mov     x23, x0
        MSGTO   x22, "release"
        cmp     x23, #1000
        b.ne    9f
        mov     x0, x21
        mov     x1, x20
        bl      _discard_file
9:      LEAVE

// i64 discard_file(NSString *path, u64 code)     restore it from HEAD, or
// (a new file) trash it; says what happened in the status line
        .p2align 2
_discard_file:
        ENTER   80                              // [sp] output   [sp + 32] argv
        mov     x19, x0
        mov     x20, x1
        ZBUF    0
        cmp     x20, #'U'
        b.eq    2f
        mov     x0, x19
        MSG     "fileSystemRepresentation"
        mov     x1, x20
        mov     x2, sp
        bl      _git_discard
        cbnz    x0, Ldf_git
        cmp     x20, #'A'
        b.ne    3f
2:      bl      _git_root                       // a new file on a remote host:
        bl      _is_remote_root                 // deleted (no Trash there)
        cbz     x0, 21f
        mov     x0, x19
        MSG     "fileSystemRepresentation"
        str     x0, [sp, #56]
        CSTR    x9, "rm"
        str     x9, [sp, #32]
        CSTR    x9, "-f"
        str     x9, [sp, #40]
        CSTR    x9, "--"
        str     x9, [sp, #48]
        str     xzr, [sp, #64]
        add     x0, sp, #32
        mov     x1, sp
        mov     x2, #1
        bl      _git_run
        cbz     x0, 3f
        b       Ldf_git
21:     bl      _git_root                       // a new file: to the Trash
        bl      _nsstr_utf8
        mov     x2, x19
        MSG     "stringByAppendingPathComponent:"
        mov     x2, x0
        CLS     x0, NSURL
        MSG     "fileURLWithPath:"
        mov     x2, x0
        CLS     x0, NSFileManager
        MSG     "defaultManager"
        mov     x3, #0
        mov     x4, #0
        MSG     "trashItemAtURL:resultingItemURL:error:"
        tst     w0, #0xff
        b.ne    3f
        USTR    "Couldn't move the file to the Trash."
        mov     x1, #COL_ERR
        bl      _set_status
        mov     x21, #1
        b       8f
3:      USTR    "✓ Discarded the changes to "
        mov     x21, x0
        mov     x0, x19
        MSG     "lastPathComponent"
        mov     x2, x0
        mov     x0, x21
        MSG     "stringByAppendingString:"
        mov     x1, #COL_OK
        bl      _set_status
        mov     x21, #0
        b       8f
Ldf_git:
        mov     x21, x0
        mov     x0, sp
        mov     x1, x21
        mov     x2, #0
        bl      _git_summary
        bl      _nsstr_bytes
        mov     x1, #COL_ERR
        bl      _set_status
8:      mov     x0, #1
        bl      _refresh
        mov     x0, sp
        bl      _buf_free
        mov     x0, x21
        LEAVE

// - branchMenu:      the branch button, ⌘B: local branches (the current one
// checked), remote ones without a local branch yet, New Branch…
        .p2align 2
_m_branch_menu:
        ENTER   64                              // [sp] current branch   [sp + 24] list
        bl      _repo_ready
        cbz     x0, 9f
        LOAD    x9, g_mode                      // the button is in Source Control
        cbz     x9, 1f
        mov     x0, #0
        bl      _set_mode
1:      ZBUF    0
        ZBUF    24
        mov     x0, sp
        bl      _git_branch
        ldp     x0, x1, [sp]
        bl      _nsstr_bytes
        mov     x22, x0                         // the current branch
        CLS     x0, NSMenu
        MSG     "new"
        mov     x19, x0
        mov     x2, #0
        MSG     "setAutoenablesItems:"
        CLS     x0, NSMutableSet
        MSG     "set"
        mov     x21, x0                         // local names
        mov     x0, x19
        NSSTR   x1, "Branches"
        mov     x2, #0
        bl      _menu_add
        mov     x2, #0
        MSG     "setEnabled:"
        mov     x0, #0                          // local branches
        add     x1, sp, #24
        bl      _git_branches
        mov     x23, #0                         // remote items so far
        mov     x24, #0                         // 0: local, 1: remote
Lbm_list:
        ldp     x25, x26, [sp, #24]
        add     x26, x25, x26                   // end
Lbm_line:
        cmp     x25, x26
        b.hs    Lbm_next
        mov     x0, x25
        mov     w1, #10
        sub     x2, x26, x25
        bl      _memchr
        cbnz    x0, 1f
        mov     x0, x26
1:      mov     x27, x0                         // the line's end
        sub     x1, x27, x25
        cbz     x1, 5f
        mov     x0, x25
        bl      _nsstr_bytes
        mov     x28, x0                         // the branch's name
        cbnz    x24, 2f
        mov     x0, x21                         // local
        mov     x2, x28
        MSG     "addObject:"
        b       4f
2:      mov     x0, x28                         // remote: not origin/HEAD, and
        NSSTR   x2, "/HEAD"                     // not one with a local branch
        MSG     "hasSuffix:"
        tst     w0, #0xff
        b.ne    5f
        mov     x0, x28
        NSSTR   x2, "/"
        MSG     "rangeOfString:"
        add     x2, x0, #1
        mov     x0, x28
        MSG     "substringFromIndex:"
        mov     x2, x0
        mov     x0, x21
        MSG     "containsObject:"
        tst     w0, #0xff
        b.ne    5f
        cbnz    x23, 3f                         // the first one: a heading
        mov     x0, x19
        bl      _menu_sep
        mov     x0, x19
        NSSTR   x1, "Remote branches"
        mov     x2, #0
        bl      _menu_add
        mov     x2, #0
        MSG     "setEnabled:"
3:      add     x23, x23, #1
4:      mov     x0, x19
        mov     x1, x28
        SEL     x2, "branchPick:"
        bl      _menu_add
        mov     x20, x0
        mov     x2, x28
        MSG     "setRepresentedObject:"
        mov     x0, x20
        mov     x2, x24
        MSG     "setTag:"
        cbnz    x24, 5f
        mov     x0, x28
        mov     x2, x22
        MSG     "isEqualToString:"
        tst     w0, #0xff
        b.eq    5f
        mov     x0, x20                         // the current one
        mov     x2, #1
        MSG     "setState:"
5:      add     x25, x27, #1
        b       Lbm_line
Lbm_next:
        cbnz    x24, Lbm_end
        mov     x24, #1                         // now the remote branches
        add     x0, sp, #24
        bl      _buf_clear
        mov     x0, #1
        add     x1, sp, #24
        bl      _git_branches
        b       Lbm_list
Lbm_end:
        mov     x0, x19
        bl      _menu_sep
        USTR    "New Branch…"
        mov     x1, x0
        mov     x0, x19
        SEL     x2, "newBranch:"
        bl      _menu_add
        mov     x0, x19                         // under the branch button
        mov     x2, #0
        FLOAT   d0, 0
        FLOAT   d1, -4
        LOAD    x3, g_branch_lbl
        MSG     "popUpMenuPositioningItem:atLocation:inView:"
        MSGTO   x19, "release"
        mov     x0, sp
        bl      _buf_free
        add     x0, sp, #24
        bl      _buf_free
9:      LEAVE

// - branchPick:(NSMenuItem *)item      switch to that branch
        .p2align 2
_m_branch_pick:
        ENTER
        mov     x19, x2
        mov     x0, x19
        MSG     "state"
        cbnz    x0, 9f                          // the current one
        mov     x0, x19
        MSG     "tag"
        mov     x20, x0
        mov     x0, x19
        MSG     "representedObject"
        mov     x1, x20
        bl      _switch_branch
9:      LEAVE

// switch_branch(NSString *name, u64 remote)      git switch, in the background
        .p2align 2
_switch_branch:
        ENTER   16
        mov     x19, x0
        mov     x20, x1
        bl      _repo_ready
        cbz     x0, 9f
        CLS     x0, NSNumber
        mov     x2, x20
        MSG     "numberWithBool:"
        str     x0, [sp, #8]
        str     x19, [sp]
        CLS     x0, NSArray
        mov     x2, sp
        mov     x3, #2
        MSG     "arrayWithObjects:count:"
        mov     x21, x0
        mov     x9, #6
        STORE   x9, g_op_kind
        USTR    "Switching to "
        mov     x2, x19
        MSG     "stringByAppendingString:"
        mov     x22, x0
        USTR    "…"
        mov     x2, x0
        mov     x0, x22
        MSG     "stringByAppendingString:"
        bl      _set_busy
        LOAD    x0, g_ctl
        SEL     x2, "bgSwitch:"
        mov     x3, x21
        MSG     "performSelectorInBackground:withObject:"
9:      LEAVE

// - newBranch:      New Branch… (⇧⌘N, the branch menu): a name, git switch -c
        .p2align 2
_m_new_branch:
        ENTER   48
        bl      _repo_ready
        cbz     x0, 9f
        ZBUF    0
        mov     x0, sp
        bl      _git_branch
        ldp     x0, x1, [sp]
        bl      _nsstr_bytes
        mov     x19, x0
        mov     x0, sp
        bl      _buf_free
        USTR    "It starts from "
        mov     x2, x19
        MSG     "stringByAppendingString:"
        mov     x19, x0
        USTR    ", and takes your uncommitted changes with it."
        mov     x2, x0
        mov     x0, x19
        MSG     "stringByAppendingString:"
        mov     x1, x0
        NSSTR   x0, "New Branch"
        NSSTR   x2, ""
        NSSTR   x3, "Create"
        NSSTR   x4, "Cancel"
        mov     x5, #0
        add     x6, sp, #32
        bl      _prompt_text
        cbnz    x0, 9f
        ldr     x0, [sp, #32]
        MSG     "length"
        cbz     x0, 9f
        ldr     x0, [sp, #32]
        bl      _create_branch
9:      LEAVE

// create_branch(NSString *name)      git switch -c NAME (quick: right here);
// spaces in the name become dashes
        .p2align 2
_create_branch:
        ENTER   32
        NSSTR   x2, " "
        NSSTR   x3, "-"
        MSG     "stringByReplacingOccurrencesOfString:withString:"
        mov     x19, x0
        ZBUF    0
        mov     x0, x19
        MSG     "UTF8String"
        mov     x1, sp
        bl      _git_new_branch
        mov     x20, x0
        mov     x0, sp
        mov     x1, x20
        mov     x2, #0
        bl      _git_summary
        bl      _nsstr_bytes
        mov     x21, x0
        mov     x1, #COL_ERR
        cbnz    x20, 1f
        USTR    "✓ "
        mov     x2, x21
        MSG     "stringByAppendingString:"
        mov     x21, x0
        mov     x1, #COL_OK
1:      mov     x0, x21
        bl      _set_status
        mov     x0, #1
        bl      _refresh
        mov     x0, sp
        bl      _buf_free
        LEAVE

// ---------------------------------------------------------- fetching

// fetch_auto()     a tab was shown, Plumb came to the front, ⌘R, the timer:
// fetch, unless this tab did in the last minute
        .globl  _fetch_auto
        .p2align 2
_fetch_auto:
        mov     x0, #0
        b       _fetch_start

// - fetch:      Repository > Fetch (⇧⌘T): now, and say how it went
        .p2align 2
_m_fetch:
        mov     x0, #1
        b       _fetch_start

// fetch_start(u64 manual)      git fetch for the active tab, in the background
        .p2align 2
_fetch_start:
        ENTER   16
        mov     x19, x0
        bl      _is_test_mode                   // (tests: only when asked to)
        cbz     x0, 1f
        cbz     x19, 9f
1:      LOAD    x9, g_tab_root
        cbz     x9, 8f
        LOAD    x9, g_norepo
        cbnz    x9, 8f
        LOAD    x9, g_fetching
        cbnz    x9, 8f
        LOAD    x9, g_busy
        cbnz    x9, 8f
        bl      _CFAbsoluteTimeGetCurrent
        str     d0, [sp]
        cbnz    x19, 2f
        ADDR    x9, g_fetch_last                // fetched in the last minute?
        ldr     d1, [x9]
        fsub    d2, d0, d1
        FLOAT   d3, 60
        fcmp    d2, d3
        b.lt    9f
2:      ldr     d0, [sp]
        ADDR    x9, g_fetch_last
        str     d0, [x9]
        mov     x9, #1
        STORE   x9, g_fetching
        STORE   x19, g_fetch_manual
        cbz     x19, 3f
        USTR    "Fetching…"
        mov     x1, #COL_DIM
        bl      _set_status
3:      bl      _git_root
        bl      _nsstr_utf8
        mov     x3, x0
        LOAD    x0, g_ctl
        SEL     x2, "fetchBg:"
        MSG     "performSelectorInBackground:withObject:"
        b       9f
8:      cbz     x19, 9f
        bl      _NSBeep
9:      LEAVE

// - fetchBg:(NSString *root)      background: git fetch -> fetchDone:
// [root, status, output]
        .p2align 2
_m_fetch_bg:
        ENTER   48
        mov     x19, x2
        bl      _objc_autoreleasePoolPush
        mov     x20, x0
        ZBUF    0
        mov     x0, x19
        MSG     "UTF8String"
        mov     x1, sp
        bl      _git_fetch
        mov     x21, x0
        str     x19, [sp, #24]
        CLS     x0, NSNumber
        mov     x2, x21
        MSG     "numberWithLongLong:"
        str     x0, [sp, #32]
        ldp     x0, x1, [sp]
        bl      _nsstr_bytes
        str     x0, [sp, #40]
        CLS     x0, NSArray
        add     x2, sp, #24
        mov     x3, #3
        MSG     "arrayWithObjects:count:"
        mov     x3, x0
        LOAD    x0, g_ctl
        SEL     x2, "fetchDone:"
        mov     x4, #0
        MSG     "performSelectorOnMainThread:withObject:waitUntilDone:"
        mov     x0, sp
        bl      _buf_free
        mov     x0, x20
        bl      _objc_autoreleasePoolPop
        LEAVE

// - fetchDone:      main thread: the counts again (if that tab is still the
// active one); a fetch that was asked for says how it went
        .p2align 2
_m_fetch_done:
        ENTER
        mov     x19, x2
        STORE   xzr, g_fetching
        LOAD    x20, g_fetch_manual
        STORE   xzr, g_fetch_manual
        LOAD    x9, g_tab_root
        cbz     x9, 9f
        mov     x0, x19
        mov     x2, #0
        MSG     "objectAtIndex:"
        mov     x21, x0
        bl      _git_root
        bl      _nsstr_utf8
        mov     x2, x21
        MSG     "isEqualToString:"
        tst     w0, #0xff
        b.eq    9f                              // another tab by now
        cbz     x20, 3f
        mov     x0, x19
        mov     x2, #1
        MSG     "objectAtIndex:"
        MSG     "longLongValue"
        cbnz    x0, 2f
        USTR    "✓ Fetched"
        mov     x1, #COL_OK
        bl      _set_status
        b       3f
2:      USTR    "Fetch failed (hover for git's output)"
        mov     x1, #COL_ERR
        bl      _set_status
        mov     x0, x19
        mov     x2, #2
        MSG     "objectAtIndex:"
        mov     x2, x0
        LOAD    x0, g_status_lbl
        MSG     "setToolTip:"
3:      LOAD    x9, g_busy
        cbnz    x9, 4f
        mov     x0, #1                          // ahead / behind, as of now
        bl      _refresh
4:      LOAD    x9, g_snap_fetch                // self-test: print, exit
        cbz     x9, 9f
        bl      _auto_report
9:      LEAVE

// fetch_launch()      every 3 minutes: fetch_auto
        .globl  _fetch_launch
        .p2align 2
_fetch_launch:
        ENTER
        LOAD    x0, g_ctl
        SEL     x2, "fetchTick:"
        mov     x3, #0
        FLOAT   d0, 180
        MSG     "performSelector:withObject:afterDelay:"
        LEAVE

        .p2align 2
_m_fetch_tick:
        ENTER
        bl      _fetch_launch
        bl      _fetch_auto
        LEAVE

// ==================================================================== remote folders
//
// A tab's root can be "ssh://host/path" (File > Open Remote…): git.s then
// runs every command there, through one shared ssh connection. Instead of
// FSEvents, the active remote tab is checked every 3 seconds (15 while Plumb
// is in the background): one ssh command prints a checksum of git's status,
// HEAD, the upstream, the top folder and the open files, and only a change
// refreshes the tab. Until a check gets an answer (and while the host can't
// be reached) the tab doesn't run git on the main thread at all, so a dead
// network never freezes Plumb; the checks go on and bring it back.

// u64 remote_gate()      1: the active tab may run git now (a local one, a
// test, or a remote host that answered the last check)
        .p2align 2
_remote_gate:
        ENTER
        bl      _git_root
        bl      _is_remote_root
        cbz     x0, 1f
        bl      _is_test_mode
        cbnz    x0, 1f
        LOAD    x9, g_remote_ok
        LOAD    x10, g_remote_down
        bic     x0, x9, x10
        and     x0, x0, #1
        LEAVE
1:      mov     x0, #1
        LEAVE

// remote_watch_start() / remote_watch_stop()      the active tab's checks
        .p2align 2
_remote_watch_start:
        ENTER
        bl      _remote_watch_stop
        mov     x0, #0
        bl      _remote_schedule
        LEAVE

        .p2align 2
_remote_watch_stop:
        ENTER
        CLS     x0, NSObject
        LOAD    x2, g_ctl
        SEL     x3, "remotePoll:"
        mov     x4, #0
        MSG     "cancelPreviousPerformRequestsWithTarget:selector:object:"
        LEAVE

// remote_schedule(u64 seconds)      the next check (not in tests)
        .p2align 2
_remote_schedule:
        ENTER
        mov     x19, x0
        bl      _is_test_mode
        cbnz    x0, 9f
        bl      _remote_watch_stop
        ucvtf   d0, x19
        LOAD    x0, g_ctl
        SEL     x2, "remotePoll:"
        mov     x3, #0
        MSG     "performSelector:withObject:afterDelay:"
9:      LEAVE

// - remotePoll:      check the active remote tab (in the background)
        .p2align 2
_m_remote_poll:
        ENTER   32
        LOAD    x9, g_tab_root
        cbz     x9, 9f
        bl      _git_root
        mov     x19, x0
        bl      _is_remote_root
        cbz     x0, 9f
        LOAD    x9, g_rpoll_busy                // one still running (maybe another
        cbz     x9, 1f                          // tab's): again in a second
        mov     x0, #1
        bl      _remote_schedule
        b       9f
1:      mov     x9, #1
        STORE   x9, g_rpoll_busy
        mov     x0, x19                         // [root, selected file, editor's file]
        bl      _nsstr_utf8
        str     x0, [sp]
        LOAD    x0, g_sel_path
        bl      _nsstr_utf8
        str     x0, [sp, #8]
        LOAD    x0, g_explorer
        bl      _ex_file
        cbnz    x0, 2f
        NSSTR   x0, ""
2:      str     x0, [sp, #16]
        CLS     x0, NSArray
        mov     x2, sp
        mov     x3, #3
        MSG     "arrayWithObjects:count:"
        mov     x3, x0
        LOAD    x0, g_ctl
        SEL     x2, "remotePollBg:"
        MSG     "performSelectorInBackground:withObject:"
9:      LEAVE

// - remotePollBg:      background: the check's ssh command -> remotePolled:
// [root, status, output]
        .p2align 2
_m_remote_poll_bg:
        ENTER   112                             // argv [sp]   output [sp + 64]   result [sp + 88]
        mov     x19, x2
        bl      _objc_autoreleasePoolPush
        mov     x20, x0
        ZBUF    64
        mov     x0, x19
        mov     x2, #0
        MSG     "objectAtIndex:"
        str     x0, [sp, #88]
        MSG     "UTF8String"
        mov     x21, x0
        mov     x0, x19
        mov     x2, #1
        MSG     "objectAtIndex:"
        MSG     "UTF8String"
        mov     x22, x0
        mov     x0, x19
        mov     x2, #2
        MSG     "objectAtIndex:"
        MSG     "UTF8String"
        mov     x23, x0
        CSTR    x9, "sh"
        str     x9, [sp]
        CSTR    x9, "-c"
        str     x9, [sp, #8]
        ADDR    x9, Lremote_check
        str     x9, [sp, #16]
        CSTR    x9, "sh"
        str     x9, [sp, #24]
        str     x22, [sp, #32]
        str     x23, [sp, #40]
        str     xzr, [sp, #48]
        mov     x0, x21
        mov     x1, sp
        add     x2, sp, #64
        mov     x3, #1
        bl      _git_run_in
        mov     x2, x0
        CLS     x0, NSNumber
        MSG     "numberWithLongLong:"
        str     x0, [sp, #96]
        ldp     x0, x1, [sp, #64]
        bl      _nsstr_bytes
        str     x0, [sp, #104]
        CLS     x0, NSArray
        add     x2, sp, #88
        mov     x3, #3
        MSG     "arrayWithObjects:count:"
        mov     x3, x0
        LOAD    x0, g_ctl
        SEL     x2, "remotePolled:"
        mov     x4, #0
        MSG     "performSelectorOnMainThread:withObject:waitUntilDone:"
        add     x0, sp, #64
        bl      _buf_free
        mov     x0, x20
        bl      _objc_autoreleasePoolPop
        LEAVE

// - remotePolled:      main thread: reachable? a repository? changed?
        .p2align 2
_m_remote_polled:
        ENTER
        mov     x19, x2
        STORE   xzr, g_rpoll_busy
        LOAD    x9, g_tab_root
        cbz     x9, 9f
        mov     x0, x19
        mov     x2, #0
        MSG     "objectAtIndex:"
        mov     x20, x0
        bl      _git_root
        bl      _nsstr_utf8
        mov     x2, x20
        MSG     "isEqualToString:"
        tst     w0, #0xff
        b.eq    9f                              // another tab by now (it has its own)
        mov     x0, x19
        mov     x2, #1
        MSG     "objectAtIndex:"
        MSG     "longLongValue"
        mov     x21, x0
        mov     x0, x19
        mov     x2, #2
        MSG     "objectAtIndex:"
        mov     x22, x0                         // the output
        cbz     x21, Lrp_ok
        LOAD    x9, g_remote_down               // can't reach it (or the folder's gone)
        cbnz    x9, 1f
        mov     x9, #1
        STORE   x9, g_remote_down
        LOAD    x0, g_explorer
        mov     x1, #1
        bl      _ex_hold
        USTR    "Can't reach the server: retrying (hover for why)"
        mov     x1, #COL_ERR
        bl      _set_status
        LOAD    x0, g_commit_btn                // nothing to do until it answers
        mov     x2, #0
        MSG     "setEnabled:"
        LOAD    x0, g_push_btn
        mov     x2, #0
        MSG     "setEnabled:"
        LOAD    x0, g_status_lbl
        mov     x2, x22
        MSG     "setToolTip:"
        mov     x9, #-1                         // (redrawn when it's back)
        STORE   x9, g_view_mode
        USTR    "Can't reach the server. Plumb checks again every few seconds."
        bl      _make_message
        bl      _set_content
1:      mov     x0, #10
        bl      _remote_schedule
        b       9f
Lrp_ok:
        mov     x0, x22                         // a repository there (git init, a
        NSSTR   x2, "repo"                      // removed .git)?
        MSG     "hasPrefix:"
        and     x23, x0, #1
        eor     x23, x23, #1                    // 1: not a repository
        LOAD    x9, g_norepo
        cmp     x9, x23
        b.eq    2f
        mov     x0, x23
        bl      _tab_set_norepo
        LOAD    x0, g_rfp                       // (refresh it all)
        bl      _objc_release
        STORE   xzr, g_rfp
2:      LOAD    x9, g_remote_ok
        LOAD    x10, g_remote_down
        cbz     x9, 3f
        cbz     x10, 4f
3:      mov     x9, #1                          // answered (again)
        STORE   x9, g_remote_ok
        STORE   xzr, g_remote_down
        LOAD    x0, g_explorer
        mov     x1, #0
        bl      _ex_hold
        NSSTR   x0, ""
        mov     x1, #COL_DIM
        bl      _set_status
        mov     x0, x22
        bl      _remote_fp_store
        mov     x0, #1
        bl      _refresh
        b       5f
4:      LOAD    x0, g_rfp                       // changed since the last check?
        mov     x2, x22
        MSG     "isEqualToString:"
        tst     w0, #0xff
        b.ne    5f
        mov     x0, x22
        bl      _remote_fp_store
        mov     x0, #0
        bl      _refresh
5:      LOAD    x0, g_app                       // the next check
        MSG     "isActive"
        tst     w0, #0xff
        mov     x0, #3
        mov     x9, #15
        csel    x0, x0, x9, ne
        bl      _remote_schedule
9:      LEAVE

// remote_fp_store(NSString *fingerprint)
        .p2align 2
_remote_fp_store:
        ENTER
        bl      _objc_retain
        mov     x19, x0
        LOAD    x0, g_rfp
        bl      _objc_release
        STORE   x19, g_rfp
        LEAVE

// - openRemote:      File > Open Remote… (⇧⌘O): pick a host and a folder
// (remote.s), open a tab for it
        .p2align 2
_m_open_remote:
        ENTER   32                              // [sp] remote_resolve's
        LOAD    x9, g_busy
        cbnz    x9, 8f
        bl      _tabs_full
        cbnz    x0, 8f
        bl      _remote_pick
        cbz     x0, 9f
        mov     x19, x0                         // HOST:FOLDER
        USTR    "Connecting…"
        mov     x1, #COL_DIM
        bl      _set_status
        LOAD    x0, g_window
        MSG     "displayIfNeeded"
        mov     x0, x19
        mov     x1, sp
        bl      _remote_resolve
        mov     x20, x0
        NSSTR   x0, ""
        mov     x1, #COL_DIM
        bl      _set_status
        cbz     x20, 2f
        mov     x0, x20                         // found: its tab
        MSG     "UTF8String"
        ldr     x1, [sp]
        bl      _tab_open_root
        b       9f
2:      USTR    "\n\nPlumb uses ssh without passwords: ssh HOST has to work in Terminal (a key in the agent or in ~/.ssh/config, and the host known from an earlier connection)."
        mov     x2, x0
        ldr     x0, [sp, #8]
        MSG     "stringByAppendingString:"
        mov     x20, x0
        NSSTR   x0, "Couldn't open "
        mov     x2, x19
        MSG     "stringByAppendingString:"
        mov     x1, x20
        bl      _show_alert
        b       9f
8:      bl      _NSBeep
9:      LEAVE

// NSString *remote_resolve(NSString *spec, id out[2])     HOST:FOLDER (or
// ssh://…) -> the root of its repository, or (not one) of the folder:
// "ssh://HOST/abs/path"; out[0] = 1 if it isn't a repository. nil if that
// failed: out[1] = what ssh or the shell said.
        .globl  _remote_resolve
        .p2align 2
_remote_resolve:
        ENTER   64                              // [sp] argv   [sp + 32] output
        mov     x19, x0
        mov     x28, x1
        mov     x0, x19                         // "ssh://…" as it is
        NSSTR   x2, "ssh://"
        MSG     "hasPrefix:"
        tst     w0, #0xff
        b.eq    2f
        mov     x20, x19                        // the root to try
        mov     x0, x19                         // its "ssh://host" part: up to the
        MSG     "length"                        // first "/" after "ssh://"
        sub     x5, x0, #6
        mov     x4, #6
        mov     x0, x19
        NSSTR   x2, "/"
        mov     x3, #2                          // NSLiteralSearch, in (6, length - 6)
        MSG     "rangeOfString:options:range:"
        mov     x9, #0x7fffffffffffffff
        cmp     x0, x9
        b.ne    11f
        mov     x0, x19
        MSG     "length"
11:     mov     x2, x0
        mov     x0, x19
        MSG     "substringToIndex:"
        mov     x21, x0
        b       4f
2:      mov     x0, x19                         // HOST:FOLDER
        NSSTR   x2, ":"
        MSG     "rangeOfString:"
        mov     x22, x0
        mov     x9, #0x7fffffffffffffff
        mov     x21, x19                        // (no colon: the home folder)
        NSSTR   x23, ""
        cmp     x22, x9
        b.eq    3f
        mov     x0, x19
        mov     x2, x22
        MSG     "substringToIndex:"
        mov     x21, x0
        mov     x0, x19
        add     x2, x22, #1
        MSG     "substringFromIndex:"
        mov     x23, x0
3:      NSSTR   x0, "ssh://"
        mov     x2, x21
        MSG     "stringByAppendingString:"
        mov     x21, x0                         // "ssh://HOST"
        mov     x0, x23
        MSG     "length"
        cbnz    x0, 31f
        NSSTR   x23, "~"
31:     mov     x0, x23                         // "~/x" -> "/~/x", "x" -> "/~/x"
        NSSTR   x2, "/"
        MSG     "hasPrefix:"
        tst     w0, #0xff
        b.ne    33f
        mov     x0, x23
        NSSTR   x2, "~"
        MSG     "hasPrefix:"
        tst     w0, #0xff
        NSSTR   x0, "/~/"
        b.eq    32f
        NSSTR   x0, "/"
32:     mov     x2, x23
        MSG     "stringByAppendingString:"
        mov     x23, x0
33:     mov     x0, x21
        mov     x2, x23
        MSG     "stringByAppendingString:"
        mov     x20, x0
4:      CSTR    x9, "sh"                        // where is it, is it a repository?
        str     x9, [sp]
        CSTR    x9, "-c"
        str     x9, [sp, #8]
        ADDR    x9, Lremote_where
        str     x9, [sp, #16]
        str     xzr, [sp, #24]
        stp     xzr, xzr, [sp, #32]
        str     xzr, [sp, #48]
        mov     x0, x20
        MSG     "UTF8String"
        mov     x1, sp
        add     x2, sp, #32
        mov     x3, #1
        bl      _git_run_in
        mov     x22, x0
        ldp     x0, x1, [sp, #32]
        bl      _nsstr_bytes
        mov     x23, x0                         // what it said
        add     x0, sp, #32
        bl      _buf_free
        CLS     x0, NSCharacterSet
        MSG     "whitespaceAndNewlineCharacterSet"
        mov     x2, x0
        mov     x0, x23
        MSG     "stringByTrimmingCharactersInSet:"
        str     x0, [x28, #8]
        cbnz    x22, 8f
        mov     x0, x23
        NSSTR   x1, "PLUMB-TOP "
        bl      _marker_value
        mov     x24, #0                         // a repository
        cbnz    x0, 5f
        mov     x24, #1                         // just a folder
        mov     x0, x23
        NSSTR   x1, "PLUMB-DIR "
        bl      _marker_value
        cbz     x0, 8f
5:      str     x24, [x28]
        mov     x2, x0
        mov     x0, x21
        MSG     "stringByAppendingString:"
        LEAVE
8:      mov     x0, #0
        LEAVE

// resolve_test()      --resolve-remote SPEC: print what remote_resolve says, exit
        .p2align 2
_resolve_test:
        ENTER   16
        LOAD    x0, g_resolve_test
        bl      _nsstr_utf8
        mov     x1, sp
        bl      _remote_resolve
        cbz     x0, 1f
        MSG     "UTF8String"
        bl      _puts
        CSTR    x0, "repository"
        ldr     x9, [sp]
        cbz     x9, 2f
        CSTR    x0, "not a repository"
        b       2f
1:      CSTR    x0, "failed:"
        bl      _puts
        ldr     x0, [sp, #8]
        MSG     "UTF8String"
2:      bl      _puts
        mov     w0, #0
        bl      _exit

// NSString *marker_value(NSString *text, NSString *marker)      the rest of the
// line after marker, or nil
        .p2align 2
_marker_value:
        ENTER
        mov     x19, x0
        mov     x20, x1
        mov     x2, x20
        MSG     "rangeOfString:"
        mov     x9, #0x7fffffffffffffff
        cmp     x0, x9
        b.eq    8f
        add     x2, x0, x1
        mov     x0, x19
        MSG     "substringFromIndex:"
        mov     x19, x0
        NSSTR   x2, "\n"
        MSG     "rangeOfString:"
        mov     x9, #0x7fffffffffffffff
        cmp     x0, x9
        b.eq    1f
        mov     x2, x0
        mov     x0, x19
        MSG     "substringToIndex:"
        mov     x19, x0
1:      mov     x0, x19
        MSG     "length"
        cbz     x0, 8f
        mov     x0, x19
        LEAVE
8:      mov     x0, #0
        LEAVE

// NSString *remote_title(const char *root, NSString *name)      "name · host"
        .globl  _remote_title
        .p2align 2
_remote_title:
        ENTER
        mov     x19, x0
        mov     x20, x1
        add     x0, x19, #6                     // host: after "ssh://" and any "user@",
        mov     x21, x0                         // up to ":port" or "/"
1:      ldrb    w9, [x0]
        cbz     w9, 3f
        cmp     w9, #'/'
        b.eq    3f
        cmp     w9, #'@'
        b.ne    2f
        add     x21, x0, #1
2:      add     x0, x0, #1
        b       1b
3:      mov     x22, x21
4:      ldrb    w9, [x22]
        cbz     w9, 5f
        cmp     w9, #'/'
        b.eq    5f
        cmp     w9, #':'
        b.eq    5f
        add     x22, x22, #1
        b       4b
5:      mov     x0, x21
        sub     x1, x22, x21
        bl      _nsstr_bytes
        mov     x21, x0
        USTR    " · "
        mov     x2, x0
        mov     x0, x20
        MSG     "stringByAppendingString:"
        mov     x2, x21
        MSG     "stringByAppendingString:"
        LEAVE

// ==================================================================== watching

// FSEvents on the repository folder (including .git, so commits, checkouts
// and pulls made elsewhere show up too). Callbacks arrive on the main queue.
        .globl  _start_watch
        .p2align 2
_start_watch:
        ENTER
        bl      _git_root                       // a remote folder: polled (remote_poll)
        bl      _is_remote_root
        cbz     x0, 0f
        bl      _remote_watch_start
        LEAVE
0:      bl      _git_root
        bl      _nsstr_utf8
        mov     x2, x0
        CLS     x0, NSArray
        MSG     "arrayWithObject:"
        mov     x3, x0                          // paths to watch
        mov     x0, #0                          // default allocator
        ADDR    x1, _fs_callback
        mov     x2, #0                          // no context
        mov     x4, #-1                         // kFSEventStreamEventIdSinceNow
        fmov    d0, #0.25                       // latency (s): coalesces bursts
        mov     x5, #2                          // kFSEventStreamCreateFlagNoDefer
        bl      _FSEventStreamCreate
        mov     x19, x0
        STORE   x19, g_fs_stream
        cbz     x19, 1f
        GOTADDR x1, __dispatch_main_q
        mov     x0, x19
        bl      _FSEventStreamSetDispatchQueue
        mov     x0, x19
        bl      _FSEventStreamStart
1:      LEAVE

// Stop watching (the tab is going to the background or closing).
        .globl  _stop_watch
        .p2align 2
_stop_watch:
        ENTER
        bl      _remote_watch_stop
        LOAD    x19, g_fs_stream
        cbz     x19, 1f
        STORE   xzr, g_fs_stream
        mov     x0, x19
        bl      _FSEventStreamStop
        mov     x0, x19
        bl      _FSEventStreamInvalidate
        mov     x0, x19
        bl      _FSEventStreamRelease
1:      LEAVE

        .p2align 2
_fs_callback:
        ENTER
        bl      _objc_autoreleasePoolPush
        mov     x19, x0
        mov     x0, #0
        bl      _refresh
        mov     x0, x19
        bl      _objc_autoreleasePoolPop
        LEAVE

// dock_icon()      run as ./plumb (not from Plumb.app), the Dock would show
// a generic icon: use icon/AppIcon.icns from next to the binary
        .p2align 2
_dock_icon:
        ENTER
        CLS     x0, NSBundle
        MSG     "mainBundle"
        mov     x19, x0
        MSG     "bundlePath"
        MSG     "pathExtension"
        NSSTR   x2, "app"
        MSG     "isEqualToString:"
        tst     w0, #0xff
        b.ne    9f                              // the app has its own (CFBundleIconFile)
        mov     x0, x19
        MSG     "executablePath"
        MSG     "stringByDeletingLastPathComponent"
        NSSTR   x2, "icon/AppIcon.icns"
        MSG     "stringByAppendingPathComponent:"
        mov     x20, x0
        CLS     x0, NSImage
        MSG     "alloc"
        mov     x2, x20
        MSG     "initWithContentsOfFile:"
        cbz     x0, 9f
        mov     x2, x0
        LOAD    x0, g_app
        MSG     "setApplicationIconImage:"
9:      LEAVE

// ==================================================================== tabs (main.s side)
//
// tabs.s keeps one copy of these variables per window tab and swaps them in
// and out of the globals when the active tab changes. In flight work (a
// commit or push: g_busy, g_op_*) is not per tab: tabs.s waits for it.

// x0, x1 = start, end of {address, size} pairs
        .globl  _main_tab_table
        .p2align 2
_main_tab_table:
        ADDR    x0, Ltab_vars
        ADDR    x1, Ltab_vars_end
        ret

        .globl  _is_test_mode                   // snapshot / self-test: no session
        .p2align 2
_is_test_mode:
        LOAD    x0, g_snapshot
        LOAD    x9, g_auto
        orr     x0, x0, x9
        LOAD    x9, g_watchlog
        orr     x0, x0, x9
        LOAD    x9, _g_upd_test
        orr     x0, x0, x9
        LOAD    x9, g_pk_test
        orr     x0, x0, x9
        ret

// layout_get(double out[3])     sidebar width, message box height, file list height
        .globl  _layout_get
        .p2align 2
_layout_get:
        ENTER
        mov     x19, x0
        LOAD    x0, g_left
        MSG     "frame"
        str     d2, [x19]
        LOAD    x0, g_msg_scroll
        MSG     "frame"
        str     d3, [x19, #8]
        LOAD    x0, g_left_split
        MSG     "subviews"
        MSG     "firstObject"
        MSG     "frame"
        str     d3, [x19, #16]
        LEAVE

// layout_set(const double in[3])      (0 = leave that one alone)
        .globl  _layout_set
        .p2align 2
_layout_set:
        ENTER
        mov     x19, x0
        ldr     d0, [x19]
        fcmp    d0, #0.0
        b.le    1f
        LOAD    x0, g_main_split
        mov     x2, #0
        MSG     "setPosition:ofDividerAtIndex:"
1:      ldr     d0, [x19, #8]
        fcmp    d0, #0.0
        b.le    2f
        bl      _msg_set_height
2:      ldr     d0, [x19, #16]
        fcmp    d0, #0.0
        b.le    3f
        LOAD    x0, g_left_split
        mov     x2, #0
        MSG     "setPosition:ofDividerAtIndex:"
3:      LEAVE

.macro TVAR reg, var                    // reg = that tab's copy of var (x19 = tab)
        mov     x0, x19
        ADDR    x1, \var
        bl      _tab_var
        ldr     \reg, [x0]
.endm

// NSDictionary *tab_dict(tab)      what the session keeps of a tab
        .globl  _tab_dict
        .p2align 2
_tab_dict:
        ENTER   128                             // objects [sp], keys [sp + 64]
        mov     x19, x0
        TVAR    x0, _g_git_root
        bl      _nsstr_utf8
        str     x0, [sp]
        NSSTR   x9, "Path"
        str     x9, [sp, #64]
        TVAR    x0, g_msg_field
        MSG     "string"
        mov     x2, x0
        NSSTR   x0, ""
        cbz     x2, 1f
        CLS     x0, NSString                    // a copy: the text view's string is live
        MSG     "stringWithString:"
1:      str     x0, [sp, #8]
        NSSTR   x9, "Message"
        str     x9, [sp, #72]
        TVAR    x0, g_msg_scroll
        MSG     "frame"
        fmov    d0, d3
        CLS     x0, NSNumber
        MSG     "numberWithDouble:"
        str     x0, [sp, #16]
        NSSTR   x9, "BoxHeight"
        str     x9, [sp, #80]
        TVAR    x0, g_left
        MSG     "frame"
        fmov    d0, d2
        CLS     x0, NSNumber
        MSG     "numberWithDouble:"
        str     x0, [sp, #24]
        NSSTR   x9, "SidebarWidth"
        str     x9, [sp, #88]
        TVAR    x0, g_left_split
        MSG     "subviews"
        MSG     "firstObject"
        MSG     "frame"
        fmov    d0, d3
        CLS     x0, NSNumber
        MSG     "numberWithDouble:"
        str     x0, [sp, #32]
        NSSTR   x9, "ListHeight"
        str     x9, [sp, #96]
        TVAR    x2, g_mode                      // the sidebar: 0 Source Control, 1 Explorer
        CLS     x0, NSNumber
        MSG     "numberWithUnsignedLongLong:"
        str     x0, [sp, #40]
        NSSTR   x9, "View"
        str     x9, [sp, #104]
        TVAR    x0, g_explorer                  // the file open in the editor
        bl      _ex_file
        cbnz    x0, 2f
        NSSTR   x0, ""
2:      str     x0, [sp, #48]
        NSSTR   x9, "File"
        str     x9, [sp, #112]
        CLS     x0, NSDictionary
        mov     x2, sp
        add     x3, sp, #64
        mov     x4, #7
        MSG     "dictionaryWithObjects:forKeys:count:"
        LEAVE

// tab_apply(NSDictionary *saved)    a restored tab's layout and message
        .globl  _tab_apply
        .p2align 2
_tab_apply:
        ENTER   32
        mov     x19, x0
        mov     x0, x19
        NSSTR   x2, "SidebarWidth"
        MSG     "objectForKey:"
        MSG     "doubleValue"
        str     d0, [sp]
        mov     x0, x19
        NSSTR   x2, "BoxHeight"
        MSG     "objectForKey:"
        MSG     "doubleValue"
        str     d0, [sp, #8]
        mov     x0, x19
        NSSTR   x2, "ListHeight"
        MSG     "objectForKey:"
        MSG     "doubleValue"
        str     d0, [sp, #16]
        mov     x0, sp
        bl      _layout_set
        mov     x0, x19
        NSSTR   x2, "Message"
        MSG     "objectForKey:"
        mov     x20, x0
        cbz     x20, 1f
        CLS     x2, NSString
        MSG     "isKindOfClass:"
        tst     w0, #0xff
        b.eq    1f
        LOAD    x0, g_msg_field
        mov     x2, x20
        MSG     "setString:"
1:      mov     x0, x19                         // the file that was open in the editor
        NSSTR   x2, "File"
        MSG     "objectForKey:"
        mov     x20, x0
        cbz     x20, 2f
        CLS     x2, NSString
        MSG     "isKindOfClass:"
        tst     w0, #0xff
        b.eq    2f
        LOAD    x0, g_explorer
        mov     x1, x20
        bl      _ex_open
2:      mov     x0, x19                         // and which sidebar was shown
        NSSTR   x2, "View"
        MSG     "objectForKey:"
        MSG     "integerValue"
        cmp     x0, #1
        b.ne    9f
        STORE   x0, g_mode
        bl      _mode_apply
9:      LEAVE

// ==================================================================== test modes

// --snapshot: select a row, optionally turn on Preview, draw the window
// content into a PNG and exit. Works without screen-recording permission
// because the app renders its own views.
        .p2align 2
_snapshot_mode:
        ENTER   32
        LOAD    x19, g_snap_row
        LOAD    x9, g_count
        cmp     x19, x9
        b.hs    1f
        CLS     x0, NSIndexSet
        mov     x2, x19
        MSG     "indexSetWithIndex:"
        mov     x2, x0
        LOAD    x0, g_table
        mov     x3, #0
        MSG     "selectRowIndexes:byExtendingSelection:"
        LOAD    x9, g_snap_preview
        cbz     x9, 1f
        mov     x9, #1
        STORE   x9, g_preview_on
        LOAD    x0, g_preview_btn
        mov     x2, #1
        MSG     "setState:"
1:      bl      _show_selected
        LOAD    x0, g_snap_expand               // GitHub Actions: open a run, select a row
        tbnz    x0, #63, 2f
        bl      _ac_snap_expand
2:      LOAD    x0, g_snap_acrow
        tbnz    x0, #63, 3f
        bl      _ac_snap_select
3:      LOAD    x0, g_snap_msg                  // message box: text, a drag of its grip
        cbz     x0, 4f
        bl      _nsstr_utf8
        mov     x2, x0
        LOAD    x0, g_msg_field
        MSG     "setString:"
4:      LOAD    x0, g_snap_grip
        cbz     x0, 5f
        bl      _snap_drag_grip
5:      LOAD    x0, g_snap_open                 // --open FILE: in the editor
        cbz     x0, 6f
        bl      _nsstr_utf8
        mov     x1, x0
        LOAD    x0, g_explorer
        bl      _ex_open
        mov     x9, #1
        STORE   x9, g_snap_explorer
        LOAD    x9, g_snap_preview              // --preview: a Markdown file rendered
        cbz     x9, 51f
        LOAD    x0, g_explorer
        bl      _ex_toggle_preview
51:     LOAD    x0, g_snap_type                 // --type TEXT, --save
        cbz     x0, 6f
        bl      _nsstr_utf8
        mov     x1, x0
        LOAD    x0, g_explorer
        bl      _ex_test_type
        LOAD    x9, g_snap_save
        cbz     x9, 6f
        LOAD    x0, g_explorer
        bl      _ex_save
6:      LOAD    x9, g_snap_explorer             // --explorer: the Explorer
        cbz     x9, 7f
        mov     x9, #1
        STORE   x9, g_mode
        bl      _mode_apply
7:      LOAD    x0, g_snapshot
        bl      _window_png
        mov     w0, #0
        bl      _exit

// window_png(const char *path)     the active window, title bar and all, as a PNG
        .globl  _window_png
        .p2align 2
_window_png:
        ENTER   32
        mov     x19, x0
        LOAD    x0, g_window
        MSG     "contentView"
        MSG     "superview"                     // the frame view: background + title bar
        mov     x20, x0
        MSG     "bounds"
        stp     d0, d1, [sp]
        stp     d2, d3, [sp, #16]
        mov     x0, x20
        MSG     "bitmapImageRepForCachingDisplayInRect:"
        mov     x21, x0
        ldp     d0, d1, [sp]
        ldp     d2, d3, [sp, #16]
        mov     x0, x20
        mov     x2, x21
        MSG     "cacheDisplayInRect:toBitmapImageRep:"
        CLS     x0, NSDictionary
        MSG     "dictionary"
        mov     x3, x0
        mov     x0, x21
        mov     x2, #4                          // NSBitmapImageFileTypePNG
        MSG     "representationUsingType:properties:"
        mov     x21, x0
        mov     x0, x19
        bl      _nsstr_utf8
        mov     x2, x0
        mov     x0, x21
        mov     x3, #1
        MSG     "writeToFile:atomically:"
        LEAVE

// snap_drag_grip(dy)    press, drag dy points down, release. The window is
// never on screen here, so NSWindow drops mouse events: check that a click
// at the grip hit-tests to it, then hand it the events directly.
        .p2align 2
_snap_drag_grip:
        ENTER   32
        scvtf   d0, x0
        str     d0, [sp, #16]
        LOAD    x0, g_grip                      // the grip's centre, in window coordinates
        FLOAT   d0, 6
        FLOAT   d1, 6
        mov     x2, #0
        MSG     "convertPoint:toView:"
        stp     d0, d1, [sp]
        LOAD    x0, g_window                    // is the grip what a click there hits?
        MSG     "contentView"
        ldp     d0, d1, [sp]
        MSG     "hitTest:"
        LOAD    x9, g_grip
        cmp     x0, x9
        b.eq    1f
        CSTR    x0, "snapshot: a click on the grip does not reach it"
        bl      _puts
1:      mov     x0, #1                          // NSEventTypeLeftMouseDown
        ldp     d0, d1, [sp]
        bl      _snap_mouse
        mov     x2, x0
        LOAD    x0, g_grip
        MSG     "mouseDown:"
        ldp     d0, d1, [sp]
        ldr     d2, [sp, #16]
        fsub    d1, d1, d2
        mov     x0, #6                          // NSEventTypeLeftMouseDragged
        bl      _snap_mouse
        mov     x2, x0
        LOAD    x0, g_grip
        MSG     "mouseDragged:"
        ldp     d0, d1, [sp]
        ldr     d2, [sp, #16]
        fsub    d1, d1, d2
        mov     x0, #2                          // NSEventTypeLeftMouseUp
        bl      _snap_mouse
        mov     x2, x0
        LOAD    x0, g_grip
        MSG     "mouseUp:"
        LEAVE

// NSEvent *snap_mouse(type, d0/d1 = point in the window)
        .p2align 2
_snap_mouse:
        ENTER   16
        mov     x19, x0
        stp     d0, d1, [sp]
        LOAD    x0, g_window
        MSG     "windowNumber"
        mov     x4, x0
        ldp     d0, d1, [sp]
        movi    d2, #0                          // timestamp
        fmov    s3, #1.0                        // pressure
        mov     x2, x19
        mov     x3, #0                          // modifier flags
        mov     x5, #0                          // context
        mov     x6, #0                          // event number
        mov     x7, #1                          // click count
        CLS     x0, NSEvent
        MSG     "mouseEventWithType:location:modifierFlags:timestamp:windowNumber:context:eventNumber:clickCount:pressure:"
        LEAVE

// --md FILE: print the HTML generated for a Markdown file.
        .p2align 2
_md_test_mode:
        ENTER   48
        ZBUF    0
        ZBUF    24
        LOAD    x0, g_mdtest
        mov     x1, sp
        bl      _read_file
        ldp     x0, x1, [sp]
        add     x2, sp, #24
        LOAD    x3, g_dark
        cmp     x3, #1                          // 1 = --dark, 2 = --light
        cset    x3, eq
        bl      _md_to_html
        mov     w0, #1
        ldp     x1, x2, [sp, #24]
        bl      _write
        mov     w0, #0
        bl      _exit

// ==================================================================== helpers

// NSString *nsstr_utf8(const char *s)      autoreleased; NULL -> @""
        .globl  _nsstr_utf8
        .p2align 2
_nsstr_utf8:
        ENTER
        mov     x19, x0
        cbz     x19, 1f
        CLS     x0, NSString
        mov     x2, x19
        MSG     "stringWithUTF8String:"
        cbnz    x0, 2f
1:      NSSTR   x0, ""
2:      LEAVE

// NSString *nsstr_bytes(const u8 *p, u64 n)    autoreleased; bad UTF-8 -> Latin-1
        .globl  _nsstr_bytes
        .p2align 2
_nsstr_bytes:
        ENTER
        mov     x19, x0
        mov     x20, x1
        CLS     x0, NSString
        MSG     "alloc"
        mov     x2, x19
        mov     x3, x20
        mov     x4, #4                          // NSUTF8StringEncoding
        MSG     "initWithBytes:length:encoding:"
        cbnz    x0, 1f
        CLS     x0, NSString
        MSG     "alloc"
        mov     x2, x19
        mov     x3, x20
        mov     x4, #5                          // NSISOLatin1StringEncoding
        MSG     "initWithBytes:length:encoding:"
        cbnz    x0, 1f
        NSSTR   x0, ""
        LEAVE
1:      MSG     "autorelease"
        LEAVE

// ==================================================================== data

// Global block literal + (light, dark) colors, see _dyn_color_invoke.
.macro DYNCOLOR light, dark
        .quad   __NSConcreteGlobalBlock
        .long   0x50000000                      // BLOCK_IS_GLOBAL | BLOCK_HAS_SIGNATURE
        .long   0
        .quad   _dyn_color_invoke
        .quad   l_dyn_desc
        .long   \light
        .long   \dark
.endm

        .section __DATA,__const
        .p2align 3
l_color_blocks:                                 // index = COL_* / SYN_*
        DYNCOLOR 0x1F2328FF, 0xE6EDF3FF         //  0 text (replaced by labelColor)
        DYNCOLOR 0x9B2393FF, 0xFF7AB2FF         //  1 keyword
        DYNCOLOR 0x3900A0FF, 0xDABAFFFF         //  2 type
        DYNCOLOR 0xC41A16FF, 0xFF8170FF         //  3 string
        DYNCOLOR 0x1C00CFFF, 0xD9C97CFF         //  4 number
        DYNCOLOR 0x5D6C79FF, 0x7F8C98FF         //  5 comment
        DYNCOLOR 0x643820FF, 0xFD8F3FFF         //  6 preprocessor / annotation
        DYNCOLOR 0x326D74FF, 0x67B7A4FF         //  7 function
        DYNCOLOR 0x0B4F79FF, 0x6BDFFFFF         //  8 key
        DYNCOLOR 0x0B4F79FF, 0x6BDFFFFF         //  9 heading
        DYNCOLOR 0x0E0EFFFF, 0x6699FFFF         // 10 link
        DYNCOLOR 0x8C959FFF, 0x6E7681FF         // 11 gutter
        DYNCOLOR 0x1A7F37FF, 0x3FB950FF         // 12 + marker
        DYNCOLOR 0xCF222EFF, 0xF85149FF         // 13 - marker
        DYNCOLOR 0x2EA04326, 0x2EA04340         // 14 added line background
        DYNCOLOR 0xF8514926, 0xF8514940         // 15 removed line background
        DYNCOLOR 0x0969DAFF, 0x4493F8FF         // 16 @@ separator
        DYNCOLOR 0x9A6700FF, 0xE2C08DFF         // 17 M
        DYNCOLOR 0x1A7F37FF, 0x73C991FF         // 18 A / U
        DYNCOLOR 0xCF222EFF, 0xF14C4CFF         // 19 D
        DYNCOLOR 0x8250DFFF, 0xBC8CFFFF         // 20 C (conflict)
        DYNCOLOR 0x59636EFF, 0x9198A1FF         // 21 dim (replaced by secondaryLabelColor)
        DYNCOLOR 0xCF222EFF, 0xF85149FF         // 22 error
        DYNCOLOR 0x1A7F37FF, 0x3FB950FF         // 23 ok
        DYNCOLOR 0xBF8700FF, 0xD29922FF         // 24 GitHub Actions: running

        .p2align 3
l_dyn_desc:                                     // block descriptor
        .quad   0
        .quad   40
        .quad   l_dyn_sig

        .section __TEXT,__cstring,cstring_literals
l_dyn_sig:      .asciz "@16@?0@8"               // NSColor *(^)(NSAppearance *)

        .data
        .p2align 3
        .globl  _g_colors
_g_colors:              .space COL_COUNT * 8
        .globl  _g_mono_font
_g_mono_font:           .quad 0
        .globl  _g_char_w
_g_char_w:              .double 7.0
g_app:                  .quad 0
g_ctl:                  .quad 0
        .globl  g_window, g_msg_field, g_busy, g_repo_arg, g_tabstest   // for tabs.s
        .globl  g_tab_root
        .globl  g_msg_scroll, g_left, g_left_split, g_ctl, g_table, g_count
g_window:               .quad 0         // the one window
g_tab_root:             .quad 0         // the active tab's view tree
g_left:                 .quad 0
g_main_split:           .quad 0         // left | right
g_branch_lbl:           .quad 0
g_msg_field:            .quad 0         // NSTextView (commit message)
g_msg_scroll:           .quad 0         // its scroll view (the box itself)
g_grip:                 .quad 0
g_grip_cursor:          .quad 0
g_grip_cls:             .quad 0
g_grip_y0:              .double 0       // drag start: mouse y, box height
g_grip_h0:              .double 0
g_left_split:           .quad 0         // file list / GitHub Actions
g_commit_btn:           .quad 0
g_push_btn:             .quad 0
g_changes_lbl:          .quad 0
g_table:                .quad 0
g_col_stat:             .quad 0
g_status_lbl:           .quad 0
g_path_lbl:             .quad 0
g_preview_btn:          .quad 0
g_text_view:            .quad 0
g_names:                .quad 0         // NSMutableArray of row titles
g_codes:                .quad 0         // NSMutableArray of status letters
g_count:                .quad 0
g_status_raw:           .space 24       // buf: last `git status -z` output
g_entries:              .space 24       // buf: parsed entries
g_view_raw:             .space 24       // buf: what the right pane shows
g_base:                 .space 24       // buf: "HEAD" or the empty tree hash
g_view_mode:            .quad -1        // 0 diff, 1 preview, 2 message
g_sel_path:             .quad 0
g_sel_code:             .quad 0
g_preview_on:           .quad 0
g_busy:                 .quad 0
g_op_kind:              .quad 0         // 1 commit, 2 push
g_op_status:            .quad 0
g_attr_name:            .quad 0
g_attr_name_del:        .quad 0
g_attr_dir:             .quad 0
g_attr_msg:             .quad 0
g_attr_st_m:            .quad 0
g_attr_st_a:            .quad 0
g_attr_st_d:            .quad 0
g_attr_st_c:            .quad 0
g_appearance_names:     .quad 0
g_last_appearance:      .quad 0
g_last_dark:            .quad 0
g_repo_arg:             .quad 0
g_snapshot:             .quad 0
g_snap_row:             .quad 0
g_snap_preview:         .quad 0
g_snap_expand:          .quad -1
g_snap_acrow:           .quad -1
g_snap_msg:             .quad 0
g_snap_grip:            .quad 0
g_dark:                 .quad 0
g_mdtest:               .quad 0
g_auto:                 .quad 0         // self-test: bit 0 commit, bit 1 push
g_auto_msg:             .quad 0
g_watchlog:             .quad 0
g_tabstest:             .quad 0         // --tabs-test: PNG path
g_fs_stream:            .quad 0         // FSEventStreamRef of the active tab
g_snap_explorer:        .quad 0         // --explorer
g_snap_open:            .quad 0         // --open FILE
g_snap_type:            .quad 0         // --type TEXT
g_snap_save:            .quad 0         // --save
g_open_norepo:          .quad 0         // open_repo: the folder isn't a repository
        .globl  g_explorer
g_mode:                 .quad 0         // the sidebar: 0 Source Control, 1 Explorer
g_norepo:               .quad 0         // 1: the folder isn't a git repository (yet)
g_scm_view:             .quad 0         // sidebar: Source Control
g_init_view:            .quad 0         //          Initialize Repository
g_ex_side:              .quad 0         //          Explorer
g_right_scm:            .quad 0         // right pane: diff / log
g_right_ed:             .quad 0         //             editor
g_act_ex:               .quad 0         // activity bar buttons
g_act_scm:              .quad 0
g_act_mark:             .quad 0
g_init_btn:             .quad 0
g_explorer:             .quad 0         // PlumbExplorer (explorer.s)
g_push_kind:            .quad 0         // git_can_push
g_push_title:           .quad 0         // NSString: the Push button's title now
g_counts:               .space 24       // git_can_push: ahead, behind, has upstream
g_col_chk:              .quad 0         // the file list's checkbox column
g_checks:               .quad 0         // NSMutableArray: each row checked? (NSNumber)
g_excluded:             .quad 0         // NSMutableSet: unchecked paths (still changed)
g_fetch_last:           .double 0       // when this tab last fetched
g_fetching:             .quad 0         // a fetch is running (any tab)
g_fetch_manual:         .quad 0         //   asked for (Repository > Fetch)
g_snap_exclude:         .quad 0         // --exclude PATH
g_snap_switch:          .quad 0         // --switch BRANCH
g_snap_newbranch:       .quad 0         // --new-branch NAME
g_snap_discard:         .quad 0         // --discard PATH
g_snap_fetch:           .quad 0         // --fetch
g_remote_ok:            .quad 0         // the remote host answered (this tab)
g_remote_down:          .quad 0         //   and doesn't any more
g_rfp:                  .quad 0         // NSString: the last check's output
g_rpoll_busy:           .quad 0         // a check is running (any tab)
g_resolve_test:         .quad 0         // --resolve-remote SPEC
Lzero:                  .quad 0

// Per tab (tabs.s swaps these). Views are per tab too: each tab has its own
// view tree, shown as the window's content while the tab is active.
Ltab_vars:
        .quad   g_tab_root, 8
        .quad   g_left, 8
        .quad   g_main_split, 8
        .quad   g_branch_lbl, 8
        .quad   g_msg_field, 8
        .quad   g_msg_scroll, 8
        .quad   g_grip, 8
        .quad   g_left_split, 8
        .quad   g_commit_btn, 8
        .quad   g_push_btn, 8
        .quad   g_changes_lbl, 8
        .quad   g_table, 8
        .quad   g_col_stat, 8
        .quad   g_status_lbl, 8
        .quad   g_path_lbl, 8
        .quad   g_preview_btn, 8
        .quad   g_text_view, 8
        .quad   g_names, 8
        .quad   g_codes, 8
        .quad   g_count, 8
        .quad   g_status_raw, 24
        .quad   g_entries, 24
        .quad   g_view_raw, 24
        .quad   g_base, 24
        .quad   g_view_mode, 8
        .quad   g_sel_path, 8
        .quad   g_sel_code, 8
        .quad   g_preview_on, 8
        .quad   _g_git_root, 8
        .quad   g_mode, 8
        .quad   g_norepo, 8
        .quad   g_scm_view, 8
        .quad   g_init_view, 8
        .quad   g_ex_side, 8
        .quad   g_right_scm, 8
        .quad   g_right_ed, 8
        .quad   g_act_ex, 8
        .quad   g_act_scm, 8
        .quad   g_act_mark, 8
        .quad   g_init_btn, 8
        .quad   g_explorer, 8
        .quad   g_push_kind, 8
        .quad   g_push_title, 8
        .quad   g_counts, 24
        .quad   g_col_chk, 8
        .quad   g_checks, 8
        .quad   g_excluded, 8
        .quad   g_fetch_last, 8
        .quad   g_remote_ok, 8
        .quad   g_remote_down, 8
        .quad   g_rfp, 8
Ltab_vars_end:

        .section __TEXT,__const
// The check of a remote tab (remotePollBg:): a repository?, then checksums
// of git's state, the top folder and the files shown ($1, $2)
Lremote_check:
        .ascii  "if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then echo repo; else echo norepo; fi\n"
        .ascii  "{ git status --porcelain=v1 -z -uall --no-renames; git rev-parse HEAD @{u}; git branch --show-current; } 2>/dev/null | cksum\n"
        .ascii  "ls -la 2>/dev/null | cksum\n"
        .ascii  "for f in \"$@\"; do [ -n \"$f\" ] && { cksum < \"$f\" 2>/dev/null || echo -; }; done\n"
        .asciz  "exit 0\n"
// Open Remote…: the folder's real path, and its repository's top folder
Lremote_where:
        .ascii  "printf 'PLUMB-DIR %s\\n' \"$(pwd -P)\"\n"
        .ascii  "t=$(git rev-parse --show-toplevel 2>/dev/null) && printf 'PLUMB-TOP %s\\n' \"$t\"\n"
        .asciz  "exit 0\n"

        .section __DATA,__objc_imageinfo,regular,no_dead_strip
L_OBJC_IMAGE_INFO:
        .long   0
        .long   64

        .subsections_via_symbols
