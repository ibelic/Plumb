// tabs.s — Plumb: tabs (one per repository) in one window, and the session.
//
// Under the title bar sits a tab strip (a titlebar accessory): one tab per
// repository, as wide as its folder name, each with a close button, and a
// + at the end. Each tab has its own view tree (the left and right panes);
// the shown tab's tree is the window's content view. The model state main.s
// and actions.s keep in globals belongs to the active tab: switching saves
// those globals into the old tab's copy and loads the new tab's (tab_copy),
// so the single-repository code runs as is. Background tabs don't watch the
// disk or poll GitHub; they refresh when they're shown again. While a commit
// or push runs, its tab stays (switching or closing it just beeps).
//
// The session (NSUserDefaults): the open tabs in order, each with its
// message text and layout (sidebar width, message box and file list
// heights), which tab was active, and the window frame. It's saved when tabs
// open, close or switch, when the message box is resized, and on quit. Next
// launch reopens it without asking; with nothing saved, a folder picker opens.
// Closing the last tab quits with nothing saved; closing the window keeps
// the tabs for next time.
//
// Each tab shows how many files have changes (a badge; none when it's 0).
// The active tab's count is live; the others are counted in the background
// when the app comes to the front, after launch, and every minute.
// ⌃Tab / ⌃⇧Tab and ⇧⌘] / ⇧⌘[ cycle through the tabs (a local key monitor,
// so the message box doesn't take ⌃Tab). The ? at the right end of the
// strip (and Help > Keyboard Shortcuts, ⇧⌘?) shows the shortcuts.

        .include "macros.inc"

.macro METHOD name, imp, types          // class_addMethod(x20, @selector(name), imp, types)
        mov     x0, x20
        SEL     x1, "\name"
        ADDR    x2, \imp
        CSTR    x3, "\types"
        bl      _class_addMethod
.endm

.macro ZBUF off                         // zero a 24-byte buf at [sp + off]
        stp     xzr, xzr, [sp, #\off]
        str     xzr, [sp, #(\off + 16)]
.endm

.macro USTR text                        // x0 = NSString from a UTF-8 literal
        CSTR    x0, "\text"
        bl      _nsstr_utf8
.endm

.equ MAX_TABS,  32

// Tab record (malloc'd)
.equ T_STATE,   0                       // its copy of the per-tab variables
.equ T_ITEM,    8                       // its view in the strip (PlumbTabItem)
.equ T_ROOT,    16                      // repository root (C string, never freed:
                                        // a background thread may still use it)
.equ T_TITLE,   24                      // NSString: the folder's name
.equ T_FOCUS,   32                      // its first responder while in the background
.equ T_COUNT,   40                      // changed files, while in the background
.equ T_SIZE,    48

// Strip geometry (points)
.equ STRIP_H,   30
.equ ITEM_Y,    3
.equ ITEM_H,    24
.equ STRIP_X,   8                       // first tab's x
.equ ITEM_GAP,  2
.equ PAD_L,     12                      // title starts here
.equ GAP_T,     6                       // title .. close button
.equ CLOSE_W,   16
.equ PAD_R,     5                       // after the close button
.equ ITEM_MAX,  220                     // long names get truncated
.equ ITEM_MIN,  72                      // when the strip is full, tabs shrink to this
.equ PLUS_W,    24
.equ HELP_W,    22                      // the ? at the right end
.equ GAP_B,     5                       // title .. badge
.equ BADGE_H,   16
.equ BADGE_PAD, 10                      // badge width = text + this (at least BADGE_H)
.equ ICON_W,    14                      // a remote tab's server icon, before the name
.equ ICON_GAP,  5

        .text

// tabs_register(Class controller)          (before objc_registerClassPair)
        .globl  _tabs_register
        .p2align 2
_tabs_register:
        ENTER
        mov     x20, x0
        METHOD  "windowShouldClose:", _m_win_should_close, "B@:@"
        METHOD  "applicationWillTerminate:", _m_will_terminate, "v@:@"
        METHOD  "newTab:", _m_new_tab, "v@:@"
        METHOD  "closeTab:", _m_close_tab, "v@:@"
        METHOD  "closeTabButton:", _m_close_tab_btn, "v@:@"
        METHOD  "nextTab:", _m_next_tab, "v@:@"
        METHOD  "previousTab:", _m_prev_tab, "v@:@"
        METHOD  "gaShowHelp:", _m_show_help, "v@:@"
        METHOD  "tabsCountBg:", _m_count_bg, "v@:@"
        METHOD  "tabsCountDone:", _m_count_done, "v@:@"
        METHOD  "tabsCountTick:", _m_count_tick, "v@:@"
        METHOD  "tabsTestStep:", _m_tt_step, "v@:@"
        LEAVE

// ==================================================================== per-tab variables

// tab_state_init()     before the first tab: how big a tab's copy is, and the
// variables' starting values (every new tab starts from those)
        .globl  _tab_state_init
        .p2align 2
_tab_state_init:
        ENTER
        bl      _main_tab_table
        ADDR    x9, g_tables
        stp     x0, x1, [x9]
        bl      _ac_tab_table
        ADDR    x9, g_tables
        stp     x0, x1, [x9, #16]
        mov     x19, #0
        ADDR    x11, g_tables
        mov     x12, #2
1:      ldp     x13, x14, [x11], #16
2:      cmp     x13, x14
        b.hs    3f
        ldr     x10, [x13, #8]
        add     x19, x19, x10
        add     x13, x13, #16
        b       2b
3:      subs    x12, x12, #1
        b.ne    1b
        STORE   x19, g_state_size
        mov     x0, x19
        bl      _malloc
        STORE   x0, g_template
        mov     x1, #0
        bl      _tab_copy
        LEAVE

// tab_copy(block, dir)      dir 0: globals -> block, 1: block -> globals
        .p2align 2
_tab_copy:
        ADDR    x11, g_tables
        mov     x12, #2
1:      ldp     x13, x14, [x11], #16
2:      cmp     x13, x14
        b.hs    5f
        ldp     x9, x10, [x13], #16             // variable, size (a multiple of 8)
3:      cbz     x10, 2b
        cbnz    x1, 4f
        ldr     x15, [x9], #8
        str     x15, [x0], #8
        sub     x10, x10, #8
        b       3b
4:      ldr     x15, [x0], #8
        str     x15, [x9], #8
        sub     x10, x10, #8
        b       3b
5:      subs    x12, x12, #1
        b.ne    1b
        ret

// u64 tab_offset(void *var)      where var lives in a tab's copy (-1: not per tab)
        .p2align 2
_tab_offset:
        ADDR    x11, g_tables
        mov     x12, #2
        mov     x15, #0
1:      ldp     x13, x14, [x11], #16
2:      cmp     x13, x14
        b.hs    3f
        ldp     x9, x10, [x13], #16
        cmp     x9, x0
        b.eq    4f
        add     x15, x15, x10
        b       2b
3:      subs    x12, x12, #1
        b.ne    1b
        mov     x0, #-1
        ret
4:      mov     x0, x15
        ret

// void *tab_var(tab, void *var)     that tab's var: the global itself for the
// active tab, else its saved copy
        .globl  _tab_var
        .p2align 2
_tab_var:
        ENTER
        mov     x19, x0
        mov     x20, x1
        LOAD    x9, g_cur
        cmp     x19, x9
        b.ne    1f
        mov     x0, x20
        LEAVE
1:      mov     x0, x20
        bl      _tab_offset
        ldr     x9, [x19, #T_STATE]
        add     x0, x9, x0
        LEAVE

// tab tab_of_view(void *var, id view)     the background tab whose var is view
        .globl  _tab_of_view
        .p2align 2
_tab_of_view:
        ENTER
        mov     x20, x1
        bl      _tab_offset
        mov     x19, x0
        ADDR    x21, g_tabs
        LOAD    x22, g_ntabs
        LOAD    x23, g_cur
1:      cbz     x22, 2f
        ldr     x0, [x21], #8
        sub     x22, x22, #1
        cmp     x0, x23
        b.eq    1b
        ldr     x9, [x0, #T_STATE]
        ldr     x9, [x9, x19]
        cmp     x9, x20
        b.ne    1b
        LEAVE
2:      mov     x0, #0
        LEAVE

// ==================================================================== tabs

// tab tab_new(const char *root, i64 index)
// A new tab for a repository at index in the strip (-1: at the end). It's
// shown and becomes the active one, but nothing is loaded yet.
        .globl  _tab_new
        .p2align 2
_tab_new:
        ENTER
        mov     x19, x0
        mov     x21, x1
        bl      _window_ensure
        mov     x0, #T_SIZE
        bl      _malloc
        mov     x20, x0
        str     xzr, [x20, #T_FOCUS]
        str     xzr, [x20, #T_COUNT]
        LOAD    x0, g_state_size
        bl      _malloc
        str     x0, [x20, #T_STATE]
        LOAD    x0, g_template                  // a fresh set of variables
        mov     x1, #1
        bl      _tab_copy
        mov     x0, x19
        bl      _git_set_root
        bl      _git_root
        str     x0, [x20, #T_ROOT]
        bl      _nsstr_utf8
        MSG     "lastPathComponent"
        mov     x22, x0
        ldr     x0, [x20, #T_ROOT]              // on a remote host: "name · host"
        bl      _is_remote_root
        cbz     x0, 0f
        ldr     x0, [x20, #T_ROOT]
        mov     x1, x22
        bl      _remote_title
        mov     x22, x0
0:      mov     x0, x22
        MSG     "retain"
        str     x0, [x20, #T_TITLE]
        STORE   x20, g_cur
        bl      _build_window                   // its view tree, sized like the window's
        LOAD    x0, g_window                    // content
        MSG     "contentView"
        MSG     "bounds"
        LOAD    x0, g_tab_root
        MSG     "setFrame:"
        mov     x0, x20
        bl      _item_new
        LOAD    x9, g_ntabs                     // into the list at index
        cmp     x21, x9
        csel    x21, x9, x21, hi                // (-1 is "hi": the end)
        ADDR    x10, g_tabs
        mov     x11, x9
1:      cmp     x11, x21
        b.ls    2f
        sub     x12, x11, #1
        ldr     x13, [x10, x12, lsl #3]
        str     x13, [x10, x11, lsl #3]
        mov     x11, x12
        b       1b
2:      str     x20, [x10, x21, lsl #3]
        add     x9, x9, #1
        STORE   x9, g_ntabs
        mov     x0, x20
        bl      _tab_present
        mov     x0, x20
        LEAVE

// tab_present(tab)       the active tab in the window: its views, title, focus
        .p2align 2
_tab_present:
        ENTER
        mov     x19, x0
        LOAD    x0, g_window
        LOAD    x2, g_tab_root
        MSG     "setContentView:"
        USTR    "Plumb — "
        ldr     x2, [x19, #T_TITLE]
        MSG     "stringByAppendingString:"
        mov     x2, x0
        LOAD    x0, g_window
        MSG     "setTitle:"
        ldr     x2, [x19, #T_FOCUS]             // where the typing went last time
        cbnz    x2, 1f
        bl      _default_focus                  // (or the shown sidebar's choice)
        mov     x2, x0
1:      LOAD    x0, g_window
        MSG     "makeFirstResponder:"
        bl      _win_min_size
        bl      _strip_layout
        LEAVE

// tab_park()      put the active tab away: stop it, save its variables
        .p2align 2
_tab_park:
        ENTER
        LOAD    x19, g_cur
        cbz     x19, 9f
        LOAD    x9, g_count                     // its badge, while away
        str     x9, [x19, #T_COUNT]
        str     xzr, [x19, #T_FOCUS]            // remember the focus (if it's in the tab)
        LOAD    x0, g_window
        MSG     "firstResponder"
        mov     x20, x0
        CLS     x2, NSView
        MSG     "isKindOfClass:"
        tst     w0, #0xff
        b.eq    1f
        mov     x0, x20
        LOAD    x2, g_tab_root
        MSG     "isDescendantOf:"
        tst     w0, #0xff
        b.eq    1f
        str     x20, [x19, #T_FOCUS]
1:      bl      _ac_tab_leave
        bl      _stop_watch
        ldr     x0, [x19, #T_STATE]
        mov     x1, #0
        bl      _tab_copy
        LOAD    x0, g_template                  // no active tab: empty globals
        mov     x1, #1
        bl      _tab_copy
        STORE   xzr, g_cur
9:      LEAVE

// tab_activate(tab)     its variables back in the globals, shown, caught up
        .p2align 2
_tab_activate:
        ENTER
        mov     x19, x0
        ldr     x0, [x19, #T_STATE]
        mov     x1, #1
        bl      _tab_copy
        STORE   x19, g_cur
        mov     x0, x19
        bl      _tab_present
        bl      _tab_start
        LEAVE

// tab_start()     watch the active tab's folder, look at GitHub, refresh
        .p2align 2
_tab_start:
        ENTER
        bl      _start_watch
        mov     x0, #1                          // (a tab's first look comes with
        bl      _ac_poll                        //  its branch, from refresh)
        mov     x0, #1
        bl      _refresh
        bl      _fetch_auto                     // and how far behind the remote it is
        LEAVE

// tab_select(tab)       a click on a tab, ⇧⌘] / ⇧⌘[
        .p2align 2
_tab_select:
        ENTER
        mov     x19, x0
        cbz     x19, 9f
        LOAD    x9, g_cur
        cmp     x19, x9
        b.eq    9f
        LOAD    x9, g_busy                      // its commit / push first
        cbz     x9, 1f
        bl      _NSBeep
        b       9f
1:      bl      _tab_park
        mov     x0, x19
        bl      _tab_activate
        bl      _session_save
9:      LEAVE

// tab_close(tab)       its ×, a middle click, ⌘W
        .p2align 2
_tab_close:
        ENTER
        mov     x19, x0
        cbz     x19, 9f
        mov     x0, x19                         // unsaved edits in its editor?
        ADDR    x1, g_explorer
        bl      _tab_var
        ldr     x0, [x0]
        bl      _ex_confirm
        cbz     x0, 9f
        LOAD    x9, g_cur
        cmp     x19, x9
        b.ne    3f
        LOAD    x9, g_busy                      // not while its commit / push runs
        cbz     x9, 1f
        bl      _NSBeep
        b       9f
1:      LOAD    x9, g_ntabs
        cmp     x9, #1
        b.ne    2f
        mov     x0, x19                         // the last tab: quit, and next launch
        bl      _tab_remove                     // asks for a folder
        bl      _session_save
        mov     x9, #1
        STORE   x9, g_quitting
        CLS     x0, NSApplication
        MSG     "sharedApplication"
        mov     x2, #0
        MSG     "terminate:"
        b       9f
2:      mov     x0, x19                         // the active tab: its right-hand
        bl      _tab_index                      // neighbour takes over (else the left)
        add     x10, x0, #1
        LOAD    x9, g_ntabs
        cmp     x10, x9
        b.lo    21f
        sub     x10, x0, #1
21:     ADDR    x9, g_tabs
        ldr     x20, [x9, x10, lsl #3]
        mov     x0, x19
        bl      _tab_remove
        mov     x0, x20
        bl      _tab_activate
        b       4f
3:      mov     x0, x19
        bl      _tab_remove
        bl      _strip_layout
4:      bl      _session_save
9:      LEAVE

// tab_remove(tab)       out of the strip and the list. Its views are kept
// (a few objects), so nothing that still points at them can crash.
        .p2align 2
_tab_remove:
        ENTER
        mov     x19, x0
        LOAD    x9, g_cur
        cmp     x19, x9
        b.ne    1f
        bl      _ac_tab_leave                   // the active one: drop its state
        bl      _stop_watch
        LOAD    x0, g_template
        mov     x1, #1
        bl      _tab_copy
        STORE   xzr, g_cur
1:      ldr     x0, [x19, #T_ITEM]
        MSG     "removeFromSuperview"
        ADDR    x10, g_tabs
        LOAD    x11, g_ntabs
        mov     x12, #0                         // read
        mov     x13, #0                         // write
3:      cmp     x12, x11
        b.hs    4f
        ldr     x9, [x10, x12, lsl #3]
        add     x12, x12, #1
        cmp     x9, x19
        b.eq    3b
        str     x9, [x10, x13, lsl #3]
        add     x13, x13, #1
        b       3b
4:      STORE   x13, g_ntabs
        ldr     x0, [x19, #T_STATE]
        bl      _free
        mov     x0, x19
        bl      _free
        LEAVE

// tab tab_of_item(PlumbTabItem *item)
        .p2align 2
_tab_of_item:
        ADDR    x10, g_tabs
        LOAD    x11, g_ntabs
1:      cbz     x11, 2f
        ldr     x9, [x10], #8
        sub     x11, x11, #1
        ldr     x12, [x9, #T_ITEM]
        cmp     x12, x0
        b.ne    1b
        mov     x0, x9
        ret
2:      mov     x0, #0
        ret

// tab tab_find_root(const char *root)
        .p2align 2
_tab_find_root:
        ENTER
        mov     x19, x0
        ADDR    x20, g_tabs
        LOAD    x21, g_ntabs
1:      cbz     x21, 2f
        ldr     x22, [x20], #8
        sub     x21, x21, #1
        ldr     x0, [x22, #T_ROOT]
        mov     x1, x19
        bl      _strcmp
        cbnz    w0, 1b
        mov     x0, x22
        LEAVE
2:      mov     x0, #0
        LEAVE

// u64 tab_index(tab)
        .p2align 2
_tab_index:
        ADDR    x10, g_tabs
        LOAD    x11, g_ntabs
        mov     x12, #0
1:      cmp     x12, x11
        b.hs    2f
        ldr     x9, [x10, x12, lsl #3]
        cmp     x9, x0
        b.eq    2f
        add     x12, x12, #1
        b       1b
2:      mov     x0, x12
        ret

// alert_not_repo(const char *path)       (it isn't a folder, or is gone)
        .p2align 2
_alert_not_repo:
        ENTER
        mov     x19, x0
        CLS     x0, NSAlert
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
        LEAVE

// tab_open_path(const char *path)    a tab for the repository at path (or the
// folder, if it isn't in one), right of the current one with the current
// one's layout (or go to its tab)
        .p2align 2
_tab_open_path:
        ENTER   32                              // [sp] buf
        mov     x19, x0
        ZBUF    0
        mov     x0, x19
        mov     x1, sp
        bl      _resolve_folder
        tbz     x0, #63, 1f
        mov     x0, x19
        bl      _alert_not_repo
        b       8f
1:      mov     x1, x0
        ldr     x0, [sp]
        bl      _tab_open_root
8:      mov     x0, sp
        bl      _buf_free
        LEAVE

// tab_open_root(const char *root, u64 norepo)     a tab for that root (local,
// or "ssh://host/path") right of the current one, with the current one's
// layout; or go to the tab that has it
        .globl  _tab_open_root
        .p2align 2
_tab_open_root:
        ENTER   32                              // [sp] layout
        mov     x19, x0
        mov     x21, x1
        mov     x0, x19
        bl      _tab_find_root                  // already open: go there
        cbz     x0, 2f
        bl      _tab_select
        b       8f
2:      stp     xzr, xzr, [sp]
        str     xzr, [sp, #16]
        LOAD    x9, g_cur
        cbz     x9, 3f
        mov     x0, sp
        bl      _layout_get
3:      LOAD    x0, g_cur                       // right of the current tab
        bl      _tab_index
        add     x20, x0, #1
        bl      _tab_park
        mov     x0, x19
        mov     x1, x20
        bl      _tab_new
        mov     x0, x21
        bl      _tab_set_norepo
        mov     x0, sp
        bl      _layout_set
        LOAD    x0, g_window
        mov     x2, #0
        MSG     "makeKeyAndOrderFront:"
        bl      _tab_start
        bl      _session_save
8:      LEAVE

// u64 tabs_full()      no room for another tab
        .globl  _tabs_full
        .p2align 2
_tabs_full:
        LOAD    x9, g_ntabs
        cmp     x9, #MAX_TABS
        cset    x0, hs
        ret

// ==================================================================== tab strip

// window_ensure()      the window and its tab strip, once
        .p2align 2
_window_ensure:
        ENTER
        LOAD    x9, g_window
        cbnz    x9, 9f
        bl      _make_window
        bl      _strip_build
        LOAD    x2, g_frame_str                 // last session's frame
        cbz     x2, 1f
        LOAD    x0, g_window
        MSG     "setFrameFromString:"
1:      LOAD    x9, g_tabstest                  // self-test: don't flash a window
        cbz     x9, 9f
        LOAD    x0, g_window
        movi    d0, #0
        MSG     "setAlphaValue:"
9:      LEAVE

// strip_build()     classes, text attributes, the strip with its +
        .p2align 2
_strip_build:
        ENTER   48
        CLS     x0, NSView                      // PlumbTabStrip: lays its tabs out
        CSTR    x1, "PlumbTabStrip"
        mov     x2, #0
        bl      _objc_allocateClassPair
        mov     x20, x0
        METHOD  "resizeSubviewsWithOldSize:", _m_strip_resize, "v@:{CGSize=dd}"
        mov     x0, x20
        bl      _objc_registerClassPair
        STORE   x20, g_strip_cls
        CLS     x0, NSView                      // PlumbTabItem: one tab
        CSTR    x1, "PlumbTabItem"
        mov     x2, #0
        bl      _objc_allocateClassPair
        mov     x20, x0
        METHOD  "drawRect:", _m_item_draw, "v@:{CGRect={CGPoint=dd}{CGSize=dd}}"
        METHOD  "mouseDown:", _m_item_down, "v@:@"
        METHOD  "otherMouseDown:", _m_item_other_down, "v@:@"
        METHOD  "mouseDownCanMoveWindow", _tb_no, "B@:"
        METHOD  "acceptsFirstMouse:", _tb_yes, "B@:@"
        mov     x0, x20
        bl      _objc_registerClassPair
        STORE   x20, g_item_cls

        CLS     x0, NSMutableParagraphStyle     // titles: one line, "…" at the end
        MSG     "new"
        mov     x21, x0
        mov     x2, #4                          // NSLineBreakByTruncatingTail
        MSG     "setLineBreakMode:"
        CLS     x0, NSFont                      // active: semibold, label color
        FLOAT   d0, 12
        ADDR    x9, Lweight_semibold
        ldr     d1, [x9]
        MSG     "systemFontOfSize:weight:"
        str     x0, [sp]
        CLS     x0, NSColor
        MSG     "labelColor"
        str     x0, [sp, #8]
        str     x21, [sp, #16]
        bl      Lsb_attrs
        STORE   x0, g_attr_tab_on
        CLS     x0, NSFont                      // the others: regular, dimmer
        FLOAT   d0, 12
        MSG     "systemFontOfSize:"
        str     x0, [sp]
        CLS     x0, NSColor
        MSG     "secondaryLabelColor"
        str     x0, [sp, #8]
        bl      Lsb_attrs
        STORE   x0, g_attr_tab_off
        CLS     x0, NSFont                      // badges: small, white on the accent color
        FLOAT   d0, 10
        ADDR    x9, Lweight_semibold
        ldr     d1, [x9]
        MSG     "systemFontOfSize:weight:"
        str     x0, [sp]
        CLS     x0, NSColor
        MSG     "whiteColor"
        str     x0, [sp, #8]
        bl      Lsb_attrs
        STORE   x0, g_attr_badge

        NSSTR   x0, "labelColor"                // a remote tab's icon
        bl      _remote_icon
        STORE   x0, g_remote_icon_on
        NSSTR   x0, "secondaryLabelColor"
        bl      _remote_icon
        STORE   x0, g_remote_icon_off
        CLS     x0, NSImage                     // the close button's ×
        NSSTR   x2, "xmark"
        NSSTR   x3, "Close Tab"
        MSG     "imageWithSystemSymbolName:accessibilityDescription:"
        mov     x21, x0
        CLS     x0, NSImageSymbolConfiguration
        FLOAT   d0, 9
        ADDR    x9, Lweight_semibold
        ldr     d1, [x9]
        MSG     "configurationWithPointSize:weight:"
        mov     x2, x0
        mov     x0, x21
        MSG     "imageWithSymbolConfiguration:"
        MSG     "retain"
        STORE   x0, g_xmark

        LOAD    x0, g_strip_cls                 // the strip
        MSG     "alloc"
        RECT    0, 0, 1100, STRIP_H
        MSG     "initWithFrame:"
        mov     x19, x0
        STORE   x19, g_strip
        mov     x2, #2                          // width follows the window
        MSG     "setAutoresizingMask:"
        CLS     x0, NSImage                     // + : open a repository
        NSSTR   x2, "plus"
        NSSTR   x3, "New Tab"
        MSG     "imageWithSystemSymbolName:accessibilityDescription:"
        mov     x2, x0
        LOAD    x3, g_ctl
        SEL     x4, "newTab:"
        CLS     x0, NSButton
        MSG     "buttonWithImage:target:action:"
        mov     x20, x0
        STORE   x20, g_plus
        mov     x2, #0
        MSG     "setBordered:"
        mov     x0, x20
        USTR    "Open a repository in a new tab (⌘T)"
        mov     x2, x0
        mov     x0, x20
        MSG     "setToolTip:"
        mov     x0, x19
        mov     x2, x20
        MSG     "addSubview:"
        CLS     x0, NSImage                     // ? : keyboard shortcuts
        NSSTR   x2, "questionmark.circle"
        NSSTR   x3, "Keyboard Shortcuts"
        MSG     "imageWithSystemSymbolName:accessibilityDescription:"
        mov     x2, x0
        LOAD    x3, g_ctl
        SEL     x4, "gaShowHelp:"
        CLS     x0, NSButton
        MSG     "buttonWithImage:target:action:"
        mov     x20, x0
        STORE   x20, g_help
        mov     x2, #0
        MSG     "setBordered:"
        CLS     x0, NSColor
        MSG     "secondaryLabelColor"
        mov     x2, x0
        mov     x0, x20
        MSG     "setContentTintColor:"
        mov     x0, x20
        USTR    "Keyboard shortcuts (⇧⌘?)"
        mov     x2, x0
        mov     x0, x20
        MSG     "setToolTip:"
        mov     x0, x19
        mov     x2, x20
        MSG     "addSubview:"
        CLS     x0, NSEvent                     // ⌃Tab & co. (see key_monitor)
        mov     x2, #0x400                      // NSEventMaskKeyDown
        ADDR    x3, Lkey_block
        MSG     "addLocalMonitorForEventsMatchingMask:handler:"
        MSG     "retain"
        CLS     x0, NSTitlebarAccessoryViewController   // under the title bar
        MSG     "new"
        mov     x20, x0
        mov     x2, x19
        MSG     "setView:"
        mov     x0, x20
        mov     x2, #4                          // NSLayoutAttributeBottom
        MSG     "setLayoutAttribute:"
        LOAD    x0, g_window
        mov     x2, x20
        MSG     "addTitlebarAccessoryViewController:"
        LEAVE
// internal: [sp] font, [sp + 8] color, [sp + 16] paragraph -> x0 = attributes
// (called with bl from strip_build: its frame is ours, the keys go above it)
Lsb_attrs:
        stp     x29, x30, [sp, #-48]!
        EXTERN  x9, _NSFontAttributeName
        str     x9, [sp, #16]
        EXTERN  x9, _NSForegroundColorAttributeName
        str     x9, [sp, #24]
        EXTERN  x9, _NSParagraphStyleAttributeName
        str     x9, [sp, #32]
        CLS     x0, NSDictionary
        add     x2, sp, #48                     // the caller's [sp]: the objects
        add     x3, sp, #16
        mov     x4, #3
        MSG     "dictionaryWithObjects:forKeys:count:"
        MSG     "retain"
        ldp     x29, x30, [sp], #48
        ret

// NSImage *remote_icon(NSString *colorName)      the server symbol, in that
// NSColor (a class method's name, like labelColor)          (retained)
        .p2align 2
_remote_icon:
        ENTER   16
        bl      _NSSelectorFromString
        mov     x1, x0
        CLS     x0, NSColor
        bl      _objc_msgSend
        str     x0, [sp]
        CLS     x0, NSArray
        mov     x2, sp
        mov     x3, #1
        MSG     "arrayWithObjects:count:"
        mov     x2, x0
        CLS     x0, NSImageSymbolConfiguration
        MSG     "configurationWithPaletteColors:"
        mov     x19, x0
        CLS     x0, NSImageSymbolConfiguration
        FLOAT   d0, 10
        ADDR    x9, Lweight_semibold
        ldr     d1, [x9]
        MSG     "configurationWithPointSize:weight:"
        mov     x2, x19
        MSG     "configurationByApplyingConfiguration:"
        mov     x19, x0
        CLS     x0, NSImage
        NSSTR   x2, "server.rack"
        NSSTR   x3, "Remote"
        MSG     "imageWithSystemSymbolName:accessibilityDescription:"
        mov     x2, x19
        MSG     "imageWithSymbolConfiguration:"
        MSG     "retain"
        LEAVE

// item_new(tab)      its view in the strip, with a close button
        .p2align 2
_item_new:
        ENTER
        mov     x19, x0
        LOAD    x0, g_item_cls
        MSG     "alloc"
        RECT    0, ITEM_Y, 100, ITEM_H
        MSG     "initWithFrame:"
        mov     x20, x0
        str     x20, [x19, #T_ITEM]
        ldr     x0, [x19, #T_ROOT]              // hover: the full path
        bl      _nsstr_utf8
        mov     x2, x0
        mov     x0, x20
        MSG     "setToolTip:"
        LOAD    x2, g_xmark
        LOAD    x3, g_ctl
        SEL     x4, "closeTabButton:"
        CLS     x0, NSButton
        MSG     "buttonWithImage:target:action:"
        mov     x21, x0
        mov     x2, #0
        MSG     "setBordered:"
        CLS     x0, NSColor
        MSG     "secondaryLabelColor"
        mov     x2, x0
        mov     x0, x21
        MSG     "setContentTintColor:"
        mov     x0, x21
        USTR    "Close Tab (⌘W)"
        mov     x2, x0
        mov     x0, x21
        MSG     "setToolTip:"
        mov     x0, x20
        mov     x2, x21
        MSG     "addSubview:"
        LOAD    x0, g_strip
        mov     x2, x20
        MSG     "addSubview:"
        LEAVE

// strip_layout()      each tab as wide as its name (up to ITEM_MAX); if they
// don't fit, all the same width (down to ITEM_MIN); the + after the last
        .globl  _strip_layout
        .p2align 2
_strip_layout:
        ENTER   32
        LOAD    x0, g_strip
        cbz     x0, 9f
        MSG     "bounds"
        str     d2, [sp]                        // strip width
        movi    d0, #0
        str     d0, [sp, #8]                    // sum of the widths
        ADDR    x19, g_tabs
        LOAD    x20, g_ntabs
        ADDR    x21, g_widths
        mov     x22, #0
1:      cmp     x22, x20                        // natural widths
        b.hs    2f
        ldr     x9, [x19, x22, lsl #3]
        ldr     x0, [x9, #T_TITLE]
        LOAD    x2, g_attr_tab_on
        MSG     "sizeWithAttributes:"
        frintp  d0, d0
        FLOAT   d1, (PAD_L + GAP_T + CLOSE_W + PAD_R)
        fadd    d0, d0, d1
        str     d0, [sp, #24]
        ldr     x9, [x19, x22, lsl #3]          // + a remote one's icon
        ldr     x0, [x9, #T_ROOT]
        bl      _is_remote_root
        cbz     x0, 10f
        ldr     d0, [sp, #24]
        FLOAT   d1, (ICON_W + ICON_GAP)
        fadd    d0, d0, d1
        str     d0, [sp, #24]
10:     ldr     x0, [x19, x22, lsl #3]          // + its badge
        bl      _tab_count
        bl      _badge_width
        ldr     d1, [sp, #24]
        fcmp    d0, #0.0
        b.eq    11f
        fadd    d1, d1, d0
        FLOAT   d0, GAP_B
        fadd    d1, d1, d0
11:     fmov    d0, d1
        FLOAT   d1, ITEM_MAX
        fmin    d0, d0, d1
        str     d0, [x21, x22, lsl #3]
        ldr     d1, [sp, #8]
        fadd    d1, d1, d0
        str     d1, [sp, #8]
        add     x22, x22, #1
        b       1b
2:      cbz     x20, 4f                         // too wide: all the same
        sub     x9, x20, #1
        mov     x10, #ITEM_GAP
        mul     x9, x9, x10
        scvtf   d2, x9                          // the gaps
        ldr     d1, [sp, #8]
        fadd    d1, d1, d2
        ldr     d0, [sp]
        FLOAT   d3, (2 * STRIP_X + PLUS_W + 4 + HELP_W + 8)
        fsub    d0, d0, d3                      // room
        fcmp    d1, d0
        b.le    4f
        fsub    d0, d0, d2
        scvtf   d3, x20
        fdiv    d0, d0, d3
        frintm  d0, d0
        FLOAT   d3, ITEM_MIN
        fmax    d0, d0, d3
        mov     x22, #0
3:      cmp     x22, x20
        b.hs    4f
        str     d0, [x21, x22, lsl #3]
        add     x22, x22, #1
        b       3b
4:      FLOAT   d0, STRIP_X                     // place them
        str     d0, [sp, #16]                   // x
        mov     x22, #0
5:      cmp     x22, x20
        b.hs    6f
        ldr     x9, [x19, x22, lsl #3]
        ldr     x23, [x9, #T_ITEM]
        ldr     d0, [sp, #16]
        FLOAT   d1, ITEM_Y
        ldr     d2, [x21, x22, lsl #3]
        FLOAT   d3, ITEM_H
        mov     x0, x23
        MSG     "setFrame:"
        mov     x0, x23                         // its close button
        MSG     "subviews"
        MSG     "firstObject"
        mov     x24, x0
        ldr     d0, [x21, x22, lsl #3]
        FLOAT   d1, (PAD_R + CLOSE_W)
        fsub    d0, d0, d1
        FLOAT   d1, ((ITEM_H - CLOSE_W) / 2)
        FLOAT   d2, CLOSE_W
        FLOAT   d3, CLOSE_W
        mov     x0, x24
        MSG     "setFrame:"
        mov     x0, x23
        mov     x2, #1
        MSG     "setNeedsDisplay:"
        ldr     d0, [sp, #16]
        ldr     d1, [x21, x22, lsl #3]
        fadd    d0, d0, d1
        FLOAT   d1, ITEM_GAP
        fadd    d0, d0, d1
        str     d0, [sp, #16]
        add     x22, x22, #1
        b       5b
6:      ldr     d0, [sp, #16]                   // the +
        FLOAT   d1, 2
        fadd    d0, d0, d1
        FLOAT   d1, ITEM_Y
        FLOAT   d2, PLUS_W
        FLOAT   d3, ITEM_H
        LOAD    x0, g_plus
        MSG     "setFrame:"
        ldr     d0, [sp]                        // the ? at the right end
        FLOAT   d1, (STRIP_X + HELP_W)
        fsub    d0, d0, d1
        FLOAT   d1, ITEM_Y
        FLOAT   d2, HELP_W
        FLOAT   d3, ITEM_H
        LOAD    x0, g_help
        MSG     "setFrame:"
9:      LEAVE

// u64 tab_count(tab)      its changed files (live for the active tab)
        .p2align 2
_tab_count:
        LOAD    x9, g_cur
        cmp     x0, x9
        b.ne    1f
        LOAD    x0, g_count
        ret
1:      ldr     x0, [x0, #T_COUNT]
        ret

// NSString *badge_text(u64 count)
        .p2align 2
_badge_text:
        ENTER
        mov     x2, x0
        CLS     x0, NSNumber
        MSG     "numberWithUnsignedLongLong:"
        MSG     "stringValue"
        LEAVE

// d0 = badge_width(u64 count)      0: no badge
        .p2align 2
_badge_width:
        ENTER
        movi    d0, #0
        cbz     x0, 9f
        bl      _badge_text
        LOAD    x2, g_attr_badge
        MSG     "sizeWithAttributes:"
        frintp  d0, d0
        FLOAT   d1, BADGE_PAD
        fadd    d0, d0, d1
        FLOAT   d1, BADGE_H
        fmax    d0, d0, d1
9:      LEAVE

// - resizeSubviewsWithOldSize:  (PlumbTabStrip) the window changed width
        .p2align 2
_m_strip_resize:
        b       _strip_layout

// - drawRect:  (PlumbTabItem) the name and the changed-files badge; the active
// tab tinted with the accent color, with an accent bar along its bottom
        .p2align 2
_m_item_draw:
        ENTER   64
        mov     x19, x0
        bl      _tab_of_item
        cbz     x0, 9f
        mov     x20, x0
        mov     x0, x19
        MSG     "bounds"
        stp     d0, d1, [sp]
        stp     d2, d3, [sp, #16]
        LOAD    x9, g_cur
        cmp     x20, x9
        cset    x21, eq
        cbz     x21, 1f
        CLS     x0, NSColor                     // the active tab: tinted with the
        MSG     "controlAccentColor"            // accent color ...
        ADDR    x9, Ltab_tint
        ldr     d0, [x9]
        MSG     "colorWithAlphaComponent:"
        MSG     "setFill"
        ldp     d0, d1, [sp]
        ldp     d2, d3, [sp, #16]
        fmov    d4, #6.0
        fmov    d5, #6.0
        CLS     x0, NSBezierPath
        MSG     "bezierPathWithRoundedRect:xRadius:yRadius:"
        MSG     "fill"
        CLS     x0, NSColor                     // ... with an accent bar along its bottom
        MSG     "controlAccentColor"
        MSG     "setFill"
        FLOAT   d0, 8
        movi    d1, #0
        ldr     d2, [sp, #16]
        FLOAT   d4, 16
        fsub    d2, d2, d4
        fmov    d3, #2.0
        fmov    d4, #1.0
        fmov    d5, #1.0
        CLS     x0, NSBezierPath
        MSG     "bezierPathWithRoundedRect:xRadius:yRadius:"
        MSG     "fill"
1:      mov     x0, x20                         // the badge
        bl      _tab_count
        mov     x22, x0
        bl      _badge_width
        str     d0, [sp, #32]
        fcmp    d0, #0.0
        b.eq    3f
        ldr     d1, [sp, #16]                   // x = width - PAD_R - CLOSE_W - GAP_T - bw
        FLOAT   d2, (PAD_R + CLOSE_W + GAP_T)
        fsub    d1, d1, d2
        fsub    d1, d1, d0
        str     d1, [sp, #40]
        CLS     x0, NSColor
        MSG     "controlAccentColor"
        cbnz    x21, 4f
        ADDR    x9, Lbadge_dim
        ldr     d0, [x9]
        MSG     "colorWithAlphaComponent:"
4:      MSG     "setFill"
        ldr     d0, [sp, #40]
        FLOAT   d1, ((ITEM_H - BADGE_H) / 2)
        ldr     d2, [sp, #32]
        FLOAT   d3, BADGE_H
        FLOAT   d4, (BADGE_H / 2)
        fmov    d5, d4
        CLS     x0, NSBezierPath
        MSG     "bezierPathWithRoundedRect:xRadius:yRadius:"
        MSG     "fill"
        mov     x0, x22
        bl      _badge_text
        mov     x23, x0
        LOAD    x2, g_attr_badge
        MSG     "sizeWithAttributes:"
        ldr     d2, [sp, #32]                   // centered in the badge
        fsub    d2, d2, d0
        fmov    d4, #0.5
        fmul    d2, d2, d4
        ldr     d0, [sp, #40]
        fadd    d0, d0, d2
        FLOAT   d2, BADGE_H
        fsub    d2, d2, d1
        fmul    d2, d2, d4
        FLOAT   d1, ((ITEM_H - BADGE_H) / 2)
        fadd    d1, d1, d2
        mov     x0, x23
        LOAD    x2, g_attr_badge
        MSG     "drawAtPoint:withAttributes:"
        ldr     d0, [sp, #32]                   // the name gets what's left
        FLOAT   d1, GAP_B
        fadd    d0, d0, d1
        str     d0, [sp, #32]
3:      str     xzr, [sp, #48]                  // a remote tab: its server icon
        ldr     x0, [x20, #T_ROOT]
        bl      _is_remote_root
        cbz     x0, 31f
        LOAD    x22, g_remote_icon_off
        cbz     x21, 30f
        LOAD    x22, g_remote_icon_on
30:     mov     x0, x22
        MSG     "size"
        fmov    d2, d0
        fmov    d3, d1
        FLOAT   d4, ITEM_H                      // centered on the name
        fsub    d4, d4, d3
        fmov    d5, #0.5
        fmul    d1, d4, d5
        frintm  d1, d1
        FLOAT   d0, PAD_L
        mov     x0, x22
        MSG     "drawInRect:"
        FLOAT   d0, (ICON_W + ICON_GAP)
        str     d0, [sp, #48]
31:     FLOAT   d0, PAD_L                       // the name
        ldr     d5, [sp, #48]
        fadd    d0, d0, d5
        FLOAT   d1, 4
        ldr     d2, [sp, #16]
        FLOAT   d4, (PAD_L + GAP_T + CLOSE_W + PAD_R)
        fsub    d2, d2, d4
        ldr     d4, [sp, #32]
        fsub    d2, d2, d4
        fsub    d2, d2, d5
        FLOAT   d3, 16
        LOAD    x2, g_attr_tab_off
        cbz     x21, 2f
        LOAD    x2, g_attr_tab_on
2:      ldr     x0, [x20, #T_TITLE]
        MSG     "drawInRect:withAttributes:"
9:      LEAVE

// - mouseDown:  (PlumbTabItem) show that tab
        .p2align 2
_m_item_down:
        ENTER
        bl      _tab_of_item
        bl      _tab_select
        LEAVE

// - otherMouseDown:  (PlumbTabItem) a middle click closes it
        .p2align 2
_m_item_other_down:
        ENTER
        bl      _tab_of_item
        bl      _tab_close
        LEAVE

        .p2align 2
_tb_no:
        mov     x0, #0
        ret
        .p2align 2
_tb_yes:
        mov     x0, #1
        ret

// ==================================================================== keyboard

// NSEvent *key_monitor(block, NSEvent *e)    local monitor for key downs:
// ⌃Tab / ⌃⇧Tab and ⇧⌘] / ⇧⌘[ cycle through the tabs (before the message box
// or the file list can take them)
        .p2align 2
_key_monitor:
        ENTER
        mov     x19, x1
        CLS     x0, NSApplication
        MSG     "sharedApplication"
        MSG     "modalWindow"
        cbnz    x0, 8f                          // an open panel or alert: not for us
        mov     x0, x19
        MSG     "modifierFlags"
        mov     x9, #0x1e0000                   // shift | control | option | command
        and     x20, x0, x9
        mov     x0, x19
        MSG     "keyCode"
        and     x21, x0, #0xffff
        cmp     x21, #48                        // Tab
        b.ne    2f
        mov     x9, #0x40000                    // ⌃Tab
        cmp     x20, x9
        b.eq    3f
        mov     x9, #0x60000                    // ⌃⇧Tab
        cmp     x20, x9
        b.eq    4f
        b       8f
2:      mov     x9, #0x120000                   // ⇧⌘
        cmp     x20, x9
        b.ne    8f
        cmp     x21, #30                        // ]
        b.eq    3f
        cmp     x21, #33                        // [
        b.eq    4f
8:      mov     x0, x19
        LEAVE
3:      mov     x1, #1
        bl      _tab_step
        mov     x0, #0                          // handled: nobody else sees it
        LEAVE
4:      mov     x1, #-1
        bl      _tab_step
        mov     x0, #0
        LEAVE

// ==================================================================== help

// - gaShowHelp:      the ? (or ⇧⌘?): the keyboard shortcuts, in a popover
        .p2align 2
_m_show_help:
        ENTER
        LOAD    x0, g_help_pop
        cbz     x0, 1f
        MSG     "isShown"
        tst     w0, #0xff
        b.eq    2f
        LOAD    x0, g_help_pop                  // showing: a second click closes it
        mov     x2, #0
        MSG     "performClose:"
        LEAVE
1:      bl      _help_popover
        STORE   x0, g_help_pop
2:      LOAD    x19, g_help
        mov     x0, x19
        MSG     "bounds"
        LOAD    x0, g_help_pop
        mov     x2, x19
        mov     x3, #1                          // NSRectEdgeMinY: below the ?
        MSG     "showRelativeToRect:ofView:preferredEdge:"
        LEAVE

// NSPopover *help_popover()
        .p2align 2
_help_popover:
        ENTER   32
        bl      _help_text
        mov     x19, x0
        CLS     x0, NSTextField
        NSSTR   x2, ""
        MSG     "wrappingLabelWithString:"
        mov     x20, x0
        mov     x2, x19
        MSG     "setAttributedStringValue:"
        mov     x0, x20
        FLOAT   d0, 440
        MSG     "setPreferredMaxLayoutWidth:"
        mov     x0, x20
        MSG     "fittingSize"
        frintp  d0, d0
        frintp  d1, d1
        stp     d0, d1, [sp]
        FLOAT   d0, 18
        FLOAT   d1, 14
        ldp     d2, d3, [sp]
        mov     x0, x20
        MSG     "setFrame:"
        CLS     x0, NSView
        MSG     "alloc"
        movi    d0, #0
        movi    d1, #0
        ldp     d2, d3, [sp]
        FLOAT   d4, 36
        fadd    d2, d2, d4
        FLOAT   d4, 28
        fadd    d3, d3, d4
        MSG     "initWithFrame:"
        mov     x21, x0
        mov     x2, x20
        MSG     "addSubview:"
        CLS     x0, NSViewController
        MSG     "new"
        mov     x22, x0
        mov     x2, x21
        MSG     "setView:"
        CLS     x0, NSPopover
        MSG     "new"
        mov     x23, x0
        mov     x2, x22
        MSG     "setContentViewController:"
        mov     x0, x23
        mov     x2, #1                          // NSPopoverBehaviorTransient
        MSG     "setBehavior:"
        mov     x0, x23
        LEAVE

// NSDictionary *attrs3(NSFont *, NSColor *, NSParagraphStyle *)
        .p2align 2
_attrs3:
        ENTER   48
        stp     x0, x1, [sp]
        str     x2, [sp, #16]
        EXTERN  x9, _NSFontAttributeName
        str     x9, [sp, #24]
        EXTERN  x9, _NSForegroundColorAttributeName
        str     x9, [sp, #32]
        EXTERN  x9, _NSParagraphStyleAttributeName
        str     x9, [sp, #40]
        CLS     x0, NSDictionary
        mov     x2, sp
        add     x3, sp, #24
        mov     x4, #3
        MSG     "dictionaryWithObjects:forKeys:count:"
        LEAVE

// NSAttributedString *help_text()     from Lhelp: "#HEADING" lines, and
// "keys<tab>what they do" lines (the descriptions line up at a tab stop)
        .p2align 2
_help_text:
        ENTER   48
        CLS     x0, NSMutableParagraphStyle     // [sp]: shortcut lines
        MSG     "new"
        mov     x19, x0
        CLS     x0, NSDictionary
        MSG     "dictionary"
        mov     x26, x0
        CLS     x0, NSTextTab
        MSG     "alloc"
        mov     x2, #0                          // NSTextAlignmentLeft
        FLOAT   d0, 150
        mov     x3, x26
        MSG     "initWithTextAlignment:location:options:"
        mov     x2, x0
        CLS     x0, NSArray
        MSG     "arrayWithObject:"
        mov     x2, x0
        mov     x0, x19
        MSG     "setTabStops:"
        mov     x0, x19
        FLOAT   d0, 150
        MSG     "setHeadIndent:"
        mov     x0, x19
        fmov    d0, #3.0
        MSG     "setParagraphSpacing:"
        CLS     x0, NSMutableParagraphStyle     // headings
        MSG     "new"
        mov     x20, x0
        fmov    d0, #10.0
        MSG     "setParagraphSpacingBefore:"
        mov     x0, x20
        fmov    d0, #5.0
        MSG     "setParagraphSpacing:"
        CLS     x0, NSFont                      // the keys
        FLOAT   d0, 12
        ADDR    x9, Lweight_medium
        ldr     d1, [x9]
        MSG     "systemFontOfSize:weight:"
        mov     x21, x0
        CLS     x0, NSColor
        MSG     "labelColor"
        mov     x1, x0
        mov     x0, x21
        mov     x2, x19
        bl      _attrs3
        str     x0, [sp]
        CLS     x0, NSFont                      // what they do
        FLOAT   d0, 12
        MSG     "systemFontOfSize:"
        mov     x21, x0
        CLS     x0, NSColor
        MSG     "secondaryLabelColor"
        mov     x1, x0
        mov     x0, x21
        mov     x2, x19
        bl      _attrs3
        str     x0, [sp, #8]
        CLS     x0, NSFont                      // headings: like CHANGES / GITHUB ACTIONS
        FLOAT   d0, 11
        MSG     "boldSystemFontOfSize:"
        mov     x21, x0
        CLS     x0, NSColor
        MSG     "secondaryLabelColor"
        mov     x1, x0
        mov     x0, x21
        mov     x2, x20
        bl      _attrs3
        str     x0, [sp, #16]
        CLS     x0, NSMutableAttributedString
        MSG     "new"
        mov     x21, x0
        ADDR    x0, Lhelp
        bl      _nsstr_utf8
        NSSTR   x2, "\n"
        MSG     "componentsSeparatedByString:"
        mov     x22, x0
        MSG     "count"
        mov     x23, x0
        mov     x24, #0
1:      cmp     x24, x23
        b.hs    5f
        mov     x0, x22
        mov     x2, x24
        MSG     "objectAtIndex:"
        add     x24, x24, #1
        mov     x25, x0
        MSG     "length"
        cbz     x0, 1b
        mov     x0, x25
        NSSTR   x2, "#"
        MSG     "hasPrefix:"
        tst     w0, #0xff
        b.eq    2f
        mov     x0, x25                         // a heading
        mov     x2, #1
        MSG     "substringFromIndex:"
        ldr     x1, [sp, #16]
        bl      Lht_line
        b       1b
2:      mov     x0, x25                         // keys <tab> what they do
        NSSTR   x2, "\t"
        MSG     "rangeOfString:"
        mov     x26, x0
        mov     x0, x25
        mov     x2, x26
        MSG     "substringToIndex:"
        NSSTR   x2, "\t"
        MSG     "stringByAppendingString:"
        ldr     x1, [sp]
        bl      Lht_add
        add     x2, x26, #1
        mov     x0, x25
        MSG     "substringFromIndex:"
        ldr     x1, [sp, #8]
        bl      Lht_line
        b       1b
5:      mov     x0, x21                         // no newline after the last line
        MSG     "length"
        cbz     x0, 6f
        sub     x2, x0, #1
        mov     x3, #1
        mov     x0, x21
        MSG     "deleteCharactersInRange:"
6:      mov     x0, x21
        LEAVE
// internal: x0 = text, x1 = attributes; appended to x21 (+ "\n" for Lht_line)
Lht_line:
        stp     x29, x30, [sp, #-16]!
        mov     x29, sp
        str     x1, [sp, #-16]!
        NSSTR   x2, "\n"
        MSG     "stringByAppendingString:"
        ldr     x1, [sp], #16
        bl      Lht_add
        ldp     x29, x30, [sp], #16
        ret
Lht_add:
        stp     x29, x30, [sp, #-32]!
        mov     x29, sp
        stp     x0, x1, [sp, #16]
        CLS     x0, NSAttributedString
        MSG     "alloc"
        ldp     x2, x3, [sp, #16]
        MSG     "initWithString:attributes:"
        mov     x2, x0
        mov     x0, x21
        MSG     "appendAttributedString:"
        ldp     x29, x30, [sp], #32
        ret

// ==================================================================== badges

// badges_refresh()     count the background tabs' changes, on another thread
        .globl  _badges_refresh
        .p2align 2
_badges_refresh:
        ENTER
        LOAD    x9, g_count_busy
        cbnz    x9, 9f
        bl      _is_test_mode
        cbnz    x0, 9f
        CLS     x0, NSMutableArray
        MSG     "array"
        mov     x19, x0
        ADDR    x20, g_tabs
        LOAD    x21, g_ntabs
        LOAD    x22, g_cur
1:      cbz     x21, 2f
        ldr     x23, [x20], #8
        sub     x21, x21, #1
        cmp     x23, x22
        b.eq    1b
        CLS     x0, NSValue
        mov     x2, x23
        MSG     "valueWithPointer:"
        mov     x2, x0
        mov     x0, x19
        MSG     "addObject:"
        ldr     x0, [x23, #T_ROOT]
        bl      _nsstr_utf8
        mov     x2, x0
        mov     x0, x19
        MSG     "addObject:"
        b       1b
2:      mov     x0, x19
        MSG     "count"
        cbz     x0, 9f
        mov     x9, #1
        STORE   x9, g_count_busy
        LOAD    x0, g_ctl
        SEL     x2, "tabsCountBg:"
        mov     x3, x19
        MSG     "performSelectorInBackground:withObject:"
9:      LEAVE

// badges_schedule()     the next background count in a minute
        .p2align 2
_badges_schedule:
        ENTER
        CLS     x0, NSObject
        LOAD    x2, g_ctl
        SEL     x3, "tabsCountTick:"
        mov     x4, #0
        MSG     "cancelPreviousPerformRequestsWithTarget:selector:object:"
        LOAD    x0, g_ctl
        SEL     x2, "tabsCountTick:"
        mov     x3, #0
        FLOAT   d0, 60
        MSG     "performSelector:withObject:afterDelay:"
        LEAVE

        .p2align 2
_m_count_tick:
        ENTER
        bl      _badges_refresh
        bl      _badges_schedule
        LEAVE

// - tabsCountBg: [tab, root, ...]  (background) -> tabsCountDone: [tab, count, ...]
        .p2align 2
_m_count_bg:
        ENTER   64
        mov     x19, x2
        bl      _objc_autoreleasePoolPush
        mov     x20, x0
        CLS     x0, NSMutableArray
        MSG     "array"
        mov     x21, x0
        mov     x0, x19
        MSG     "count"
        mov     x22, x0
        mov     x23, #0
1:      cmp     x23, x22
        b.hs    3f
        mov     x0, x19
        add     x2, x23, #1
        MSG     "objectAtIndex:"
        MSG     "UTF8String"
        mov     x24, x0
        stp     xzr, xzr, [sp]                  // raw
        str     xzr, [sp, #16]
        stp     xzr, xzr, [sp, #24]             // entries
        str     xzr, [sp, #40]
        mov     x0, x24
        mov     x1, sp
        bl      _git_status_in
        mov     x25, #-1
        cbnz    x0, 2f                          // git failed: leave the badge alone
        mov     x0, sp
        add     x1, sp, #24
        bl      _git_parse_status
        mov     x25, x0
2:      mov     x0, sp
        bl      _buf_free
        add     x0, sp, #24
        bl      _buf_free
        mov     x0, x19
        mov     x2, x23
        MSG     "objectAtIndex:"
        mov     x2, x0
        mov     x0, x21
        MSG     "addObject:"
        CLS     x0, NSNumber
        mov     x2, x25
        MSG     "numberWithLongLong:"
        mov     x2, x0
        mov     x0, x21
        MSG     "addObject:"
        add     x23, x23, #2
        b       1b
3:      LOAD    x0, g_ctl
        SEL     x2, "tabsCountDone:"
        mov     x3, x21
        mov     x4, #0
        MSG     "performSelectorOnMainThread:withObject:waitUntilDone:"
        mov     x0, x20
        bl      _objc_autoreleasePoolPop
        LEAVE

// - tabsCountDone:      (main thread) the counts into tabs that are still open
// and still in the background
        .p2align 2
_m_count_done:
        ENTER
        mov     x19, x2
        STORE   xzr, g_count_busy
        mov     x0, x19
        MSG     "count"
        mov     x20, x0
        mov     x21, #0
1:      cmp     x21, x20
        b.hs    3f
        mov     x0, x19
        mov     x2, x21
        MSG     "objectAtIndex:"
        MSG     "pointerValue"
        mov     x22, x0
        mov     x0, x19
        add     x2, x21, #1
        MSG     "objectAtIndex:"
        MSG     "longLongValue"
        mov     x23, x0
        add     x21, x21, #2
        tbnz    x23, #63, 1b
        LOAD    x9, g_cur
        cmp     x22, x9
        b.eq    1b
        mov     x0, x22
        bl      _tab_index
        LOAD    x9, g_ntabs
        cmp     x0, x9
        b.hs    1b
        str     x23, [x22, #T_COUNT]
        b       1b
3:      bl      _strip_layout
        LEAVE

// ==================================================================== actions

// - newTab:      ⌘T, File > Open Repository…, the +
        .p2align 2
_m_new_tab:
        ENTER
        LOAD    x9, g_busy                      // let the commit / push finish first
        cbnz    x9, 1f
        LOAD    x9, g_ntabs
        cmp     x9, #MAX_TABS
        b.hs    1f
        bl      _choose_folder
        cbz     x0, 9f
        bl      _tab_open_path
9:      LEAVE
1:      bl      _NSBeep
        LEAVE

// - closeTab:      ⌘W
        .p2align 2
_m_close_tab:
        ENTER
        LOAD    x0, g_cur
        bl      _tab_close
        LEAVE

// - closeTabButton:      a tab's ×
        .p2align 2
_m_close_tab_btn:
        ENTER
        mov     x0, x2
        MSG     "superview"
        bl      _tab_of_item
        bl      _tab_close
        LEAVE

// - nextTab: / previousTab:      ⇧⌘] / ⇧⌘[  (wrapping around)
        .p2align 2
_m_next_tab:
        mov     x1, #1
        b       _tab_step
        .p2align 2
_m_prev_tab:
        mov     x1, #-1
        b       _tab_step
        .p2align 2
_tab_step:
        ENTER
        mov     x19, x1
        LOAD    x20, g_ntabs
        cbz     x20, 9f
        LOAD    x0, g_cur
        bl      _tab_index
        add     x0, x0, x19
        add     x0, x0, x20
        udiv    x9, x0, x20
        msub    x0, x9, x20, x0                 // (i + step + n) mod n
        ADDR    x9, g_tabs
        ldr     x0, [x9, x0, lsl #3]
        bl      _tab_select
9:      LEAVE

// - (BOOL)windowShouldClose:      not while a commit / push runs. Closing
// the window quits; the tabs stay in the session.
        .p2align 2
_m_win_should_close:
        ENTER
        LOAD    x9, g_busy
        cbz     x9, 1f
        bl      _NSBeep
        mov     x0, #0
        LEAVE
1:      bl      _ex_confirm_all                 // unsaved edits? (0: keep the window)
        LEAVE

// tab_root_changed()      the active tab's repository root moved (git init
// resolved a symlink in the folder's path)
        .globl  _tab_root_changed
        .p2align 2
_tab_root_changed:
        ENTER
        LOAD    x19, g_cur
        cbz     x19, 9f
        bl      _git_root
        str     x0, [x19, #T_ROOT]
        bl      _nsstr_utf8
        mov     x2, x0
        ldr     x0, [x19, #T_ITEM]
        MSG     "setToolTip:"
9:      LEAVE

// - applicationWillTerminate:
        .p2align 2
_m_will_terminate:
        ENTER
        bl      _session_save
        mov     x9, #1
        STORE   x9, g_quitting
        LEAVE

// ==================================================================== session

// NSUserDefaults *defaults()      (--tabs-test keeps its session apart)
        .p2align 2
_defaults:
        ENTER
        LOAD    x9, g_tabstest
        cbnz    x9, 1f
        CLS     x0, NSUserDefaults
        MSG     "standardUserDefaults"
        LEAVE
1:      LOAD    x0, g_test_defaults
        cbnz    x0, 2f
        CLS     x0, NSUserDefaults
        MSG     "alloc"
        NSSTR   x2, "plumb.tabstest"
        MSG     "initWithSuiteName:"
        STORE   x0, g_test_defaults
2:      LEAVE

// session_migrate()     Plumb used to be GitAsm (bundle id local.gitasm):
// the first launch without a session of its own takes GitAsm's over
        .p2align 2
_session_migrate:
        ENTER
        LOAD    x9, g_tabstest                  // never in the tabs self-test
        cbnz    x9, 9f
        CLS     x0, NSUserDefaults
        MSG     "standardUserDefaults"
        mov     x19, x0
        NSSTR   x2, "Tabs"
        MSG     "objectForKey:"
        cbnz    x0, 9f                          // has its own session already
        mov     x0, x19
        NSSTR   x2, "local.gitasm"
        MSG     "persistentDomainForName:"
        cbz     x0, 9f
        mov     x20, x0
        NSSTR   x2, "Tabs"
        MSG     "objectForKey:"
        cbz     x0, 9f                          // GitAsm had none either
        CLS     x0, NSBundle
        MSG     "mainBundle"
        MSG     "bundleIdentifier"
        cbz     x0, 9f
        mov     x3, x0
        mov     x0, x19
        mov     x2, x20
        MSG     "setPersistentDomain:forName:"
9:      LEAVE

// session_save()
        .globl  _session_save
        .p2align 2
_session_save:
        ENTER   16
        bl      _is_test_mode
        cbnz    x0, 9f
        LOAD    x9, g_restoring
        LOAD    x10, g_quitting
        orr     x9, x9, x10
        cbnz    x9, 9f
        CLS     x0, NSMutableArray
        MSG     "array"
        mov     x20, x0
        ADDR    x21, g_tabs
        LOAD    x22, g_ntabs
        mov     x23, #0
        mov     x24, #0                         // index of the active tab
1:      cmp     x23, x22
        b.hs    2f
        ldr     x0, [x21, x23, lsl #3]
        LOAD    x9, g_cur
        cmp     x0, x9
        csel    x24, x23, x24, eq
        add     x23, x23, #1
        bl      _tab_dict
        mov     x2, x0
        mov     x0, x20
        MSG     "addObject:"
        b       1b
2:      bl      _defaults
        mov     x21, x0
        mov     x2, x20
        NSSTR   x3, "Tabs"
        MSG     "setObject:forKey:"
        mov     x0, x21
        mov     x2, x24
        NSSTR   x3, "ActiveTab"
        MSG     "setInteger:forKey:"
        LOAD    x0, g_window
        cbz     x0, 9f
        MSG     "stringWithSavedFrame"
        mov     x2, x0
        mov     x0, x21
        NSSTR   x3, "WindowFrame"
        MSG     "setObject:forKey:"
9:      LEAVE

// tab tab_restore_one(const char *path, NSDictionary *saved or nil)
// A tab for path (with the saved layout and message), put away until it's
// shown; the tab that's already open for that repository; or 0 if path
// isn't a folder (any more).
        .p2align 2
_tab_restore_one:
        ENTER   32                              // [sp] buf   [sp + 24] no repo?
        mov     x19, x0
        mov     x20, x1
        ZBUF    0
        mov     x0, x19
        mov     x1, sp
        bl      _resolve_folder
        tbnz    x0, #63, 8f
        str     x0, [sp, #24]
        ldr     x0, [sp]
        bl      _tab_find_root
        mov     x21, x0
        cbnz    x21, 9f
        LOAD    x9, g_ntabs
        cmp     x9, #MAX_TABS
        b.hs    8f
        ldr     x0, [sp]
        mov     x1, #-1
        bl      _tab_new
        mov     x21, x0
        ldr     x0, [sp, #24]
        bl      _tab_set_norepo
        cbz     x20, 2f
        mov     x0, x20
        bl      _tab_apply
2:      bl      _tab_park
        b       9f
8:      mov     x21, #0
9:      mov     x0, sp
        bl      _buf_free
        mov     x0, x21
        LEAVE

// session_restore()      at launch (not in test modes)
        .globl  _session_restore
        .p2align 2
_session_restore:
        ENTER   16
        mov     x9, #1
        STORE   x9, g_restoring
        bl      _session_migrate
        bl      _defaults
        mov     x19, x0
        NSSTR   x2, "WindowFrame"
        MSG     "stringForKey:"
        STORE   x0, g_frame_str
        mov     x0, x19                         // before tabs: one message box height
        NSSTR   x2, "MessageBoxHeight"          // for all; new tabs (below) start with it
        MSG     "objectForKey:"
        cbz     x0, 11f
        mov     x2, x0
        CLS     x0, NSDictionary
        NSSTR   x3, "BoxHeight"
        MSG     "dictionaryWithObject:forKey:"
11:     STORE   x0, g_legacy
        mov     x0, x19
        NSSTR   x2, "ActiveTab"
        MSG     "integerForKey:"
        mov     x22, x0
        mov     x0, x19
        NSSTR   x2, "Tabs"
        MSG     "arrayForKey:"
        mov     x20, x0
        MSG     "count"
        mov     x21, x0
        mov     x23, #0
1:      cmp     x23, x21                        // the saved tabs, in order
        b.hs    3f
        mov     x0, x20
        mov     x2, x23
        MSG     "objectAtIndex:"
        add     x23, x23, #1
        mov     x24, x0
        CLS     x2, NSDictionary
        MSG     "isKindOfClass:"
        tst     w0, #0xff
        b.eq    1b
        mov     x0, x24
        NSSTR   x2, "Path"
        MSG     "objectForKey:"
        mov     x25, x0
        cbz     x25, 1b
        CLS     x2, NSString
        MSG     "isKindOfClass:"
        tst     w0, #0xff
        b.eq    1b
        mov     x0, x25
        MSG     "UTF8String"
        mov     x1, x24
        bl      _tab_restore_one
        b       1b
3:      LOAD    x0, g_repo_arg                  // a folder on the command line: its
        cbz     x0, 5f                          // tab (new or not) is the one shown
        LOAD    x1, g_legacy
        bl      _tab_restore_one
        cbnz    x0, 4f
        LOAD    x0, g_repo_arg
        bl      _alert_not_repo
        b       5f
4:      bl      _tab_index
        mov     x22, x0
5:      LOAD    x9, g_ntabs                     // nothing to restore: ask
        cbnz    x9, 7f
6:      bl      _choose_folder
        cbnz    x0, 61f
        mov     w0, #0
        bl      _exit
61:     mov     x24, x0
        LOAD    x1, g_legacy
        bl      _tab_restore_one
        cbnz    x0, 62f
        mov     x0, x24
        bl      _alert_not_repo
        b       6b
62:     mov     x22, #0
7:      LOAD    x9, g_ntabs
        cmp     x22, x9
        b.lo    8f
        mov     x22, #0
8:      STORE   xzr, g_restoring
        ADDR    x9, g_tabs
        ldr     x0, [x9, x22, lsl #3]
        bl      _tab_activate
        LOAD    x0, g_window
        mov     x2, #0
        MSG     "makeKeyAndOrderFront:"
        bl      _session_save
        bl      _badges_refresh                 // the other tabs' badges
        bl      _badges_schedule
        LEAVE

// ==================================================================== self-test
//
// plumb --tabs-test OUT.png, with a session in the plumb.tabstest
// defaults domain and PLUMB_NEWTAB=<a repository>: prints the state after
// the restore, after clicking the first tab, after opening a tab for
// PLUMB_NEWTAB, after pressing ⌃Tab and after clicking the second tab's ×;
// then types a message, draws the window to OUT.png and the shortcuts
// popover to OUT.png-help.png, and quits (which saves the session).

        .globl  _tabs_test_start
        .p2align 2
_tabs_test_start:                               // step 0 right away: GitHub is still
        fmov    d0, #0.125                      // busy with the restored tab
        b       1f
_tt_next:
        fmov    d0, #1.5
1:      LOAD    x0, g_ctl
        SEL     x2, "tabsTestStep:"
        mov     x3, #0
        SEL     x1, "performSelector:withObject:afterDelay:"
        b       _objc_msgSend

        .p2align 2
_m_tt_step:
        ENTER   16
        LOAD    x19, g_tt_step
        add     x9, x19, #1
        STORE   x9, g_tt_step
        mov     x0, x19
        bl      _tt_print
        cmp     x19, #0
        b.ne    1f
        ADDR    x9, g_tabs                      // click the first tab
        ldr     x9, [x9]
        ldr     x0, [x9, #T_ITEM]
        mov     x2, #0
        MSG     "mouseDown:"
        b       8f
1:      cmp     x19, #1
        b.ne    2f
        CSTR    x0, "PLUMB_NEWTAB"
        bl      _getenv
        cbz     x0, 8f
        bl      _tab_open_path
        b       8f
2:      cmp     x19, #2
        b.ne    21f
        bl      _tt_ctrl_tab                    // press ⌃Tab
        b       8f
21:     cmp     x19, #3
        b.ne    3f
        ADDR    x9, g_tabs                      // click the second tab's ×
        ldr     x9, [x9, #8]
        ldr     x0, [x9, #T_ITEM]
        MSG     "subviews"
        MSG     "firstObject"
        mov     x2, #0
        MSG     "performClick:"
        b       8f
3:      LOAD    x0, g_msg_field                 // type a message, draw, quit
        NSSTR   x2, "typed in the test"
        MSG     "setString:"
        LOAD    x0, g_tabstest
        bl      _window_png
        bl      _help_popover                   // and the shortcuts
        MSG     "contentViewController"
        MSG     "view"
        mov     x20, x0
        LOAD    x0, g_tabstest
        bl      _nsstr_utf8
        NSSTR   x2, "-help.png"
        MSG     "stringByAppendingString:"
        mov     x1, x0
        mov     x0, x20
        bl      _view_png
        CLS     x0, NSApplication
        MSG     "sharedApplication"
        mov     x2, #0
        MSG     "terminate:"
        LEAVE
8:      bl      _tt_next
        LEAVE

// tt_ctrl_tab()     post a ⌃Tab key down, as if typed (the key monitor sees it)
        .p2align 2
_tt_ctrl_tab:
        ENTER   16
        mov     w9, #9
        strh    w9, [sp, #8]
        CLS     x0, NSString
        add     x2, sp, #8
        mov     x3, #1
        MSG     "stringWithCharacters:length:"
        mov     x6, x0
        mov     x7, x0
        strb    wzr, [sp]                       // isARepeat (on the stack)
        mov     w9, #48                         // keyCode: Tab
        strh    w9, [sp, #2]
        mov     x19, x6
        LOAD    x0, g_window
        MSG     "windowNumber"
        mov     x4, x0
        mov     x6, x19
        mov     x7, x19
        mov     x2, #10                         // NSEventTypeKeyDown
        movi    d0, #0
        movi    d1, #0
        mov     x3, #0x40000                    // control
        movi    d2, #0
        mov     x5, #0
        CLS     x0, NSEvent
        MSG     "keyEventWithType:location:modifierFlags:timestamp:windowNumber:context:characters:charactersIgnoringModifiers:isARepeat:keyCode:"
        mov     x2, x0
        CLS     x0, NSApplication
        MSG     "sharedApplication"
        mov     x3, #0
        MSG     "postEvent:atStart:"
        LEAVE

// view_png(NSView *, NSString *path)
        .p2align 2
_view_png:
        ENTER   32
        mov     x19, x0
        mov     x20, x1
        MSG     "bounds"
        stp     d0, d1, [sp]
        stp     d2, d3, [sp, #16]
        mov     x0, x19
        MSG     "bitmapImageRepForCachingDisplayInRect:"
        mov     x21, x0
        ldp     d0, d1, [sp]
        ldp     d2, d3, [sp, #16]
        mov     x0, x19
        mov     x2, x21
        MSG     "cacheDisplayInRect:toBitmapImageRep:"
        CLS     x0, NSDictionary
        MSG     "dictionary"
        mov     x3, x0
        mov     x0, x21
        mov     x2, #4                          // PNG
        MSG     "representationUsingType:properties:"
        mov     x2, x20
        mov     x3, #1
        MSG     "writeToFile:atomically:"
        LEAVE

// tt_print(step)
        .p2align 2
_tt_print:
        ENTER   64
        str     x0, [sp]
        CSTR    x0, "step %ld:"
        bl      _printf
        LOAD    x9, g_ntabs
        str     x9, [sp]
        CSTR    x0, " tabs=%ld order="
        bl      _printf
        ADDR    x20, g_tabs                     // name(width) in strip order
        LOAD    x21, g_ntabs
        mov     x22, #0
1:      cmp     x22, x21
        b.hs    2f
        ldr     x23, [x20, x22, lsl #3]
        add     x22, x22, #1
        ldr     x0, [x23, #T_ITEM]
        MSG     "frame"
        str     d2, [sp, #8]
        mov     x0, x23
        bl      _tab_count
        str     x0, [sp, #16]
        ldr     x0, [x23, #T_ROOT]
        bl      _tt_name
        str     x0, [sp]
        CSTR    x0, "%s(%.0f,%ld),"
        bl      _printf
        b       1b
2:      LOAD    x19, g_cur
        cbz     x19, 3f
        ldr     x0, [x19, #T_ROOT]
        bl      _tt_name
        str     x0, [sp]
        LOAD    x0, g_msg_field
        MSG     "string"
        MSG     "UTF8String"
        str     x0, [sp, #8]
        CSTR    x0, " active=%s msg=[%s]"
        bl      _printf
        add     x0, sp, #24
        bl      _layout_get
        ldr     d0, [sp, #24]
        str     d0, [sp, #8]
        ldr     d0, [sp, #32]
        str     d0, [sp]
        ldr     d0, [sp, #40]
        str     d0, [sp, #16]
        CSTR    x0, " box=%.0f side=%.0f list=%.0f"
        bl      _printf
        LOAD    x0, g_window                    // the shown view tree is the active tab's
        MSG     "contentView"
        LOAD    x9, g_tab_root
        cmp     x0, x9
        cset    x0, eq
        str     x0, [sp]
        LOAD    x0, g_table                     // the file list fills the sidebar?
        MSG     "frame"
        str     d2, [sp, #8]
        LOAD    x0, g_table
        NSSTR   x2, "name"
        MSG     "tableColumnWithIdentifier:"
        MSG     "width"
        str     d0, [sp, #16]
        CSTR    x0, " shown=%ld table=%.0f name=%.0f"
        bl      _printf
3:      CSTR    x0, ""
        bl      _puts
        mov     x0, #0
        bl      _fflush
        LEAVE

// const char *tt_name(const char *path)     the last path component
        .p2align 2
_tt_name:
        ENTER
        mov     x19, x0
        mov     w1, #'/'
        bl      _strrchr
        cbz     x0, 1f
        add     x0, x0, #1
        LEAVE
1:      mov     x0, x19
        LEAVE

        .section __TEXT,__const
        .p2align 3
Lweight_medium:         .double 0.23    // NSFontWeightMedium
Lweight_semibold:       .double 0.3     // NSFontWeightSemibold
Lbadge_dim:             .double 0.55    // a background tab's badge
Ltab_tint:              .double 0.22    // the active tab's accent tint

// The ? popover: "#HEADING", or "keys<tab>what they do"
Lhelp:
        .ascii  "#TABS\n"
        .ascii  "⌘T  or  +\tOpen a repository (or any folder) in a new tab\n"
        .ascii  "⇧⌘O\tOpen a folder on another machine over SSH: pick a host, browse to it\n"
        .ascii  "⌃Tab   ⌃⇧Tab\tNext / previous tab (or ⇧⌘]  ⇧⌘[)\n"
        .ascii  "Click a tab\tShow it; its number is how many files changed\n"
        .ascii  "⌘W  or  ×\tClose the tab (a middle click on it does too)\n"
        .ascii  "⇧⌘W\tClose the window; the tabs come back next time\n"
        .ascii  "#COMMIT\n"
        .ascii  "⌘Return\tCommit all changes with the message\n"
        .ascii  "Return\tNew line in the message\n"
        .ascii  "Drag  ◢\tResize the message box (double-click resets it)\n"
        .ascii  "Checkboxes\tOnly checked files are committed (right-click: check all / none)\n"
        .ascii  "↑ ↓ ⇅\tPush, Pull or Sync, with how many commits each way\n"
        .ascii  "⌘P   ⇧⌘P   ⇧⌘T\tPush, Pull, Fetch (it also fetches every few minutes)\n"
        .ascii  "Publish Branch\tNo upstream yet: push and track it (or a new GitHub repository)\n"
        .ascii  "#BRANCHES\n"
        .ascii  "⌘B  or  ⎇ main ▾\tSwitch to a local or remote branch\n"
        .ascii  "⇧⌘N\tNew branch from the current one, with your changes\n"
        .ascii  "#CHANGES\n"
        .ascii  "⌃⇧G\tShow Source Control (the activity bar on the left)\n"
        .ascii  "Click a file\tSee its changes; it jumps to the first one\n"
        .ascii  "Right-click\tOpen in Editor, Discard Changes, Reveal in Finder\n"
        .ascii  "Preview\tShow a Markdown file rendered\n"
        .ascii  "⌘F\tFind in the diff (⌘G next, ⇧⌘G previous)\n"
        .ascii  "⌘R\tRefresh (it also updates when files change on disk)\n"
        .ascii  "#EXPLORER\n"
        .ascii  "⇧⌘E\tShow the Explorer: the folder's files\n"
        .ascii  "Click a file\tEdit it; Return keeps the indentation\n"
        .ascii  "⌘S\tSave the file (it asks before unsaved edits get lost)\n"
        .ascii  "⇧⌘V  or  Preview\tShow a Markdown file rendered (or the source again)\n"
        .ascii  "Right-click\tNew file or folder, rename, move to the Trash\n"
        .ascii  "#GITHUB ACTIONS\n"
        .ascii  "Click a run or job\tIts log, or its live progress while it runs\n"
        .ascii  "Double-click\tOpen it on GitHub (right-click works too)\n"
        .ascii  "↻\tCheck GitHub now\n"
        .ascii  "#GENERAL\n"
        .ascii  "?   or   ⇧⌘?\tThese shortcuts\n"
        .ascii  "Plumb menu\tCheck for Updates… (it also checks once a day)\n"
        .asciz  "⌘Q\tQuit; tabs, layout and messages are kept\n"

        .section __DATA,__const                 // the key monitor (a global block)
        .p2align 3
Lkey_block:
        .quad   __NSConcreteGlobalBlock
        .long   0x50000000                      // BLOCK_IS_GLOBAL | BLOCK_HAS_SIGNATURE
        .long   0
        .quad   _key_monitor
        .quad   Lkey_desc
Lkey_desc:
        .quad   0
        .quad   32
        .quad   Lkey_sig
        .section __TEXT,__cstring,cstring_literals
Lkey_sig:       .asciz "@16@?0@8"               // NSEvent *(^)(NSEvent *)

        .data
        .p2align 3
g_tables:               .space 32       // {start, end} of main.s's and actions.s's tables
g_state_size:           .quad 0
g_template:             .quad 0         // the per-tab variables' starting values
g_tabs:                 .space MAX_TABS * 8     // in strip order
g_ntabs:                .quad 0
g_cur:                  .quad 0         // the active tab (its variables are the globals)
g_restoring:            .quad 0
g_quitting:             .quad 0
g_frame_str:            .quad 0
g_legacy:               .quad 0         // {BoxHeight: the old MessageBoxHeight} or nil
g_test_defaults:        .quad 0
g_tt_step:              .quad 0
g_strip:                .quad 0
g_strip_cls:            .quad 0
g_item_cls:             .quad 0
g_plus:                 .quad 0
g_xmark:                .quad 0
g_attr_tab_on:          .quad 0
g_attr_tab_off:         .quad 0
g_widths:               .space MAX_TABS * 8     // doubles, strip_layout
g_help:                 .quad 0         // the ? button
g_help_pop:             .quad 0
g_attr_badge:           .quad 0
g_remote_icon_on:       .quad 0         // a remote tab's icon (active / not)
g_remote_icon_off:      .quad 0
g_count_busy:           .quad 0         // a background count is running

        .subsections_via_symbols
