// explorer.s — Plumb: the Explorer (the folder's files as a tree) and a small
// text editor for them, like VS Code's Explorer view.
//
//   ┌ sidebar ─────────────────┐┌ editor ───────────────────────────────┐
//   │ EXPLORER       ⊕  ⊕  ↻  ⊟ ││ src/server.js  ●                      │
//   │ › .github                ││───────────────────────────────────────│
//   │ ⌄ src                    ││   1  import http from "http";         │
//   │     server.js          M ││   2  const port = 8080;               │
//   │     util.js            U ││   3                                   │
//   │   README.md              ││                                       │
//   └──────────────────────────┘└───────────────────────────────────────┘
//
// Every tab has one PlumbExplorer: the tree's data source and delegate, the
// editor's delegate, and the target of the header buttons and the tree's
// right-click menu. Its state is a struct right after the object (the extra
// bytes of class_createInstance, X_* below), so a tab's Explorer keeps
// working the same whether or not its tab is the active one.
//
// Tree items are NSStrings: the path relative to the folder ("" is the
// folder itself). There is one string per path (X_ITEMS), so the outline
// keeps expansion and selection when it reloads. A folder is listed when
// the outline first asks for its children, and again after every reload
// (main.s reloads after file system events while the Explorer is shown).
// Names are colored by git status and dimmed when git ignores them; .git
// and .DS_Store are hidden.
//
// The editor is an NSTextView (TextKit 1) without line wrapping, with line
// numbers in a PlumbRuler (an NSRulerView). Syntax colors come from
// syntax.s and are the layout manager's temporary attributes, so they never
// touch the text or its undo; they are redone a moment after typing stops.
// Return keeps the line's indentation. ⌘S saves (main.s). Before unsaved
// edits would be lost (another file, closing the tab, quitting) it asks.
// When the file changes on disk and has no unsaved edits, it's read again.
//
// A remote folder (root "ssh://host/path") works the same: listing, reading,
// saving, creating, renaming and deleting are small shell scripts run there
// (git.s runs them over ssh). While its host can't be reached (ex_hold),
// nothing asks it; the tree reloads and a file waiting to be opened opens
// when it's back. There's no Trash or Finder on the host: delete is final.
// A Markdown file can be shown rendered instead (Preview, ⇧⌘V), with the
// renderer of main.s's Source Control preview; Preview stays on for the
// next Markdown file, like there.

        .include "macros.inc"
        .include "theme.inc"

// fields after the object
.equ X_ROOT,     0      // NSString: the folder                        (retained)
.equ X_REPO,     8      // 1: a git work tree (status colors, ignored files)
.equ X_OUTLINE, 16      // NSOutlineView
.equ X_COLST,   24      // its status letter column
.equ X_KIDS,    32      // NSMutableDictionary: item -> its children (NSArray)
.equ X_ITEMS,   40      // NSMutableDictionary: path -> the item for it
.equ X_DIRS,    48      // NSMutableSet: items that are folders
.equ X_STATUS,  56      // NSMutableDictionary: path -> NSNumber (status letter)
.equ X_IGNORED, 64      // NSMutableSet: items git ignores
.equ X_SHOWN,   72      // 1: the sidebar shows the Explorer
.equ X_STALE,   80      // 1: reload when it's shown
.equ X_BUSY,    88      // 1: we are changing the selection ourselves
.equ X_TV,      96      // the editor's NSTextView
.equ X_SCROLL, 104      // its scroll view
.equ X_RULER,  112      // line numbers (PlumbRuler)
.equ X_TITLE,  120      // the open file's path, above the editor
.equ X_FILE,   128      // NSString: the open file's path, or nil      (retained)
.equ X_TEXT,   136      // 1: the file is in the editor as text (else a note)
.equ X_DIRTY,  144      // 1: unsaved edits
.equ X_ENC,    152      // NSStringEncoding it was read with
.equ X_LANG,   160      // syntax.s language (0: plain text)
.equ X_UNDO,   168      // NSUndoManager of the editor
.equ X_RAW,    176      // buf: the file's bytes, as last read or saved
.equ X_LINES,  200      // buf: u32 UTF-16 offsets where lines start
.equ X_PREVIEW, 224     // 1: Markdown files show rendered (the Preview button)
.equ X_PBTN,   232      // the Preview button (shown for Markdown files)
.equ X_PTV,    240      // the rendered page: an NSTextView
.equ X_PSCROLL, 248     // its scroll view (in the editor's place)
.equ X_REMOTE, 256      // 1: the folder is on an ssh host (ssh://…)
.equ X_HOLD,   264      // 1: (remote) the host isn't reachable: don't ask it
.equ X_PENDING, 272     // NSString: a file to open once it is       (retained)
.equ X_SIZE,   280

.equ HDR_H,     36      // header row above the tree
.equ ED_TOP,    44      // path label + separator above the editor
.equ MAX_EDIT,  22      // files below 1 << MAX_EDIT bytes (4 MB) can be edited
.equ MAX_COLOR, 21      // below 1 << MAX_COLOR characters (2M) they get colors

.macro METHOD name, imp, types          // class_addMethod(x20, @selector(name), imp, types)
        mov     x0, x20
        SEL     x1, "\name"
        ADDR    x2, \imp
        CSTR    x3, "\types"
        bl      _class_addMethod
.endm

.macro USTR text                        // x0 = NSString from a UTF-8 literal
        CSTR    x0, "\text"
        bl      _nsstr_utf8
.endm

.macro COLOR reg, idx                   // reg = g_colors[idx]
        ADDR    \reg, _g_colors
        ldr     \reg, [\reg, #(\idx * 8)]
.endm

.macro ZBUF off                         // zero a 24-byte buf at [sp + off]
        stp     xzr, xzr, [sp, #\off]
        str     xzr, [sp, #(\off + 16)]
.endm

        .text

// ==================================================================== setup

// id ex_new(NSView *sidebar, NSView *editorPane, const char *root, u64 repo)
// A tab's Explorer: the tree in sidebar, the editor in editorPane.
        .globl  _ex_new
        .p2align 2
_ex_new:
        ENTER
        mov     x21, x0
        mov     x22, x1
        mov     x23, x2
        mov     x24, x3
        bl      _ex_class
        mov     x1, #X_SIZE
        bl      _class_createInstance
        mov     x19, x0
        bl      _object_getIndexedIvars
        mov     x20, x0
        mov     x0, x23
        bl      _nsstr_utf8
        MSG     "retain"
        str     x0, [x20, #X_ROOT]
        str     x24, [x20, #X_REPO]
        mov     x0, x23
        bl      _is_remote_root
        str     x0, [x20, #X_REMOTE]
        mov     x9, #1
        str     x9, [x20, #X_STALE]
        mov     x9, #4                          // NSUTF8StringEncoding
        str     x9, [x20, #X_ENC]
        CLS     x0, NSMutableDictionary
        MSG     "new"
        str     x0, [x20, #X_KIDS]
        CLS     x0, NSMutableDictionary
        MSG     "new"
        str     x0, [x20, #X_ITEMS]
        CLS     x0, NSMutableDictionary
        MSG     "new"
        str     x0, [x20, #X_STATUS]
        CLS     x0, NSMutableSet
        MSG     "new"
        str     x0, [x20, #X_DIRS]
        CLS     x0, NSMutableSet
        MSG     "new"
        str     x0, [x20, #X_IGNORED]
        CLS     x0, NSUndoManager
        MSG     "new"
        str     x0, [x20, #X_UNDO]
        LOAD    x0, g_ex_all
        mov     x2, x19
        MSG     "addObject:"
        mov     x0, x19
        mov     x1, x21
        bl      _ex_build_tree
        mov     x0, x19
        mov     x1, x22
        bl      _ex_build_editor
        mov     x0, x19
        LEAVE

// Class ex_class()     PlumbExplorer and PlumbRuler, once
        .p2align 2
_ex_class:
        ENTER
        LOAD    x0, g_ex_cls
        cbnz    x0, 9f
        CLS     x0, NSObject
        CSTR    x1, "PlumbExplorer"
        mov     x2, #0
        bl      _objc_allocateClassPair
        mov     x20, x0
        METHOD  "outlineView:numberOfChildrenOfItem:", _m_ex_count, "q@:@@"
        METHOD  "outlineView:child:ofItem:", _m_ex_child, "@@:@q@"
        METHOD  "outlineView:isItemExpandable:", _m_ex_expandable, "B@:@@"
        METHOD  "outlineView:objectValueForTableColumn:byItem:", _m_ex_value, "@@:@@@"
        METHOD  "outlineViewSelectionDidChange:", _m_ex_sel_changed, "v@:@"
        METHOD  "exClick:", _m_ex_click, "v@:@"
        METHOD  "exNewFile:", _m_ex_new_file, "v@:@"
        METHOD  "exNewFolder:", _m_ex_new_folder, "v@:@"
        METHOD  "exRename:", _m_ex_rename, "v@:@"
        METHOD  "exTrash:", _m_ex_trash, "v@:@"
        METHOD  "exReveal:", _m_ex_reveal, "v@:@"
        METHOD  "exRefresh:", _m_ex_refresh, "v@:@"
        METHOD  "exCollapse:", _m_ex_collapse, "v@:@"
        METHOD  "exHighlight:", _m_ex_highlight, "v@:@"
        METHOD  "exTogglePreview:", _m_ex_toggle_preview, "v@:@"
        METHOD  "textDidChange:", _m_ex_text_changed, "v@:@"
        METHOD  "textViewDidChangeSelection:", _m_ex_sel_moved, "v@:@"
        METHOD  "undoManagerForTextView:", _m_ex_undo, "@@:@"
        METHOD  "textView:doCommandBySelector:", _m_ex_command, "B@:@:"
        mov     x0, x20
        bl      _objc_registerClassPair
        STORE   x20, g_ex_cls
        CLS     x0, NSRulerView
        CSTR    x1, "PlumbRuler"
        mov     x2, #0
        bl      _objc_allocateClassPair
        mov     x20, x0
        METHOD  "drawRect:", _m_ruler_draw, "v@:{CGRect={CGPoint=dd}{CGSize=dd}}"
        METHOD  "isFlipped", _m_ex_yes, "B@:"
        METHOD  "isOpaque", _m_ex_yes, "B@:"
        METHOD  "exScrolled:", _m_ruler_scrolled, "v@:@"
        mov     x0, x20
        bl      _objc_registerClassPair
        STORE   x20, g_ruler_cls
        CLS     x0, NSMutableArray
        MSG     "new"
        STORE   x0, g_ex_all
        bl      _ex_attrs_init
        LOAD    x0, g_ex_cls
9:      LEAVE

// Text attributes: tree names (plain, dim, by status), status letters, the
// editor's text and the line numbers.
        .p2align 2
_ex_attrs_init:
        ENTER
        CLS     x0, NSFont
        FLOAT   d0, 13
        MSG     "systemFontOfSize:"
        mov     x19, x0
        mov     x0, x19
        COLOR   x1, COL_TEXT
        bl      _attrs
        STORE   x0, g_ex_attr_name
        CLS     x0, NSColor
        MSG     "tertiaryLabelColor"
        mov     x1, x0
        mov     x0, x19
        bl      _attrs
        STORE   x0, g_ex_attr_dim
        ADDR    x21, g_ex_attr_code
        ADDR    x23, Lcode_colors
        mov     x22, #0
1:      ldrb    w9, [x23, x22]
        ADDR    x10, _g_colors
        ldr     x1, [x10, x9, lsl #3]
        mov     x0, x19
        bl      _attrs
        str     x0, [x21, x22, lsl #3]
        add     x22, x22, #1
        cmp     x22, #4
        b.lo    1b
        CLS     x0, NSFont
        FLOAT   d0, 12
        MSG     "boldSystemFontOfSize:"
        mov     x19, x0
        ADDR    x21, g_ex_attr_letter
        mov     x22, #0
2:      ldrb    w9, [x23, x22]
        ADDR    x10, _g_colors
        ldr     x1, [x10, x9, lsl #3]
        mov     x0, x19
        bl      _attrs
        str     x0, [x21, x22, lsl #3]
        add     x22, x22, #1
        cmp     x22, #4
        b.lo    2b
        mov     x0, #0                          // the editor: monospace, 4-column tabs
        bl      _code_style
        MSG     "retain"
        mov     x19, x0
        STORE   x19, g_ex_para
        LOAD    x0, _g_mono_font
        COLOR   x1, COL_TEXT
        bl      _attrs
        mov     x20, x0
        mov     x2, x19
        EXTERN  x3, _NSParagraphStyleAttributeName
        MSG     "setObject:forKey:"
        STORE   x20, g_ex_text_attrs
        CLS     x0, NSFont                      // line numbers
        FLOAT   d0, 11
        movi    d1, #0
        MSG     "monospacedSystemFontOfSize:weight:"
        mov     x19, x0
        mov     x0, x19
        COLOR   x1, COL_GUTTER
        bl      _attrs
        STORE   x0, g_ruler_attr
        mov     x0, x19
        COLOR   x1, COL_TEXT
        bl      _attrs
        STORE   x0, g_ruler_attr_cur
        LEAVE

// i64 ex_code_index(u64 letter)     0 M, 1 A / U, 2 C, 3 D, -1 none
        .p2align 2
_ex_code_index:
        mov     x9, x0
        mov     x0, #0
        cmp     x9, #'M'
        b.eq    1f
        mov     x0, #1
        cmp     x9, #'A'
        b.eq    1f
        cmp     x9, #'U'
        b.eq    1f
        mov     x0, #2
        cmp     x9, #'C'
        b.eq    1f
        mov     x0, #3
        cmp     x9, #'D'
        b.eq    1f
        mov     x0, #-1
1:      ret

// ex_build_tree(explorer, NSView *pane)    header (EXPLORER + buttons), the tree
        .p2align 2
_ex_build_tree:
        ENTER   32
        mov     x19, x0
        mov     x21, x1
        bl      _object_getIndexedIvars
        mov     x20, x0
        mov     x0, x21
        MSG     "bounds"
        stp     d2, d3, [sp]                    // width, height
        NSSTR   x0, "EXPLORER"
        mov     x1, #11
        mov     x2, #1
        bl      _make_label
        mov     x22, x0
        COLOR   x2, COL_DIM
        MSG     "setTextColor:"
        ldp     d2, d3, [sp]
        FLOAT   d4, 26
        fsub    d1, d3, d4
        FLOAT   d4, 130
        fsub    d2, d2, d4
        FLOAT   d0, 14
        FLOAT   d3, 16
        mov     x0, x22
        mov     x1, x21
        mov     x2, #10
        bl      _place

        mov     x0, x21                         // the header's buttons, right to left
        mov     x1, x19
        NSSTR   x2, "minus.square"
        NSSTR   x3, "Collapse Folders"
        SEL     x4, "exCollapse:"
        mov     x5, #30
        bl      _ex_hbtn
        mov     x0, x21
        mov     x1, x19
        NSSTR   x2, "arrow.clockwise"
        NSSTR   x3, "Refresh Explorer"
        SEL     x4, "exRefresh:"
        mov     x5, #54
        bl      _ex_hbtn
        USTR    "New Folder…"
        mov     x3, x0
        mov     x0, x21
        mov     x1, x19
        NSSTR   x2, "folder.badge.plus"
        SEL     x4, "exNewFolder:"
        mov     x5, #78
        bl      _ex_hbtn
        USTR    "New File…"
        mov     x3, x0
        mov     x0, x21
        mov     x1, x19
        NSSTR   x2, "doc.badge.plus"
        SEL     x4, "exNewFile:"
        mov     x5, #102
        bl      _ex_hbtn

        CLS     x0, NSScrollView                // the tree
        MSG     "alloc"
        RECT    0, 0, 300, 600
        MSG     "initWithFrame:"
        mov     x22, x0
        mov     x2, #1
        MSG     "setHasVerticalScroller:"
        mov     x0, x22
        mov     x2, #1
        MSG     "setAutohidesScrollers:"
        mov     x0, x22
        mov     x2, #0
        MSG     "setBorderType:"
        CLS     x0, NSOutlineView
        MSG     "alloc"
        RECT    0, 0, 300, 600
        MSG     "initWithFrame:"
        mov     x23, x0
        str     x23, [x20, #X_OUTLINE]
        CLS     x0, NSTableColumn
        MSG     "alloc"
        NSSTR   x2, "name"
        MSG     "initWithIdentifier:"
        mov     x24, x0
        FLOAT   d0, 260
        MSG     "setWidth:"
        mov     x0, x24
        mov     x2, #1
        MSG     "setResizingMask:"
        mov     x0, x24
        mov     x2, #0
        MSG     "setEditable:"
        mov     x0, x24
        MSG     "dataCell"
        mov     x2, #4                          // long names end in "…"
        MSG     "setLineBreakMode:"
        CLS     x0, NSTableColumn
        MSG     "alloc"
        NSSTR   x2, "st"
        MSG     "initWithIdentifier:"
        mov     x25, x0
        str     x25, [x20, #X_COLST]
        FLOAT   d0, 18
        MSG     "setWidth:"
        mov     x0, x25
        mov     x2, #0
        MSG     "setResizingMask:"
        mov     x0, x25
        mov     x2, #0
        MSG     "setEditable:"
        mov     x0, x23
        mov     x2, x24
        MSG     "addTableColumn:"
        mov     x0, x23
        mov     x2, x25
        MSG     "addTableColumn:"
        mov     x0, x23
        mov     x2, x24
        MSG     "setOutlineTableColumn:"
        mov     x0, x23
        mov     x2, #0
        MSG     "setHeaderView:"
        mov     x0, x23
        FLOAT   d0, 20
        MSG     "setRowHeight:"
        mov     x0, x23
        mov     x2, #5                          // the name column takes the width
        MSG     "setColumnAutoresizingStyle:"
        mov     x0, x23
        mov     x2, #0
        MSG     "setAutoresizesOutlineColumn:"
        mov     x0, x23
        mov     x2, #1                          // NSTableViewStyleFullWidth
        MSG     "setStyle:"
        mov     x0, x23
        FLOAT   d0, 12
        MSG     "setIndentationPerLevel:"
        mov     x0, x23
        mov     x2, x19
        MSG     "setDataSource:"
        mov     x0, x23
        mov     x2, x19
        MSG     "setDelegate:"
        mov     x0, x23
        mov     x2, x19
        MSG     "setTarget:"
        mov     x0, x23
        SEL     x2, "exClick:"
        MSG     "setAction:"

        CLS     x0, NSMenu                      // right-click menu
        MSG     "new"
        mov     x24, x0
        USTR    "New File…"
        mov     x1, x0
        mov     x0, x24
        SEL     x2, "exNewFile:"
        mov     x3, x19
        bl      _ex_mitem
        USTR    "New Folder…"
        mov     x1, x0
        mov     x0, x24
        SEL     x2, "exNewFolder:"
        mov     x3, x19
        bl      _ex_mitem
        mov     x0, x24
        bl      _ex_msep
        USTR    "Rename…"
        mov     x1, x0
        mov     x0, x24
        SEL     x2, "exRename:"
        mov     x3, x19
        bl      _ex_mitem
        mov     x0, x24
        NSSTR   x1, "Move to Trash"
        SEL     x2, "exTrash:"
        mov     x3, x19
        bl      _ex_mitem
        mov     x0, x24
        bl      _ex_msep
        mov     x0, x24
        NSSTR   x1, "Reveal in Finder"
        SEL     x2, "exReveal:"
        mov     x3, x19
        bl      _ex_mitem
        mov     x0, x23
        mov     x2, x24
        MSG     "setMenu:"
        mov     x0, x22
        mov     x2, x23
        MSG     "setDocumentView:"
        ldp     d2, d3, [sp]
        FLOAT   d4, HDR_H
        fsub    d3, d3, d4
        movi    d0, #0
        movi    d1, #0
        mov     x0, x22
        mov     x1, x21
        mov     x2, #18
        bl      _place
        LEAVE

// NSButton *ex_hbtn(NSView *view, id target, NSString *symbol, NSString *tip,
//                   SEL action, u64 right)
// A borderless SF Symbol button in the header row, `right` points from the
// view's right edge.
        .p2align 2
_ex_hbtn:
        ENTER
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        mov     x23, x4
        mov     x24, x5
        CLS     x0, NSImage
        mov     x2, x21
        mov     x3, x22
        MSG     "imageWithSystemSymbolName:accessibilityDescription:"
        mov     x2, x0
        mov     x3, x20
        mov     x4, x23
        CLS     x0, NSButton
        MSG     "buttonWithImage:target:action:"
        mov     x25, x0
        mov     x2, #0
        MSG     "setBordered:"
        mov     x0, x25
        mov     x2, x22
        MSG     "setToolTip:"
        CLS     x0, NSColor
        MSG     "secondaryLabelColor"
        mov     x2, x0
        mov     x0, x25
        MSG     "setContentTintColor:"
        mov     x0, x19
        MSG     "bounds"
        ucvtf   d4, x24
        fsub    d0, d2, d4
        FLOAT   d4, 30
        fsub    d1, d3, d4
        FLOAT   d2, 22
        FLOAT   d3, 22
        mov     x0, x25
        mov     x1, x19
        mov     x2, #9                          // stick to the right and the top
        bl      _place
        mov     x0, x25
        LEAVE

// ex_mitem(NSMenu *menu, NSString *title, SEL action, id target)
        .p2align 2
_ex_mitem:
        ENTER
        mov     x19, x0
        mov     x20, x3
        mov     x3, x2
        mov     x2, x1
        NSSTR   x4, ""
        MSG     "addItemWithTitle:action:keyEquivalent:"
        mov     x2, x20
        MSG     "setTarget:"
        LEAVE

        .p2align 2
_ex_msep:
        ENTER
        mov     x19, x0
        CLS     x0, NSMenuItem
        MSG     "separatorItem"
        mov     x2, x0
        mov     x0, x19
        MSG     "addItem:"
        LEAVE

// ex_build_editor(explorer, NSView *pane)    the open file's path, the editor
        .p2align 2
_ex_build_editor:
        ENTER   32
        mov     x19, x0
        mov     x21, x1
        bl      _object_getIndexedIvars
        mov     x20, x0
        mov     x0, x21
        MSG     "bounds"
        stp     d2, d3, [sp]
        NSSTR   x0, ""
        mov     x1, #13
        mov     x2, #1
        bl      _make_label
        str     x0, [x20, #X_TITLE]
        ldp     d2, d3, [sp]
        FLOAT   d4, 32
        fsub    d1, d3, d4
        FLOAT   d4, 138                         // (room for Preview)
        fsub    d2, d2, d4
        FLOAT   d0, 14
        FLOAT   d3, 20
        mov     x1, x21
        mov     x2, #10
        bl      _place
        CLS     x0, NSBox                       // separator line
        MSG     "alloc"
        RECT    0, 0, 100, 1
        MSG     "initWithFrame:"
        mov     x22, x0
        mov     x2, #2                          // NSBoxSeparator
        MSG     "setBoxType:"
        ldp     d2, d3, [sp]
        FLOAT   d4, ED_TOP
        fsub    d1, d3, d4
        movi    d0, #0
        FLOAT   d3, 1
        mov     x0, x22
        mov     x1, x21
        mov     x2, #10
        bl      _place

        CLS     x0, NSTextView                  // the editor
        MSG     "scrollableTextView"
        mov     x22, x0
        str     x22, [x20, #X_SCROLL]
        MSG     "documentView"
        mov     x23, x0
        str     x23, [x20, #X_TV]
        MSG     "layoutManager"                 // TextKit 1 (temporary attributes)
        mov     x2, #1
        MSG     "setAllowsNonContiguousLayout:"
        mov     x0, x23
        mov     x2, #0
        MSG     "setRichText:"
        mov     x0, x23
        mov     x2, #0
        MSG     "setUsesRuler:"
        mov     x0, x23
        mov     x2, #0
        MSG     "setEditable:"
        mov     x0, x23
        mov     x2, #1
        MSG     "setAllowsUndo:"
        mov     x0, x23
        mov     x2, #1
        MSG     "setUsesFindBar:"
        mov     x0, x23
        mov     x2, #1
        MSG     "setIncrementalSearchingEnabled:"
        mov     x0, x23                         // code is not prose
        mov     x2, #0
        MSG     "setAutomaticQuoteSubstitutionEnabled:"
        mov     x0, x23
        mov     x2, #0
        MSG     "setAutomaticDashSubstitutionEnabled:"
        mov     x0, x23
        mov     x2, #0
        MSG     "setAutomaticTextReplacementEnabled:"
        mov     x0, x23
        mov     x2, #0
        MSG     "setAutomaticSpellingCorrectionEnabled:"
        mov     x0, x23
        mov     x2, #0
        MSG     "setContinuousSpellCheckingEnabled:"
        mov     x0, x23
        mov     x2, #0
        MSG     "setGrammarCheckingEnabled:"
        mov     x0, x23
        mov     x2, #0
        MSG     "setAutomaticLinkDetectionEnabled:"
        mov     x0, x23
        mov     x2, #0
        MSG     "setAutomaticDataDetectionEnabled:"
        mov     x0, x23
        mov     x2, #0
        MSG     "setSmartInsertDeleteEnabled:"
        mov     x0, x23
        LOAD    x2, _g_mono_font
        MSG     "setFont:"
        mov     x0, x23
        LOAD    x2, g_ex_para
        MSG     "setDefaultParagraphStyle:"
        mov     x0, x23
        LOAD    x2, g_ex_text_attrs
        MSG     "setTypingAttributes:"
        mov     x0, x23
        SIZE    4, 6
        MSG     "setTextContainerInset:"
        mov     x0, x23
        mov     x2, x19
        MSG     "setDelegate:"
        mov     x0, x23                         // no wrapping: long lines scroll sideways
        mov     x2, #1
        MSG     "setHorizontallyResizable:"
        mov     x0, x23
        mov     x2, #18
        MSG     "setAutoresizingMask:"
        ADDR    x9, Lbig
        ldr     d0, [x9]
        fmov    d1, d0
        mov     x0, x23
        MSG     "setMaxSize:"
        mov     x0, x23
        MSG     "textContainer"
        mov     x24, x0
        mov     x2, #0
        MSG     "setWidthTracksTextView:"
        ADDR    x9, Lbig
        ldr     d0, [x9]
        fmov    d1, d0
        mov     x0, x24
        MSG     "setContainerSize:"
        mov     x0, x22
        mov     x2, #1
        MSG     "setHasHorizontalScroller:"
        mov     x0, x22
        mov     x2, #1
        MSG     "setAutohidesScrollers:"
        mov     x0, x22
        mov     x2, #0
        MSG     "setBorderType:"

        LOAD    x0, g_ruler_cls                 // line numbers
        MSG     "alloc"
        mov     x2, x22
        mov     x3, #1                          // NSVerticalRuler
        MSG     "initWithScrollView:orientation:"
        mov     x24, x0
        str     x24, [x20, #X_RULER]
        movi    d0, #0
        MSG     "setReservedThicknessForMarkers:"
        mov     x0, x24
        movi    d0, #0
        MSG     "setReservedThicknessForAccessoryView:"
        mov     x0, x24
        FLOAT   d0, 44
        MSG     "setRuleThickness:"
        mov     x0, x22
        mov     x2, x24
        MSG     "setVerticalRulerView:"
        mov     x0, x22
        mov     x2, #1
        MSG     "setHasVerticalRuler:"
        mov     x0, x24
        mov     x2, x23
        MSG     "setClientView:"
        mov     x0, x22
        MSG     "contentView"                   // redraw the numbers on scrolling
        mov     x25, x0
        mov     x2, #1
        MSG     "setPostsBoundsChangedNotifications:"
        CLS     x0, NSNotificationCenter
        MSG     "defaultCenter"
        mov     x2, x24
        SEL     x3, "exScrolled:"
        EXTERN  x4, _NSViewBoundsDidChangeNotification
        mov     x5, x25
        MSG     "addObserver:selector:name:object:"
        ldp     d2, d3, [sp]
        FLOAT   d4, ED_TOP
        fsub    d3, d3, d4
        movi    d0, #0
        movi    d1, #0
        mov     x0, x22
        mov     x1, x21
        mov     x2, #18
        bl      _place

        NSSTR   x2, "Preview"                   // Markdown: rendered or not
        mov     x3, x19
        SEL     x4, "exTogglePreview:"
        CLS     x0, NSButton
        MSG     "buttonWithTitle:target:action:"
        mov     x22, x0
        str     x22, [x20, #X_PBTN]
        mov     x2, #1                          // NSButtonTypePushOnPushOff
        MSG     "setButtonType:"
        mov     x0, x22
        mov     x2, #1
        MSG     "setHidden:"
        USTR    "Show the Markdown rendered (⇧⌘V)"
        mov     x2, x0
        mov     x0, x22
        MSG     "setToolTip:"
        ldp     d2, d3, [sp]
        FLOAT   d4, 110
        fsub    d0, d2, d4
        FLOAT   d4, 37
        fsub    d1, d3, d4
        FLOAT   d2, 100
        FLOAT   d3, 30
        mov     x0, x22
        mov     x1, x21
        mov     x2, #9
        bl      _place

        CLS     x0, NSTextView                  // the rendered page, in the
        MSG     "scrollableTextView"            // editor's place when shown
        mov     x22, x0
        str     x22, [x20, #X_PSCROLL]
        MSG     "documentView"
        mov     x23, x0
        str     x23, [x20, #X_PTV]
        MSG     "layoutManager"                 // TextKit 1 (tables are NSTextBlocks)
        mov     x0, x23
        mov     x2, #0
        MSG     "setEditable:"
        mov     x0, x23
        mov     x2, #1
        MSG     "setSelectable:"
        mov     x0, x23
        mov     x2, #1
        MSG     "setUsesFindBar:"
        mov     x0, x23
        mov     x2, #1
        MSG     "setIncrementalSearchingEnabled:"
        mov     x0, x23
        SIZE    8, 10
        MSG     "setTextContainerInset:"
        mov     x0, x22
        mov     x2, #0
        MSG     "setBorderType:"
        mov     x0, x22
        mov     x2, #1
        MSG     "setHidden:"
        ldp     d2, d3, [sp]
        FLOAT   d4, ED_TOP
        fsub    d3, d3, d4
        movi    d0, #0
        movi    d1, #0
        mov     x0, x22
        mov     x1, x21
        mov     x2, #18
        bl      _place
        mov     x0, x20
        bl      _ex_idle
        LEAVE

// ==================================================================== main.s's side

// ex_show(explorer, u64 shown)      the sidebar now shows it (1) or not (0)
        .globl  _ex_show
        .p2align 2
_ex_show:
        ENTER
        cbz     x0, 9f
        mov     x20, x1
        bl      _object_getIndexedIvars
        mov     x19, x0
        str     x20, [x19, #X_SHOWN]
        cbz     x20, 9f
        ldr     x9, [x19, #X_STALE]
        cbz     x9, 9f
        mov     x0, x19
        bl      _ex_reload
9:      LEAVE

// ex_refresh(explorer)      files may have changed: reload now if it's shown,
// else when it is
        .globl  _ex_refresh
        .p2align 2
_ex_refresh:
        ENTER
        cbz     x0, 9f
        bl      _object_getIndexedIvars
        mov     x19, x0
        ldr     x9, [x19, #X_SHOWN]
        cbnz    x9, 1f
        mov     x9, #1
        str     x9, [x19, #X_STALE]
        b       9f
1:      mov     x0, x19
        bl      _ex_reload
9:      LEAVE

// ex_set_root(explorer, const char *root, u64 repo)     (git init made it a repository)
        .globl  _ex_set_root
        .p2align 2
_ex_set_root:
        ENTER
        cbz     x0, 9f
        mov     x20, x1
        mov     x21, x2
        bl      _object_getIndexedIvars
        mov     x19, x0
        mov     x0, x20
        bl      _nsstr_utf8
        MSG     "retain"
        ldr     x9, [x19, #X_ROOT]
        str     x0, [x19, #X_ROOT]
        mov     x0, x9
        bl      _objc_release
        str     x21, [x19, #X_REPO]
        mov     x0, x20
        bl      _is_remote_root
        str     x0, [x19, #X_REMOTE]
        ldr     x0, [x19, #X_STATUS]
        MSG     "removeAllObjects"
        mov     x9, #1
        str     x9, [x19, #X_STALE]
        ldr     x9, [x19, #X_SHOWN]
        cbz     x9, 9f
        mov     x0, x19
        bl      _ex_reload
9:      LEAVE

// ex_set_status(explorer, const buf *entries)     git status (git.s entries)
// for the colors; a folder takes the color of the changes inside it
        .globl  _ex_set_status
        .p2align 2
_ex_set_status:
        ENTER
        cbz     x0, 9f
        mov     x20, x1
        bl      _object_getIndexedIvars
        mov     x19, x0
        ldr     x0, [x19, #X_STATUS]
        MSG     "removeAllObjects"
        ldp     x21, x22, [x20]
        add     x22, x21, x22
1:      cmp     x21, x22
        b.hs    9f
        ldr     x0, [x21]                       // path
        ldp     w1, w23, [x21, #8]              // length, status letter
        add     x21, x21, #16
        bl      _nsstr_bytes
        mov     x24, x0
        CLS     x0, NSNumber
        mov     x2, x23
        MSG     "numberWithUnsignedInt:"
        mov     x25, x0
        ldr     x0, [x19, #X_STATUS]
        mov     x2, x25
        mov     x3, x24
        MSG     "setObject:forKey:"
        cmp     w23, #'D'                       // deleted files aren't in the tree
        b.eq    1b
2:      mov     x0, x24                         // its folders, up to one that has a color
        MSG     "stringByDeletingLastPathComponent"
        mov     x24, x0
        MSG     "length"
        cbz     x0, 1b
        ldr     x0, [x19, #X_STATUS]
        mov     x2, x24
        MSG     "objectForKey:"
        cbnz    x0, 1b
        ldr     x0, [x19, #X_STATUS]
        mov     x2, x25
        mov     x3, x24
        MSG     "setObject:forKey:"
        b       2b
9:      LEAVE

// NSString *ex_file(explorer)      the open file (relative path) or nil
        .globl  _ex_file
        .p2align 2
_ex_file:
        ENTER
        cbz     x0, 9f
        bl      _object_getIndexedIvars
        ldr     x0, [x0, #X_FILE]
9:      LEAVE

// NSView *ex_focus_view(explorer)     the editor with a file in it, else the tree
        .globl  _ex_focus_view
        .p2align 2
_ex_focus_view:
        ENTER
        cbz     x0, 9f
        bl      _object_getIndexedIvars
        ldr     x9, [x0, #X_TEXT]
        cbz     x9, 1f
        ldr     x0, [x0, #X_TV]
        b       9f
1:      ldr     x0, [x0, #X_OUTLINE]
9:      LEAVE

// ex_focus(explorer)      typing goes there
        .globl  _ex_focus
        .p2align 2
_ex_focus:
        ENTER
        bl      _ex_focus_view
        cbz     x0, 9f
        mov     x19, x0
        MSG     "window"
        mov     x2, x19
        MSG     "makeFirstResponder:"
9:      LEAVE

// ex_open(explorer, NSString *path)     open a file (session, tests) and show
// it in the tree; nothing if it's not a file (any more)
        .globl  _ex_open
        .p2align 2
_ex_open:
        ENTER   16
        cbz     x0, 9f
        mov     x20, x1
        cbz     x20, 9f
        bl      _object_getIndexedIvars
        mov     x19, x0
        mov     x0, x20
        MSG     "length"
        cbz     x0, 9f
        ldr     x9, [x19, #X_REMOTE]            // remote: as it is (ex_load says if it
        cbz     x9, 1f                          // can't), or once the host answers
        ldr     x9, [x19, #X_HOLD]
        cbz     x9, 2f
        mov     x0, x20
        MSG     "retain"
        ldr     x9, [x19, #X_PENDING]
        str     x0, [x19, #X_PENDING]
        mov     x0, x9
        bl      _objc_release
        b       9f
1:      ldr     x0, [x19, #X_ROOT]
        mov     x2, x20
        MSG     "stringByAppendingPathComponent:"
        mov     x21, x0
        strb    wzr, [sp]
        CLS     x0, NSFileManager
        MSG     "defaultManager"
        mov     x2, x21
        mov     x3, sp
        MSG     "fileExistsAtPath:isDirectory:"
        tst     w0, #0xff
        b.eq    9f
        ldrb    w9, [sp]
        cbnz    w9, 9f
2:      mov     x0, x19
        mov     x1, x20
        bl      _ex_load
        mov     x0, x19
        ldr     x1, [x19, #X_FILE]
        bl      _ex_reveal
9:      LEAVE

// ex_test_type(explorer, NSString *text)     --type (snapshot): at the end of
// line 2, type text, Return (keeps the indentation) and "z"; then the colors
        .globl  _ex_test_type
        .p2align 2
_ex_test_type:
        ENTER
        cbz     x0, 9f
        mov     x20, x1
        bl      _object_getIndexedIvars
        mov     x19, x0
        ldr     x9, [x19, #X_TEXT]
        cbz     x9, 9f
        ldr     x21, [x19, #X_TV]
        mov     x0, x21
        MSG     "textStorage"
        MSG     "length"
        mov     x2, x0
        ldr     x9, [x19, #(X_LINES + 8)]
        cmp     x9, #12
        b.lo    1f
        ldr     x9, [x19, #X_LINES]
        ldr     w2, [x9, #8]                    // line 3's start - 1: line 2's end
        sub     x2, x2, #1
1:      mov     x0, x21
        mov     x3, #0
        MSG     "setSelectedRange:"
        mov     x0, x21
        mov     x2, x20
        mov     x3, #0x7fffffffffffffff
        mov     x4, #0
        MSG     "insertText:replacementRange:"
        mov     x0, x21
        SEL     x2, "insertNewline:"
        MSG     "doCommandBySelector:"
        mov     x0, x21
        NSSTR   x2, "z"
        mov     x3, #0x7fffffffffffffff
        mov     x4, #0
        MSG     "insertText:replacementRange:"
        mov     x0, x19
        bl      _ex_highlight
9:      LEAVE

// ==================================================================== the tree

// NSArray *ex_kids(fields, id item)       a folder's children (nil item: the top)
        .p2align 2
_ex_kids:
        ENTER
        mov     x19, x0
        mov     x20, x1
        cbnz    x20, 1f
        NSSTR   x20, ""
1:      ldr     x0, [x19, #X_KIDS]
        mov     x2, x20
        MSG     "objectForKey:"
        cbnz    x0, 9f
        mov     x0, x19
        mov     x1, x20
        bl      _ex_list
        mov     x21, x0
        ldr     x0, [x19, #X_KIDS]
        mov     x2, x21
        mov     x3, x20
        MSG     "setObject:forKey:"
        mov     x0, x21
9:      LEAVE

// NSString *ex_item(fields, NSString *path)     the one item for path
        .p2align 2
_ex_item:
        ENTER
        mov     x19, x0
        mov     x20, x1
        ldr     x0, [x19, #X_ITEMS]
        mov     x2, x20
        MSG     "objectForKey:"
        cbnz    x0, 9f
        mov     x0, x20
        MSG     "copy"
        mov     x21, x0
        ldr     x0, [x19, #X_ITEMS]
        mov     x2, x21
        mov     x3, x21
        MSG     "setObject:forKey:"
        mov     x0, x21
        MSG     "release"                       // the dictionary keeps it
        mov     x0, x21
9:      LEAVE

// u64 ex_is_dir(fields, id item)
        .p2align 2
_ex_is_dir:
        ENTER
        mov     x9, x0
        mov     x0, #0
        cbz     x1, 9f
        mov     x2, x1
        ldr     x0, [x9, #X_DIRS]
        MSG     "containsObject:"
        and     x0, x0, #1
9:      LEAVE

// NSArray *ex_list(fields, NSString *path)     a folder's entries: folders
// first, then files, each in Finder order
        .p2align 2
_ex_list:
        ENTER   32
        mov     x19, x0
        mov     x20, x1
        mov     x0, x20
        MSG     "length"
        mov     x27, x0                         // 0: the top
        ldr     x0, [x19, #X_IGNORED]           // inside an ignored folder: all ignored
        mov     x2, x20
        MSG     "containsObject:"
        and     x28, x0, #1
        ldr     x9, [x19, #X_REMOTE]            // "d<name>" / "f<name>" entries
        cbz     x9, 1f
        mov     x0, x19
        mov     x1, x20
        bl      _ex_list_remote
        b       2f
1:      ldr     x0, [x19, #X_ROOT]
        cbz     x27, 11f
        mov     x2, x20
        MSG     "stringByAppendingPathComponent:"
11:     bl      _ex_list_local
2:      mov     x23, x0
        CLS     x0, NSMutableArray
        MSG     "array"
        mov     x24, x0                         // folders
        CLS     x0, NSMutableArray
        MSG     "array"
        mov     x25, x0                         // files
        mov     x0, x23
        MSG     "count"
        mov     x26, x0
Lel_loop:
        cbz     x26, Lel_done
        sub     x26, x26, #1
        mov     x0, x23
        mov     x2, x26
        MSG     "objectAtIndex:"
        str     x0, [sp, #24]                   // "d<name>"
        mov     x2, #1
        MSG     "substringFromIndex:"
        str     x0, [sp]                        // name
        NSSTR   x2, ".git"
        MSG     "isEqualToString:"
        tst     w0, #0xff
        b.ne    Lel_loop
        ldr     x0, [sp]
        NSSTR   x2, ".DS_Store"
        MSG     "isEqualToString:"
        tst     w0, #0xff
        b.ne    Lel_loop
        ldr     x0, [sp]
        cbz     x27, 2f
        mov     x0, x20
        ldr     x2, [sp]
        MSG     "stringByAppendingPathComponent:"
2:      mov     x1, x0
        mov     x0, x19
        bl      _ex_item
        str     x0, [sp, #16]                   // its item
        cbz     x28, 3f
        mov     x2, x0
        ldr     x0, [x19, #X_IGNORED]
        MSG     "addObject:"
3:      ldr     x0, [sp, #24]
        mov     x2, #0
        MSG     "characterAtIndex:"
        and     w9, w0, #0xffff
        cmp     w9, #'d'
        cset    w9, eq
        ldr     x2, [sp, #16]
        ldr     x0, [x19, #X_DIRS]
        cbz     w9, 4f
        MSG     "addObject:"
        mov     x0, x24
        b       5f
4:      MSG     "removeObject:"
        mov     x0, x25
5:      ldr     x2, [sp, #16]
        MSG     "addObject:"
        b       Lel_loop
Lel_done:
        mov     x0, x24
        SEL     x2, "localizedStandardCompare:"
        MSG     "sortUsingSelector:"
        mov     x0, x25
        SEL     x2, "localizedStandardCompare:"
        MSG     "sortUsingSelector:"
        mov     x0, x24
        mov     x2, x25
        MSG     "addObjectsFromArray:"
        mov     x0, x24
        LEAVE

// NSArray *ex_list_local(NSString *folder)      "d<name>" / "f<name>" entries
        .p2align 2
_ex_list_local:
        ENTER   16
        mov     x19, x0
        CLS     x0, NSMutableArray
        MSG     "array"
        mov     x20, x0
        CLS     x0, NSFileManager
        MSG     "defaultManager"
        mov     x21, x0
        mov     x2, x19
        mov     x3, #0
        MSG     "contentsOfDirectoryAtPath:error:"
        mov     x22, x0                         // (nil if unreadable)
        MSG     "count"
        mov     x23, x0
        mov     x24, #0
1:      cmp     x24, x23
        b.hs    9f
        mov     x0, x22
        mov     x2, x24
        MSG     "objectAtIndex:"
        mov     x25, x0
        add     x24, x24, #1
        mov     x2, x0
        mov     x0, x19
        MSG     "stringByAppendingPathComponent:"
        mov     x2, x0
        strb    wzr, [sp]
        mov     x0, x21
        mov     x3, sp
        MSG     "fileExistsAtPath:isDirectory:"
        ldrb    w9, [sp]
        NSSTR   x0, "f"
        cbz     w9, 2f
        NSSTR   x0, "d"
2:      mov     x2, x25
        MSG     "stringByAppendingString:"
        mov     x2, x0
        mov     x0, x20
        MSG     "addObject:"
        b       1b
9:      mov     x0, x20
        LEAVE

// NSArray *ex_list_remote(fields, NSString *path)     the same, from the host
// (nothing while it can't be reached)
        .p2align 2
_ex_list_remote:
        ENTER   32
        mov     x19, x0
        mov     x20, x1
        CLS     x0, NSMutableArray
        MSG     "array"
        mov     x21, x0
        ldr     x9, [x19, #X_HOLD]
        cbnz    x9, 9f
        ZBUF    0
        mov     x0, x20
        MSG     "length"
        CSTR    x2, "."
        cbz     x0, 1f
        mov     x0, x20
        MSG     "UTF8String"
        mov     x2, x0
1:      mov     x0, x19
        ADDR    x1, Lex_ls
        mov     x3, #0
        mov     x4, sp
        mov     x5, #0
        mov     x6, #0
        bl      _ex_sh
        cbnz    x0, 8f
        ldp     x22, x23, [sp]                  // NUL-separated entries
        add     x23, x22, x23
2:      cmp     x22, x23
        b.hs    8f
        mov     x0, x22
        mov     w1, #0
        sub     x2, x23, x22
        bl      _memchr
        cbnz    x0, 3f
        mov     x0, x23
3:      mov     x24, x0
        sub     x1, x24, x22
        cmp     x1, #2
        b.lo    4f
        mov     x0, x22
        bl      _nsstr_bytes
        mov     x2, x0
        mov     x0, x21
        MSG     "addObject:"
4:      add     x22, x24, #1
        b       2b
8:      mov     x0, sp
        bl      _buf_free
9:      mov     x0, x21
        LEAVE

// i64 ex_sh(fields, const char *script, const char *arg1, const char *arg2 or 0,
//           buf *out, u64 flags, const char *input)
// sh -c SCRIPT sh ARG1 [ARG2] in the folder (on its host, for a remote one)
        .p2align 2
_ex_sh:
        ENTER   64                              // argv at [sp]
        mov     x19, x0
        mov     x23, x1
        mov     x24, x2
        mov     x25, x3
        mov     x20, x4
        mov     x21, x5
        mov     x22, x6
        CSTR    x9, "sh"
        str     x9, [sp]
        CSTR    x9, "-c"
        str     x9, [sp, #8]
        str     x23, [sp, #16]                  // the script
        CSTR    x9, "sh"
        str     x9, [sp, #24]                   // $0
        str     x24, [sp, #32]                  // $1
        str     x25, [sp, #40]                  // $2 (0: the end)
        str     xzr, [sp, #48]
        ldr     x0, [x19, #X_ROOT]
        MSG     "UTF8String"
        mov     x1, sp
        mov     x2, x20
        mov     x3, x21
        mov     x4, x22
        bl      _git_run_in
        LEAVE

// ex_hold(explorer, u64 hold)      (remote) its host can't be reached (1), or
// can again (0): then the file waiting to be opened, and the tree
        .globl  _ex_hold
        .p2align 2
_ex_hold:
        ENTER
        cbz     x0, 9f
        mov     x20, x1
        bl      _object_getIndexedIvars
        mov     x19, x0
        str     x20, [x19, #X_HOLD]
        cbnz    x20, 9f
        ldr     x21, [x19, #X_PENDING]
        cbz     x21, 1f
        str     xzr, [x19, #X_PENDING]
        mov     x0, x19
        mov     x1, x21
        bl      _ex_load
        mov     x0, x19
        ldr     x1, [x19, #X_FILE]
        bl      _ex_reveal
        mov     x0, x21
        bl      _objc_release
1:      ldr     x9, [x19, #X_SHOWN]
        cbz     x9, 9f
        ldr     x9, [x19, #X_STALE]
        cbz     x9, 9f
        mov     x0, x19
        bl      _ex_reload
9:      LEAVE

// NSData *ex_read(fields, NSString *path)      a file's bytes (a remote one:
// up to 4 MB + 1, from its host), or nil
        .p2align 2
_ex_read:
        ENTER   32
        mov     x19, x0
        mov     x20, x1
        ldr     x9, [x19, #X_REMOTE]
        cbnz    x9, 1f
        ldr     x0, [x19, #X_ROOT]
        mov     x2, x20
        MSG     "stringByAppendingPathComponent:"
        mov     x2, x0
        CLS     x0, NSData
        MSG     "dataWithContentsOfFile:"
        LEAVE
1:      mov     x0, #0
        ldr     x9, [x19, #X_HOLD]
        cbnz    x9, 9f
        ZBUF    0
        mov     x0, x20
        MSG     "UTF8String"
        mov     x2, x0
        mov     x0, x19
        ADDR    x1, Lex_cat
        mov     x3, #0
        mov     x4, sp
        mov     x5, #0
        mov     x6, #0
        bl      _ex_sh
        mov     x21, #0
        cbnz    x0, 2f
        CLS     x0, NSData
        ldp     x2, x3, [sp]
        MSG     "dataWithBytes:length:"
        mov     x21, x0
2:      mov     x0, sp
        bl      _buf_free
        mov     x0, x21
9:      LEAVE

// u64 ex_write(fields, NSString *path, NSData *data)      1 if written (in
// place: links and permissions stay; a remote one only once it all arrived)
        .p2align 2
_ex_write:
        ENTER   32
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        ldr     x9, [x19, #X_REMOTE]
        cbnz    x9, 1f
        ldr     x0, [x19, #X_ROOT]
        mov     x2, x20
        MSG     "stringByAppendingPathComponent:"
        mov     x2, x0
        mov     x0, x21
        mov     x3, #0
        mov     x4, #0
        MSG     "writeToFile:options:error:"
        and     x0, x0, #1
        LEAVE
1:      mov     x0, #0
        ldr     x9, [x19, #X_HOLD]
        cbnz    x9, 9f
        bl      _NSTemporaryDirectory           // the bytes, for ssh's input
        NSSTR   x2, "plumb-save"
        MSG     "stringByAppendingPathComponent:"
        mov     x22, x0
        mov     x0, x21
        mov     x2, x22
        mov     x3, #0
        MSG     "writeToFile:atomically:"
        tst     w0, #0xff
        mov     x0, #0
        b.eq    9f
        ZBUF    0
        mov     x0, x22
        MSG     "fileSystemRepresentation"
        mov     x23, x0
        mov     x0, x20
        MSG     "UTF8String"
        mov     x2, x0
        mov     x0, x19
        ADDR    x1, Lex_save
        mov     x3, #0
        mov     x4, sp
        mov     x5, #2                          // input: the file
        mov     x6, x23
        bl      _ex_sh
        mov     x24, x0
        mov     x0, sp
        bl      _buf_free
        CLS     x0, NSFileManager
        MSG     "defaultManager"
        mov     x2, x22
        mov     x3, #0
        MSG     "removeItemAtPath:error:"
        cmp     x24, #0
        cset    x0, eq
9:      LEAVE

// ex_reload(fields)     read the folders again (keeps expansion, selection)
        .p2align 2
_ex_reload:
        ENTER
        mov     x19, x0
        ldr     x9, [x19, #X_HOLD]              // (its host can't be reached: later)
        cbz     x9, 0f
        mov     x9, #1
        str     x9, [x19, #X_STALE]
        LEAVE
0:      str     xzr, [x19, #X_STALE]
        mov     x9, #1
        str     x9, [x19, #X_BUSY]
        ldr     x0, [x19, #X_OUTLINE]           // what's selected now
        MSG     "selectedRow"
        mov     x20, #0
        tbnz    x0, #63, 1f
        mov     x2, x0
        ldr     x0, [x19, #X_OUTLINE]
        MSG     "itemAtRow:"
        mov     x20, x0
1:      mov     x0, x19
        bl      _ex_load_ignored
        ldr     x0, [x19, #X_KIDS]
        MSG     "removeAllObjects"
        ldr     x0, [x19, #X_OUTLINE]
        MSG     "reloadData"
        mov     x21, #-1                        // select it again (if it's still there)
        cbz     x20, 2f
        ldr     x0, [x19, #X_OUTLINE]
        mov     x2, x20
        MSG     "rowForItem:"
        mov     x21, x0
2:      tbnz    x21, #63, 3f
        CLS     x0, NSIndexSet
        mov     x2, x21
        MSG     "indexSetWithIndex:"
        mov     x2, x0
        ldr     x0, [x19, #X_OUTLINE]
        mov     x3, #0
        MSG     "selectRowIndexes:byExtendingSelection:"
        b       4f
3:      ldr     x0, [x19, #X_OUTLINE]
        mov     x2, #0
        MSG     "deselectAll:"
4:      str     xzr, [x19, #X_BUSY]
        mov     x0, x19
        bl      _ex_check_disk
        LEAVE

// ex_load_ignored(fields)     what git ignores (folders as a whole)
        .p2align 2
_ex_load_ignored:
        ENTER   32
        mov     x19, x0
        ldr     x0, [x19, #X_IGNORED]
        MSG     "removeAllObjects"
        ldr     x9, [x19, #X_REPO]
        cbz     x9, 9f
        ZBUF    0
        ldr     x0, [x19, #X_ROOT]
        MSG     "fileSystemRepresentation"
        mov     x1, sp
        bl      _git_ignored
        cbnz    x0, 8f
        ldp     x20, x21, [sp]
        add     x21, x20, x21                   // end
1:      cmp     x20, x21
        b.hs    8f
        mov     x0, x20
        mov     w1, #0
        sub     x2, x21, x20
        bl      _memchr
        cbnz    x0, 2f
        mov     x0, x21
2:      mov     x22, x0                         // the entry's end
        sub     x1, x22, x20
        cbz     x1, 3f
        sub     x9, x22, #1                     // "dir/": without the slash
        ldrb    w10, [x9]
        cmp     w10, #'/'
        b.ne    21f
        sub     x1, x1, #1
21:     cbz     x1, 3f
        mov     x0, x20
        bl      _nsstr_bytes
        mov     x2, x0
        ldr     x0, [x19, #X_IGNORED]
        MSG     "addObject:"
3:      add     x20, x22, #1
        b       1b
8:      mov     x0, sp
        bl      _buf_free
9:      LEAVE

// - outlineView:numberOfChildrenOfItem:
        .p2align 2
_m_ex_count:
        ENTER
        mov     x19, x3
        bl      _object_getIndexedIvars
        mov     x1, x19
        bl      _ex_kids
        MSG     "count"
        LEAVE

// - outlineView:child:ofItem:
        .p2align 2
_m_ex_child:
        ENTER
        mov     x19, x3
        mov     x20, x4
        bl      _object_getIndexedIvars
        mov     x1, x20
        bl      _ex_kids
        mov     x2, x19
        MSG     "objectAtIndex:"
        LEAVE

// - outlineView:isItemExpandable:
        .p2align 2
_m_ex_expandable:
        ENTER
        mov     x19, x3
        bl      _object_getIndexedIvars
        mov     x1, x19
        bl      _ex_is_dir
        LEAVE

// - outlineView:objectValueForTableColumn:byItem:
// The name (dim if ignored, else colored by status), or a file's status letter.
        .p2align 2
_m_ex_value:
        ENTER   16
        mov     x20, x3                         // column
        mov     x21, x4                         // item
        bl      _object_getIndexedIvars
        mov     x19, x0
        mov     x0, #0
        cbz     x21, 9f
        ldr     x0, [x19, #X_STATUS]
        mov     x2, x21
        MSG     "objectForKey:"
        mov     x22, #0
        cbz     x0, 1f
        MSG     "unsignedIntValue"
        mov     x22, x0                         // status letter (0: unchanged)
1:      mov     x0, x22
        bl      _ex_code_index
        mov     x25, x0
        ldr     x9, [x19, #X_COLST]
        cmp     x20, x9
        b.ne    3f
        mov     x0, #0                          // the status column: files only
        tbnz    x25, #63, 9f
        mov     x0, x19
        mov     x1, x21
        bl      _ex_is_dir
        mov     x9, x0
        mov     x0, #0
        cbnz    x9, 9f
        strb    w22, [sp]
        mov     x0, sp
        mov     x1, #1
        bl      _nsstr_bytes
        mov     x23, x0
        ADDR    x9, g_ex_attr_letter
        ldr     x24, [x9, x25, lsl #3]
        b       8f
3:      LOAD    x24, g_ex_attr_name             // the name
        tbnz    x25, #63, 4f
        ADDR    x9, g_ex_attr_code
        ldr     x24, [x9, x25, lsl #3]
4:      ldr     x0, [x19, #X_IGNORED]
        mov     x2, x21
        MSG     "containsObject:"
        tst     w0, #0xff
        b.eq    5f
        LOAD    x24, g_ex_attr_dim
5:      mov     x0, x21
        MSG     "lastPathComponent"
        mov     x23, x0
8:      CLS     x0, NSAttributedString
        MSG     "alloc"
        mov     x2, x23
        mov     x3, x24
        MSG     "initWithString:attributes:"
        MSG     "autorelease"
9:      LEAVE

// - outlineViewSelectionDidChange:      a file was selected: open it
        .p2align 2
_m_ex_sel_changed:
        ENTER
        mov     x19, x0
        bl      _object_getIndexedIvars
        mov     x20, x0
        ldr     x9, [x20, #X_BUSY]
        cbnz    x9, 9f
        ldr     x0, [x20, #X_OUTLINE]
        MSG     "selectedRow"
        tbnz    x0, #63, 9f
        mov     x2, x0
        ldr     x0, [x20, #X_OUTLINE]
        MSG     "itemAtRow:"
        mov     x21, x0
        cbz     x21, 9f
        mov     x0, x20
        mov     x1, x21
        bl      _ex_is_dir
        cbnz    x0, 9f
        ldr     x0, [x20, #X_FILE]              // already open
        cbz     x0, 1f
        mov     x2, x21
        MSG     "isEqualToString:"
        tst     w0, #0xff
        b.ne    9f
1:      mov     x0, x19                         // unsaved edits first
        bl      _ex_confirm
        cbnz    x0, 2f
        mov     x0, x20                         // cancelled: back to the open file
        bl      _ex_select_file
        b       9f
2:      mov     x0, x20
        mov     x1, x21
        bl      _ex_load
9:      LEAVE

// ex_select_file(fields)     select the open file's row (or nothing)
        .p2align 2
_ex_select_file:
        ENTER
        mov     x19, x0
        mov     x9, #1
        str     x9, [x19, #X_BUSY]
        mov     x20, #-1
        ldr     x1, [x19, #X_FILE]
        cbz     x1, 1f
        mov     x0, x19
        bl      _ex_item
        mov     x2, x0
        ldr     x0, [x19, #X_OUTLINE]
        MSG     "rowForItem:"
        mov     x20, x0
1:      tbnz    x20, #63, 2f
        CLS     x0, NSIndexSet
        mov     x2, x20
        MSG     "indexSetWithIndex:"
        mov     x2, x0
        ldr     x0, [x19, #X_OUTLINE]
        mov     x3, #0
        MSG     "selectRowIndexes:byExtendingSelection:"
        b       3f
2:      ldr     x0, [x19, #X_OUTLINE]
        mov     x2, #0
        MSG     "deselectAll:"
3:      str     xzr, [x19, #X_BUSY]
        LEAVE

// - exClick:      a click on a folder opens or closes it (files open on selection)
        .p2align 2
_m_ex_click:
        ENTER   32
        bl      _object_getIndexedIvars
        mov     x19, x0
        ldr     x0, [x19, #X_OUTLINE]
        MSG     "clickedRow"
        mov     x20, x0
        tbnz    x20, #63, 9f
        ldr     x0, [x19, #X_OUTLINE]
        mov     x2, x20
        MSG     "itemAtRow:"
        mov     x21, x0
        mov     x0, x19
        mov     x1, x21
        bl      _ex_is_dir
        cbz     x0, 9f
        ldr     x0, [x19, #X_OUTLINE]           // a click on the triangle toggles
        mov     x2, x20                         // it by itself
        MSG     "frameOfOutlineCellAtRow:"
        stp     d0, d1, [sp]
        stp     d2, d3, [sp, #16]
        CLS     x0, NSApplication
        MSG     "sharedApplication"
        MSG     "currentEvent"
        MSG     "locationInWindow"
        ldr     x0, [x19, #X_OUTLINE]
        mov     x2, #0
        MSG     "convertPoint:fromView:"
        ldp     d2, d3, [sp]
        ldp     d4, d5, [sp, #16]
        fcmp    d0, d2
        b.lt    1f
        fcmp    d1, d3
        b.lt    1f
        fadd    d4, d2, d4
        fcmp    d0, d4
        b.ge    1f
        fadd    d5, d3, d5
        fcmp    d1, d5
        b.lt    9f
1:      ldr     x0, [x19, #X_OUTLINE]
        mov     x2, x21
        MSG     "isItemExpanded:"
        tst     w0, #0xff
        ldr     x0, [x19, #X_OUTLINE]
        mov     x2, x21
        b.ne    2f
        MSG     "expandItem:"
        b       9f
2:      MSG     "collapseItem:"
9:      LEAVE

// id ex_target(fields, id sender)     the item a command is for: the row that
// was right-clicked (menu), or the selected one (header buttons); nil = top
        .p2align 2
_ex_target:
        ENTER
        mov     x19, x0
        mov     x20, x1
        cbz     x20, 1f
        mov     x0, x20
        CLS     x2, NSMenuItem
        MSG     "isKindOfClass:"
        tst     w0, #0xff
        b.eq    1f
        ldr     x0, [x19, #X_OUTLINE]
        MSG     "clickedRow"
        b       2f
1:      ldr     x0, [x19, #X_OUTLINE]
        MSG     "selectedRow"
2:      mov     x2, x0
        mov     x0, #0
        tbnz    x2, #63, 9f
        ldr     x0, [x19, #X_OUTLINE]
        MSG     "itemAtRow:"
9:      LEAVE

// ex_reveal(fields, NSString *path)     open its folders, select it, scroll to it
        .p2align 2
_ex_reveal:
        ENTER
        mov     x19, x0
        mov     x20, x1
        cbz     x20, 9f
        ldr     x9, [x19, #X_STALE]
        cbz     x9, 1f
        mov     x0, x19
        bl      _ex_reload
1:      CLS     x0, NSMutableArray
        MSG     "array"
        mov     x21, x0                         // its folders, top first
        mov     x22, x20
2:      mov     x0, x22
        MSG     "stringByDeletingLastPathComponent"
        mov     x22, x0
        MSG     "length"
        cbz     x0, 3f
        mov     x0, x21
        mov     x2, x22
        mov     x3, #0
        MSG     "insertObject:atIndex:"
        b       2b
3:      mov     x0, x21
        MSG     "count"
        mov     x23, x0
        mov     x24, #0
4:      cmp     x24, x23
        b.hs    5f
        mov     x0, x21
        mov     x2, x24
        MSG     "objectAtIndex:"
        mov     x1, x0
        mov     x0, x19
        bl      _ex_item
        mov     x2, x0
        ldr     x0, [x19, #X_OUTLINE]
        MSG     "expandItem:"
        add     x24, x24, #1
        b       4b
5:      mov     x0, x19
        mov     x1, x20
        bl      _ex_item
        mov     x2, x0
        ldr     x0, [x19, #X_OUTLINE]
        MSG     "rowForItem:"
        mov     x21, x0
        tbnz    x21, #63, 9f
        CLS     x0, NSIndexSet
        mov     x2, x21
        MSG     "indexSetWithIndex:"
        mov     x2, x0
        ldr     x0, [x19, #X_OUTLINE]
        mov     x3, #0
        MSG     "selectRowIndexes:byExtendingSelection:"
        ldr     x0, [x19, #X_OUTLINE]
        mov     x2, x21
        MSG     "scrollRowToVisible:"
9:      LEAVE

// u64 ex_inside(NSString *path, NSString *item)     path is item or inside it
        .p2align 2
_ex_inside:
        ENTER
        mov     x19, x0
        mov     x20, x1
        mov     x0, #0
        cbz     x19, 9f
        cbz     x20, 9f
        mov     x0, x19
        mov     x2, x20
        MSG     "isEqualToString:"
        tst     w0, #0xff
        mov     x0, #1
        b.ne    9f
        mov     x0, x20
        NSSTR   x2, "/"
        MSG     "stringByAppendingString:"
        mov     x2, x0
        mov     x0, x19
        MSG     "hasPrefix:"
        and     x0, x0, #1
9:      LEAVE

// - exNewFile: / exNewFolder:     header buttons, right-click menu
        .p2align 2
_m_ex_new_file:
        mov     x1, x2
        mov     x2, #0
        b       _ex_create
        .p2align 2
_m_ex_new_folder:
        mov     x1, x2
        mov     x2, #1
        b       _ex_create

// ex_create(explorer, id sender, u64 folder)     ask for a name, create it in
// the selected (or right-clicked) folder; a new file opens in the editor
        .p2align 2
_ex_create:
        ENTER   48                              // [sp] the name   [sp + 16] output
        mov     x21, x1
        mov     x22, x2
        bl      _object_getIndexedIvars
        mov     x20, x0
        mov     x1, x21
        bl      _ex_target
        mov     x23, x0
        NSSTR   x24, ""                         // the folder it goes in
        cbz     x23, 1f
        mov     x24, x23
        mov     x0, x20
        mov     x1, x23
        bl      _ex_is_dir
        cbnz    x0, 1f
        mov     x0, x23
        MSG     "stringByDeletingLastPathComponent"
        mov     x24, x0
1:      mov     x0, x24
        MSG     "length"
        mov     x9, x0
        mov     x0, x24
        cbnz    x9, 2f
        ldr     x0, [x20, #X_ROOT]
        MSG     "lastPathComponent"
2:      mov     x25, x0
        USTR    "In "
        mov     x2, x25
        MSG     "stringByAppendingString:"
        mov     x1, x0
        NSSTR   x0, "New File"
        cbz     x22, 3f
        NSSTR   x0, "New Folder"
3:      NSSTR   x2, ""
        NSSTR   x3, "Create"
        NSSTR   x4, "Cancel"
        mov     x5, #0
        mov     x6, sp
        bl      _prompt_text
        cbnz    x0, 9f
        ldr     x25, [sp]                       // the name
        mov     x0, x25
        MSG     "length"
        cbz     x0, 9f
        mov     x0, x24
        mov     x2, x25
        MSG     "stringByAppendingPathComponent:"
        mov     x26, x0                         // its path
        ldr     x0, [x20, #X_ROOT]
        mov     x2, x26
        MSG     "stringByAppendingPathComponent:"
        mov     x27, x0                         // absolute
        ldr     x9, [x20, #X_REMOTE]            // remote: Lex_new does it there
        cbz     x9, 3f
        stp     xzr, xzr, [sp, #16]
        str     xzr, [sp, #32]
        mov     x0, x26
        MSG     "UTF8String"
        mov     x2, x0
        CSTR    x3, "f"
        cbz     x22, 31f
        CSTR    x3, "d"
31:     mov     x0, x20
        ADDR    x1, Lex_new
        add     x4, sp, #16
        mov     x5, #1
        mov     x6, #0
        bl      _ex_sh
        mov     x21, x0
        add     x0, sp, #16
        bl      _buf_free
        cbz     x21, 7f
        cmp     x21, #17
        b.eq    32f
        USTR    "Couldn't create it."
        mov     x1, x26
        bl      _show_alert
        b       9f
3:      CLS     x0, NSFileManager
        MSG     "defaultManager"
        mov     x28, x0
        mov     x2, x27
        MSG     "fileExistsAtPath:"
        tst     w0, #0xff
        b.eq    4f
32:     USTR    "That name is already taken."
        mov     x1, x26
        bl      _show_alert
        b       9f
4:      cbz     x22, 5f
        mov     x0, x28                         // a folder
        mov     x2, x27
        mov     x3, #1
        mov     x4, #0
        mov     x5, #0
        MSG     "createDirectoryAtPath:withIntermediateDirectories:attributes:error:"
        b       6f
5:      mov     x0, x27                         // a file (and folders on its way)
        MSG     "stringByDeletingLastPathComponent"
        mov     x2, x0
        mov     x0, x28
        mov     x3, #1
        mov     x4, #0
        mov     x5, #0
        MSG     "createDirectoryAtPath:withIntermediateDirectories:attributes:error:"
        CLS     x0, NSData
        MSG     "data"
        mov     x3, x0
        mov     x0, x28
        mov     x2, x27
        mov     x4, #0
        MSG     "createFileAtPath:contents:attributes:"
6:      tst     w0, #0xff
        b.ne    7f
        USTR    "Couldn't create it."
        mov     x1, x27
        bl      _show_alert
        b       9f
7:      mov     x0, x20
        bl      _ex_reload
        mov     x0, x20                         // selecting a file opens it
        mov     x1, x26
        bl      _ex_reveal
        cbnz    x22, 9f
        ldr     x9, [x20, #X_TEXT]
        cbz     x9, 9f
        ldr     x0, [x20, #X_FILE]
        mov     x2, x26
        MSG     "isEqualToString:"
        tst     w0, #0xff
        b.eq    9f
        ldr     x19, [x20, #X_TV]
        mov     x0, x19
        MSG     "window"
        mov     x2, x19
        MSG     "makeFirstResponder:"
9:      LEAVE

// - exRename:      right-click menu
        .p2align 2
_m_ex_rename:
        ENTER   48                              // [sp] the name   [sp + 16] output
        mov     x21, x2
        bl      _object_getIndexedIvars
        mov     x20, x0
        mov     x1, x21
        bl      _ex_target
        mov     x22, x0
        cbnz    x22, 1f
        bl      _NSBeep
        b       9f
1:      mov     x0, x22
        MSG     "lastPathComponent"
        mov     x23, x0
        NSSTR   x0, "Rename"
        mov     x1, #0
        mov     x2, x23
        NSSTR   x3, "Rename"
        NSSTR   x4, "Cancel"
        mov     x5, #0
        mov     x6, sp
        bl      _prompt_text
        cbnz    x0, 9f
        ldr     x24, [sp]                       // the new name
        mov     x0, x24
        MSG     "length"
        cbz     x0, 9f
        mov     x0, x24
        mov     x2, x23
        MSG     "isEqualToString:"
        tst     w0, #0xff
        b.ne    9f
        mov     x0, x22
        MSG     "stringByDeletingLastPathComponent"
        mov     x2, x24
        MSG     "stringByAppendingPathComponent:"
        mov     x25, x0                         // its new path
        ldr     x0, [x20, #X_ROOT]
        mov     x2, x22
        MSG     "stringByAppendingPathComponent:"
        mov     x26, x0
        ldr     x0, [x20, #X_ROOT]
        mov     x2, x25
        MSG     "stringByAppendingPathComponent:"
        mov     x27, x0
        ldr     x9, [x20, #X_REMOTE]            // remote: Lex_mv does it there
        cbz     x9, Lrn_local
        stp     xzr, xzr, [sp, #16]
        str     xzr, [sp, #32]
        mov     x0, x22
        MSG     "UTF8String"
        mov     x28, x0
        mov     x0, x25
        MSG     "UTF8String"
        mov     x3, x0
        mov     x2, x28
        mov     x0, x20
        ADDR    x1, Lex_mv
        add     x4, sp, #16
        mov     x5, #1
        mov     x6, #0
        bl      _ex_sh
        mov     x24, x0
        add     x0, sp, #16
        bl      _buf_free
        cbz     x24, 3f
        cmp     x24, #17
        b.eq    Lrn_taken
        USTR    "Couldn't rename it."
        mov     x1, x26
        bl      _show_alert
        b       9f
Lrn_local:
        CLS     x0, NSFileManager
        MSG     "defaultManager"
        mov     x28, x0
        mov     x0, x24                         // only the case changes: that's fine
        mov     x2, x23
        MSG     "caseInsensitiveCompare:"
        cbz     x0, 2f
        mov     x0, x28
        mov     x2, x27
        MSG     "fileExistsAtPath:"
        tst     w0, #0xff
        b.eq    2f
Lrn_taken:
        USTR    "That name is already taken."
        mov     x1, x25
        bl      _show_alert
        b       9f
2:      mov     x0, x28
        mov     x2, x26
        mov     x3, x27
        mov     x4, #0
        MSG     "moveItemAtPath:toPath:error:"
        tst     w0, #0xff
        b.ne    3f
        USTR    "Couldn't rename it."
        mov     x1, x26
        bl      _show_alert
        b       9f
3:      ldr     x21, [x20, #X_FILE]             // the open file moved with it?
        mov     x0, x21
        mov     x1, x22
        bl      _ex_inside
        cbz     x0, 4f
        mov     x0, x21
        MSG     "length"
        mov     x9, x0
        mov     x0, x22
        MSG     "length"
        mov     x2, x0
        mov     x0, x21
        MSG     "substringFromIndex:"
        mov     x2, x0
        mov     x0, x25
        MSG     "stringByAppendingString:"
        MSG     "retain"
        str     x0, [x20, #X_FILE]
        mov     x0, x21
        bl      _objc_release
        mov     x0, x20
        bl      _ex_title
4:      mov     x0, x20
        bl      _ex_reload
        mov     x0, x20
        mov     x1, x25
        bl      _ex_reveal
9:      LEAVE

// - exTrash:      right-click menu (asks first)
        .p2align 2
_m_ex_trash:
        ENTER   32                              // [sp] output (remote)
        mov     x21, x2
        bl      _object_getIndexedIvars
        mov     x20, x0
        mov     x1, x21
        bl      _ex_target
        mov     x22, x0
        cbnz    x22, 1f
        bl      _NSBeep
        b       9f
1:      CLS     x0, NSAlert
        MSG     "new"
        mov     x23, x0
        ldr     x25, [x20, #X_REMOTE]
        USTR    "Move “"
        cbz     x25, 11f
        USTR    "Delete “"
11:     mov     x24, x0
        mov     x0, x22
        MSG     "lastPathComponent"
        mov     x2, x0
        mov     x0, x24
        MSG     "stringByAppendingString:"
        mov     x24, x0
        USTR    "” to the Trash?"
        cbz     x25, 12f
        USTR    "”?"
12:     mov     x2, x0
        mov     x0, x24
        MSG     "stringByAppendingString:"
        mov     x2, x0
        mov     x0, x23
        MSG     "setMessageText:"
        mov     x0, x23
        NSSTR   x2, "You can put it back from the Trash in Finder."
        cbz     x25, 13f
        NSSTR   x2, "It's on the server, which has no Trash: it's deleted for good."
13:     MSG     "setInformativeText:"
        mov     x0, x23
        NSSTR   x2, "Move to Trash"
        cbz     x25, 14f
        NSSTR   x2, "Delete"
14:     MSG     "addButtonWithTitle:"
        mov     x0, x23
        NSSTR   x2, "Cancel"
        MSG     "addButtonWithTitle:"
        mov     x0, x23
        MSG     "runModal"
        mov     x24, x0
        MSGTO   x23, "release"
        cmp     x24, #1000
        b.ne    9f
        cbz     x25, 15f                        // remote: Lex_rm
        stp     xzr, xzr, [sp]
        str     xzr, [sp, #16]
        mov     x0, x22
        MSG     "UTF8String"
        mov     x2, x0
        mov     x0, x20
        ADDR    x1, Lex_rm
        mov     x3, #0
        mov     x4, sp
        mov     x5, #1
        mov     x6, #0
        bl      _ex_sh
        mov     x24, x0
        mov     x0, sp
        bl      _buf_free
        cbz     x24, 2f
        USTR    "Couldn't delete it."
        mov     x1, x22
        bl      _show_alert
        b       9f
15:     ldr     x0, [x20, #X_ROOT]
        mov     x2, x22
        MSG     "stringByAppendingPathComponent:"
        mov     x2, x0
        CLS     x0, NSURL
        MSG     "fileURLWithPath:"
        mov     x23, x0
        CLS     x0, NSFileManager
        MSG     "defaultManager"
        mov     x2, x23
        mov     x3, #0
        mov     x4, #0
        MSG     "trashItemAtURL:resultingItemURL:error:"
        tst     w0, #0xff
        b.ne    2f
        USTR    "Couldn't move it to the Trash."
        mov     x1, x22
        bl      _show_alert
        b       9f
2:      ldr     x0, [x20, #X_FILE]              // the open file went with it
        mov     x1, x22
        bl      _ex_inside
        cbz     x0, 3f
        mov     x0, x20
        bl      _ex_idle
3:      mov     x0, x20
        bl      _ex_reload
9:      LEAVE

// - exReveal:      right-click menu: show it in Finder
        .p2align 2
_m_ex_reveal:
        ENTER
        mov     x21, x2
        bl      _object_getIndexedIvars
        mov     x20, x0
        mov     x1, x21
        bl      _ex_target
        mov     x22, x0
        ldr     x9, [x20, #X_REMOTE]            // (on a remote host: no Finder there)
        cbz     x9, 0f
        bl      _NSBeep
        LEAVE
0:      ldr     x0, [x20, #X_ROOT]
        cbz     x22, 1f
        mov     x2, x22
        MSG     "stringByAppendingPathComponent:"
1:      mov     x2, x0
        CLS     x0, NSWorkspace
        MSG     "sharedWorkspace"
        NSSTR   x3, ""
        MSG     "selectFile:inFileViewerRootedAtPath:"
        LEAVE

// - exRefresh:
        .p2align 2
_m_ex_refresh:
        ENTER
        bl      _object_getIndexedIvars
        bl      _ex_reload
        LEAVE

// - exCollapse:      every folder closed
        .p2align 2
_m_ex_collapse:
        ENTER
        bl      _object_getIndexedIvars
        ldr     x0, [x0, #X_OUTLINE]
        mov     x2, #0
        mov     x3, #1
        MSG     "collapseItem:collapseChildren:"
        LEAVE

        .p2align 2
_m_ex_yes:
        mov     x0, #1
        ret

// ==================================================================== the editor

// ex_idle(fields)      no file open: a note instead
        .p2align 2
_ex_idle:
        ENTER
        mov     x19, x0
        ldr     x0, [x19, #X_FILE]
        str     xzr, [x19, #X_FILE]
        bl      _objc_release
        USTR    "Select a file in the Explorer to edit it."
        mov     x1, x0
        mov     x0, x19
        bl      _ex_message
        mov     x0, x19
        bl      _ex_title
        LEAVE

// ex_message(fields, NSString *text)     the editor shows a note, not a file
        .p2align 2
_ex_message:
        ENTER
        mov     x19, x0
        mov     x20, x1
        str     xzr, [x19, #X_TEXT]
        str     xzr, [x19, #X_DIRTY]
        str     xzr, [x19, #X_LANG]
        add     x0, x19, #X_RAW
        bl      _buf_clear
        add     x0, x19, #X_LINES
        bl      _buf_clear
        ldr     x0, [x19, #X_TV]
        mov     x2, #0
        MSG     "setEditable:"
        ldr     x0, [x19, #X_SCROLL]
        mov     x2, #0
        MSG     "setRulersVisible:"
        mov     x0, x20
        bl      _make_message
        mov     x20, x0
        ldr     x0, [x19, #X_TV]
        MSG     "textStorage"
        mov     x2, x20
        MSG     "setAttributedString:"
        mov     x0, x19
        bl      _ex_highlight                   // (removes the colors)
        ldr     x0, [x19, #X_UNDO]
        MSG     "removeAllActions"
        mov     x0, x19                         // no Preview for a note
        mov     x1, #0
        bl      _ex_md_update
        LEAVE

// ex_md_update(fields, u64 keep_place)     the Preview button (Markdown files
// only), and the rendered page in the editor's place while it's on.
// keep_place: the same file again, so the page stays scrolled where it was.
        .p2align 2
_ex_md_update:
        ENTER
        mov     x19, x0
        mov     x22, x1
        mov     x20, #0                         // Markdown, as text?
        ldr     x9, [x19, #X_TEXT]
        cbz     x9, 1f
        ldr     x0, [x19, #X_FILE]
        MSG     "UTF8String"
        bl      _is_markdown
        mov     x20, x0
1:      eor     x2, x20, #1
        ldr     x0, [x19, #X_PBTN]
        MSG     "setHidden:"
        ldr     x2, [x19, #X_PREVIEW]
        ldr     x0, [x19, #X_PBTN]
        MSG     "setState:"
        ldr     x9, [x19, #X_PREVIEW]
        and     x21, x9, x20                    // 1: the page instead of the editor
        mov     x2, x21
        ldr     x0, [x19, #X_SCROLL]
        MSG     "setHidden:"
        eor     x2, x21, #1
        ldr     x0, [x19, #X_PSCROLL]
        MSG     "setHidden:"
        cbz     x21, 9f
        mov     x0, x19
        mov     x1, x22
        bl      _ex_md_render
9:      LEAVE

// ex_md_render(fields, u64 keep_place)     the editor's text (saved or not),
// rendered into the page
        .p2align 2
_ex_md_render:
        ENTER   32
        mov     x19, x0
        mov     x22, x1
        ldr     x0, [x19, #X_PSCROLL]
        MSG     "contentView"
        mov     x23, x0
        MSG     "bounds"
        stp     d0, d1, [sp]
        ldr     x0, [x19, #X_TV]
        MSG     "string"
        MSG     "UTF8String"
        cbz     x0, 9f
        mov     x20, x0
        bl      _strlen
        mov     x21, x0
        ldr     x0, [x19, #X_ROOT]              // relative links: from the file
        ldr     x2, [x19, #X_FILE]
        MSG     "stringByAppendingPathComponent:"
        mov     x2, x0
        mov     x0, x20
        mov     x1, x21
        bl      _md_attributed
        mov     x20, x0
        ldr     x0, [x19, #X_PTV]
        MSG     "textStorage"
        mov     x2, x20
        MSG     "setAttributedString:"
        cbz     x22, 1f
        ldp     d0, d1, [sp]                    // where it was
        mov     x0, x23
        MSG     "scrollToPoint:"
        ldr     x0, [x19, #X_PSCROLL]
        mov     x2, x23
        MSG     "reflectScrolledClipView:"
        b       9f
1:      ldr     x0, [x19, #X_PTV]               // a new file: from the top
        mov     x2, #0
        mov     x3, #0
        MSG     "scrollRangeToVisible:"
9:      LEAVE

// u64 ex_toggle_preview(explorer)     ⇧⌘V: Preview on / off; 0 if the open
// file isn't Markdown
        .globl  _ex_toggle_preview
        .p2align 2
_ex_toggle_preview:
        ENTER
        cbz     x0, 8f
        bl      _object_getIndexedIvars
        mov     x19, x0
        ldr     x0, [x19, #X_PBTN]
        MSG     "isHidden"
        tst     w0, #0xff
        b.ne    8f
        mov     x0, x19
        bl      _ex_preview_flip
        mov     x0, #1
        LEAVE
8:      mov     x0, #0
        LEAVE

// - exTogglePreview:      the Preview button
        .p2align 2
_m_ex_toggle_preview:
        ENTER
        bl      _object_getIndexedIvars
        bl      _ex_preview_flip
        LEAVE

// ex_preview_flip(fields)     Preview on <-> off; typing goes to what's shown
        .p2align 2
_ex_preview_flip:
        ENTER
        mov     x19, x0
        ldr     x9, [x19, #X_PREVIEW]
        eor     x9, x9, #1
        str     x9, [x19, #X_PREVIEW]
        mov     x0, x19
        mov     x1, #0
        bl      _ex_md_update
        ldr     x20, [x19, #X_TV]
        ldr     x9, [x19, #X_PREVIEW]
        cbz     x9, 1f
        ldr     x20, [x19, #X_PTV]
1:      mov     x0, x20
        MSG     "window"
        mov     x2, x20
        MSG     "makeFirstResponder:"
        LEAVE

// ex_appearance_all()     light / dark changed: the shown pages again (their
// colors are baked into the HTML)
        .globl  _ex_appearance_all
        .p2align 2
_ex_appearance_all:
        ENTER
        LOAD    x0, g_ex_all
        MSG     "count"
        mov     x20, x0
        mov     x21, #0
1:      cmp     x21, x20
        b.hs    9f
        LOAD    x0, g_ex_all
        mov     x2, x21
        MSG     "objectAtIndex:"
        add     x21, x21, #1
        bl      _object_getIndexedIvars
        mov     x19, x0
        ldr     x0, [x19, #X_PSCROLL]
        MSG     "isHidden"
        tst     w0, #0xff
        b.ne    1b
        mov     x0, x19
        mov     x1, #1
        bl      _ex_md_render
        b       1b
9:      LEAVE

// ex_title(fields)      the path above the editor; "●" = unsaved edits
        .p2align 2
_ex_title:
        ENTER
        mov     x19, x0
        ldr     x20, [x19, #X_FILE]
        NSSTR   x2, ""
        cbz     x20, 1f
        mov     x2, x20
        ldr     x9, [x19, #X_DIRTY]
        cbz     x9, 1f
        USTR    "   ●"
        mov     x2, x0
        mov     x0, x20
        MSG     "stringByAppendingString:"
        mov     x2, x0
1:      ldr     x0, [x19, #X_TITLE]
        MSG     "setStringValue:"
        LEAVE

// ex_load(fields, NSString *path)     the file into the editor (or a note
// if it's too big, binary or unreadable)
        .p2align 2
_ex_load:
        ENTER   16
        mov     x19, x0
        mov     x20, x1
        str     xzr, [sp]                       // 1: the same file again (read again
        ldr     x0, [x19, #X_FILE]              // after a change on disk)
        cbz     x0, 0f
        mov     x2, x20
        MSG     "isEqualToString:"
        and     x0, x0, #1
        str     x0, [sp]
0:      mov     x0, x20
        MSG     "retain"
        ldr     x9, [x19, #X_FILE]              // the open file now (even if it
        str     x0, [x19, #X_FILE]              // can't be shown)
        mov     x0, x9
        bl      _objc_release
        ldr     x20, [x19, #X_FILE]
        mov     x0, x19
        mov     x1, x20
        bl      _ex_read
        mov     x21, x0
        cbnz    x21, 1f
        USTR    "This file can't be read."
        b       Lld_note
1:      MSG     "length"
        mov     x22, x0
        lsr     x9, x22, #MAX_EDIT
        cbz     x9, 2f
        USTR    "This file is too large to edit here."
        b       Lld_note
2:      mov     x0, x21
        MSG     "bytes"
        mov     x23, x0
        mov     x2, x22                         // a NUL byte near the start: binary
        cmp     x2, #2048
        b.ls    21f
        mov     x2, #2048
21:     mov     x0, x23
        mov     w1, #0
        bl      _memchr
        cbz     x0, 3f
        USTR    "Binary file — it can't be edited here."
        b       Lld_note
3:      mov     x24, #4                         // UTF-8, else Latin-1
        CLS     x0, NSString
        MSG     "alloc"
        mov     x2, x21
        mov     x3, x24
        MSG     "initWithData:encoding:"
        mov     x25, x0
        cbnz    x25, 4f
        mov     x24, #5
        CLS     x0, NSString
        MSG     "alloc"
        mov     x2, x21
        mov     x3, x24
        MSG     "initWithData:encoding:"
        mov     x25, x0
        cbnz    x25, 4f
        USTR    "This file's text encoding isn't supported."
        b       Lld_note
4:      str     x24, [x19, #X_ENC]
        add     x0, x19, #X_RAW
        bl      _buf_clear
        add     x0, x19, #X_RAW
        mov     x1, x23
        mov     x2, x22
        bl      _buf_put
        mov     x0, x20                         // syntax colors by its name
        MSG     "UTF8String"
        mov     x26, x0
        bl      _strlen
        mov     x1, x0
        mov     x0, x26
        bl      _syn_lang_for_path
        str     x0, [x19, #X_LANG]
        CLS     x0, NSAttributedString
        MSG     "alloc"
        mov     x2, x25
        LOAD    x3, g_ex_text_attrs
        MSG     "initWithString:attributes:"
        mov     x26, x0
        MSGTO   x25, "release"
        mov     x9, #1
        str     x9, [x19, #X_TEXT]
        str     xzr, [x19, #X_DIRTY]
        ldr     x0, [x19, #X_TV]
        MSG     "textStorage"
        mov     x2, x26
        MSG     "setAttributedString:"
        MSGTO   x26, "release"
        ldr     x0, [x19, #X_TV]
        mov     x2, #1
        MSG     "setEditable:"
        ldr     x0, [x19, #X_TV]
        LOAD    x2, g_ex_text_attrs
        MSG     "setTypingAttributes:"
        ldr     x0, [x19, #X_TV]
        mov     x2, #0
        mov     x3, #0
        MSG     "setSelectedRange:"
        ldr     x0, [x19, #X_TV]
        mov     x2, #0
        mov     x3, #0
        MSG     "scrollRangeToVisible:"
        ldr     x0, [x19, #X_SCROLL]
        mov     x2, #1
        MSG     "setRulersVisible:"
        ldr     x0, [x19, #X_UNDO]
        MSG     "removeAllActions"
        mov     x0, x19
        bl      _ex_lines
        mov     x0, x19
        bl      _ex_highlight
        mov     x0, x19
        bl      _ex_title
        mov     x0, x19                         // Markdown: Preview, maybe rendered
        ldr     x1, [sp]
        bl      _ex_md_update
        LEAVE
Lld_note:
        mov     x1, x0
        mov     x0, x19
        bl      _ex_message
        mov     x0, x19
        bl      _ex_title
        LEAVE

// ex_lines(fields)      where each line starts (UTF-16 offsets), and a gutter
// wide enough for the last line's number
        .p2align 2
_ex_lines:
        ENTER   16
        mov     x19, x0
        add     x0, x19, #X_LINES
        bl      _buf_clear
        ldr     x0, [x19, #X_TV]
        MSG     "string"
        mov     x20, x0
        MSG     "length"
        mov     x21, x0
        lsl     x0, x21, #1
        add     x0, x0, #2
        bl      _malloc
        mov     x22, x0
        mov     x0, x20
        mov     x2, x22
        mov     x3, #0
        mov     x4, x21
        MSG     "getCharacters:range:"
        add     x0, x19, #X_LINES               // line 1 starts at 0
        mov     x1, #4
        bl      _buf_reserve
        str     wzr, [x0]
        mov     x9, #4
        str     x9, [x19, #(X_LINES + 8)]
        mov     x23, #0
1:      cmp     x23, x21
        b.hs    3f
        ldrh    w9, [x22, x23, lsl #1]
        add     x23, x23, #1
        cmp     w9, #10
        b.ne    1b
        add     x0, x19, #X_LINES
        mov     x1, #4
        bl      _buf_reserve
        str     w23, [x0]
        ldr     x9, [x19, #(X_LINES + 8)]
        add     x9, x9, #4
        str     x9, [x19, #(X_LINES + 8)]
        b       1b
3:      mov     x0, x22
        bl      _free
        ldr     x9, [x19, #(X_LINES + 8)]       // digits of the last number (3 at least)
        lsr     x9, x9, #2
        mov     x10, #3
        mov     x11, #1000
        mov     x12, #10
4:      cmp     x9, x11
        b.lo    5f
        add     x10, x10, #1
        mul     x11, x11, x12
        b       4b
5:      ucvtf   d0, x10
        ADDR    x9, _g_char_w
        ldr     d1, [x9]
        fmul    d0, d0, d1
        FLOAT   d1, 24
        fadd    d0, d0, d1
        frintp  d0, d0
        str     d0, [sp]
        ldr     x0, [x19, #X_RULER]
        MSG     "ruleThickness"
        ldr     d1, [sp]
        fcmp    d0, d1
        b.eq    6f
        fmov    d0, d1
        ldr     x0, [x19, #X_RULER]
        MSG     "setRuleThickness:"
6:      ldr     x0, [x19, #X_RULER]
        mov     x2, #1
        MSG     "setNeedsDisplay:"
        LEAVE

// ex_highlight(fields)      syntax colors for the whole text (temporary
// attributes of the layout manager)
        .p2align 2
_ex_highlight:
        ENTER   32
        mov     x19, x0
        ldr     x0, [x19, #X_TV]
        MSG     "layoutManager"
        mov     x20, x0
        ldr     x0, [x19, #X_TV]
        MSG     "textStorage"
        MSG     "length"
        mov     x21, x0
        mov     x0, x20
        EXTERN  x2, _NSForegroundColorAttributeName
        mov     x3, #0
        mov     x4, x21
        MSG     "removeTemporaryAttribute:forCharacterRange:"
        ldr     x22, [x19, #X_LANG]
        cbz     x22, 9f
        ldr     x9, [x19, #X_TEXT]
        cbz     x9, 9f
        lsr     x9, x21, #MAX_COLOR
        cbnz    x9, 9f
        ldr     x0, [x19, #X_TV]
        MSG     "string"
        MSG     "UTF8String"
        cbz     x0, 9f
        mov     x23, x0                         // the text, UTF-8
        bl      _strlen
        mov     x24, x0
        add     x0, x24, #1
        lsl     x0, x0, #2
        bl      _malloc
        mov     x25, x0                         // byte -> UTF-16 index
        mov     x0, x23
        mov     x1, x24
        mov     x2, x25
        bl      _u16_map
        ZBUF    0                               // spans
        str     xzr, [sp, #24]                  // tokenizer state
        mov     x26, #0                         // line start
1:      cmp     x26, x24
        b.hi    3f
        add     x0, x23, x26
        mov     w1, #10
        sub     x2, x24, x26
        bl      _memchr
        cbnz    x0, 2f
        add     x0, x23, x24
2:      sub     x27, x0, x23                    // line end (its '\n')
        mov     x3, x27
        cmp     x27, x26
        b.ls    21f
        sub     x9, x27, #1                     // without a '\r'
        ldrb    w10, [x23, x9]
        cmp     w10, #13
        csel    x3, x9, x3, eq
21:     mov     x0, x22
        mov     x1, x23
        mov     x2, x26
        add     x4, sp, #24
        mov     x5, sp
        bl      _syn_line
        add     x26, x27, #1
        b       1b
3:      ldp     x26, x27, [sp]                  // spans -> colors
        add     x27, x26, x27
        ADDR    x28, _g_colors
4:      cmp     x26, x27
        b.hs    5f
        ldp     w9, w10, [x26]
        ldr     w11, [x26, #8]
        add     x26, x26, #16
        cmp     w9, w10
        b.hs    4b
        cmp     w11, #SYN_NCLASSES
        b.hs    4b
        ldr     w9, [x25, x9, lsl #2]
        ldr     w10, [x25, x10, lsl #2]
        mov     x4, x9
        sub     x5, x10, x9
        ldr     x3, [x28, x11, lsl #3]
        EXTERN  x2, _NSForegroundColorAttributeName
        mov     x0, x20
        MSG     "addTemporaryAttribute:value:forCharacterRange:"
        b       4b
5:      mov     x0, sp
        bl      _buf_free
        mov     x0, x25
        bl      _free
9:      LEAVE

// ex_check_disk(fields)     the open file changed on disk and has no unsaved
// edits: read it again, keeping the cursor and the scroll position
        .p2align 2
_ex_check_disk:
        ENTER   32
        mov     x19, x0
        ldr     x9, [x19, #X_TEXT]
        cbz     x9, 9f
        ldr     x9, [x19, #X_DIRTY]
        cbnz    x9, 9f
        mov     x0, x19
        ldr     x1, [x19, #X_FILE]
        bl      _ex_read
        cbz     x0, 9f                          // gone: keep showing it
        mov     x20, x0
        MSG     "length"
        mov     x21, x0
        ldr     x9, [x19, #(X_RAW + 8)]
        cmp     x9, x21
        b.ne    1f
        cbz     x21, 9f
        mov     x0, x20
        MSG     "bytes"
        ldr     x1, [x19, #X_RAW]
        mov     x2, x21
        bl      _memcmp
        cbz     w0, 9f
1:      ldr     x0, [x19, #X_TV]
        MSG     "selectedRange"
        stp     x0, x1, [sp]
        ldr     x0, [x19, #X_SCROLL]
        MSG     "contentView"
        MSG     "bounds"
        stp     d0, d1, [sp, #16]
        mov     x0, x19
        ldr     x1, [x19, #X_FILE]
        bl      _ex_load
        ldr     x9, [x19, #X_TEXT]
        cbz     x9, 9f
        ldr     x0, [x19, #X_TV]
        MSG     "textStorage"
        MSG     "length"
        ldp     x2, x3, [sp]
        cmp     x2, x0
        csel    x2, x2, x0, ls
        sub     x9, x0, x2
        cmp     x3, x9
        csel    x3, x3, x9, ls
        ldr     x0, [x19, #X_TV]
        MSG     "setSelectedRange:"
        ldr     x0, [x19, #X_SCROLL]
        MSG     "contentView"
        mov     x20, x0
        ldp     d0, d1, [sp, #16]
        MSG     "scrollToPoint:"
        ldr     x0, [x19, #X_SCROLL]
        mov     x2, x20
        MSG     "reflectScrolledClipView:"
9:      LEAVE

// u64 ex_save(explorer)      write the open file; 1 if saved (or nothing to save)
        .globl  _ex_save
        .p2align 2
_ex_save:
        ENTER
        mov     x9, x0
        mov     x0, #1
        cbz     x9, 9f
        mov     x0, x9
        bl      _object_getIndexedIvars
        mov     x19, x0
        mov     x0, #1
        ldr     x9, [x19, #X_TEXT]
        cbz     x9, 9f
        ldr     x0, [x19, #X_TV]
        MSG     "string"
        mov     x20, x0
        ldr     x2, [x19, #X_ENC]
        MSG     "dataUsingEncoding:"
        cbnz    x0, 1f
        mov     x9, #4                          // not Latin-1 any more: UTF-8
        str     x9, [x19, #X_ENC]
        mov     x0, x20
        mov     x2, #4
        MSG     "dataUsingEncoding:"
1:      mov     x21, x0
        ldr     x0, [x19, #X_ROOT]
        ldr     x2, [x19, #X_FILE]
        MSG     "stringByAppendingPathComponent:"
        mov     x22, x0
        mov     x0, x19
        ldr     x1, [x19, #X_FILE]
        mov     x2, x21
        bl      _ex_write
        cbnz    x0, 2f
        ldr     x9, [x19, #X_HOLD]
        cbz     x9, 1f
        USTR    "Your edits are still here: save again when Plumb can reach the server (it keeps trying)."
        mov     x22, x0
        USTR    "Plumb can't reach the server right now, so the file isn't saved."
        mov     x1, x22
        bl      _show_alert
        mov     x0, #0
        b       9f
1:      USTR    "Couldn't save the file."
        mov     x1, x22
        bl      _show_alert
        mov     x0, #0
        b       9f
2:      add     x0, x19, #X_RAW
        bl      _buf_clear
        mov     x0, x21
        MSG     "bytes"
        mov     x22, x0
        mov     x0, x21
        MSG     "length"
        mov     x2, x0
        add     x0, x19, #X_RAW
        mov     x1, x22
        bl      _buf_put
        str     xzr, [x19, #X_DIRTY]
        mov     x0, x19
        bl      _ex_title
        mov     x0, #1
9:      LEAVE

// u64 ex_confirm(explorer)     unsaved edits? Save / Don't Save / Cancel.
// 0 = cancel (keep them), 1 = go ahead
        .globl  _ex_confirm
        .p2align 2
_ex_confirm:
        ENTER
        mov     x19, x0
        mov     x0, #1
        cbz     x19, 9f
        mov     x0, x19
        bl      _object_getIndexedIvars
        mov     x20, x0
        mov     x0, #1
        ldr     x9, [x20, #X_DIRTY]
        cbz     x9, 9f
        ldr     x9, [x20, #X_TEXT]
        cbz     x9, 9f
        CLS     x0, NSAlert
        MSG     "new"
        mov     x21, x0
        USTR    "Do you want to save the changes you made to “"
        mov     x22, x0
        ldr     x0, [x20, #X_FILE]
        MSG     "lastPathComponent"
        mov     x2, x0
        mov     x0, x22
        MSG     "stringByAppendingString:"
        mov     x22, x0
        USTR    "”?"
        mov     x2, x0
        mov     x0, x22
        MSG     "stringByAppendingString:"
        mov     x2, x0
        mov     x0, x21
        MSG     "setMessageText:"
        bl      _ex_alert_buttons
        mov     x22, x0
        MSGTO   x21, "release"
        cmp     x22, #1000
        b.ne    1f
        mov     x0, x19                         // Save
        bl      _ex_save
        b       9f
1:      mov     x0, #0
        cmp     x22, #1001
        b.ne    9f
        str     xzr, [x20, #X_DIRTY]            // Don't Save
        mov     x0, #1
9:      LEAVE

// i64 ex_alert_buttons()      (x21 = the alert) informative text, Save /
// Don't Save / Cancel, run it: the response
        .p2align 2
_ex_alert_buttons:
        ENTER
        mov     x0, x21
        NSSTR   x2, "Your changes will be lost if you don't save them."
        MSG     "setInformativeText:"
        mov     x0, x21
        NSSTR   x2, "Save"
        MSG     "addButtonWithTitle:"
        mov     x0, x21
        NSSTR   x2, "Don't Save"
        MSG     "addButtonWithTitle:"
        mov     x0, x21
        NSSTR   x2, "Cancel"
        MSG     "addButtonWithTitle:"
        mov     x0, x21
        MSG     "runModal"
        LEAVE

// u64 ex_confirm_all()      before quitting: unsaved edits in any tab?
        .globl  _ex_confirm_all
        .p2align 2
_ex_confirm_all:
        ENTER   32
        LOAD    x0, g_ex_all
        MSG     "count"
        mov     x20, x0
        mov     x21, #0                         // how many have unsaved edits
        mov     x22, #0                         // (one of them)
        mov     x23, #0
1:      cmp     x23, x20
        b.hs    2f
        LOAD    x0, g_ex_all
        mov     x2, x23
        MSG     "objectAtIndex:"
        add     x23, x23, #1
        mov     x24, x0
        bl      _ex_is_dirty
        cbz     x0, 1b
        add     x21, x21, #1
        mov     x22, x24
        b       1b
2:      mov     x0, #1
        cbz     x21, 9f
        cmp     x21, #1
        b.ne    3f
        mov     x0, x22
        bl      _ex_confirm
        b       9f
3:      ZBUF    0
        mov     x0, sp
        CSTR    x1, "You have unsaved changes in "
        bl      _buf_puts
        mov     x0, sp
        mov     x1, x21
        bl      _buf_put_dec
        mov     x0, sp
        CSTR    x1, " files. Do you want to save them?"
        bl      _buf_puts
        ldp     x0, x1, [sp]
        bl      _nsstr_bytes
        mov     x22, x0
        mov     x0, sp
        bl      _buf_free
        CLS     x0, NSAlert
        MSG     "new"
        mov     x21, x0
        mov     x2, x22
        MSG     "setMessageText:"
        bl      _ex_alert_buttons
        mov     x22, x0
        MSGTO   x21, "release"
        mov     x0, #0
        cmp     x22, #1002
        b.hs    9f                              // Cancel
        mov     x23, #0
4:      cmp     x23, x20
        b.hs    8f
        LOAD    x0, g_ex_all
        mov     x2, x23
        MSG     "objectAtIndex:"
        add     x23, x23, #1
        mov     x24, x0
        bl      _ex_is_dirty
        cbz     x0, 4b
        cmp     x22, #1000
        b.ne    5f
        mov     x0, x24                         // Save All (stop if one fails)
        bl      _ex_save
        cbnz    x0, 4b
        b       9f
5:      mov     x0, x24                         // Don't Save
        bl      _object_getIndexedIvars
        str     xzr, [x0, #X_DIRTY]
        b       4b
8:      mov     x0, #1
9:      LEAVE

// u64 ex_is_dirty(explorer)
        .p2align 2
_ex_is_dirty:
        ENTER
        bl      _object_getIndexedIvars
        ldr     x9, [x0, #X_DIRTY]
        ldr     x10, [x0, #X_TEXT]
        and     x0, x9, x10
        LEAVE

// - textDidChange:      the user typed: unsaved, new line numbers, and new
// colors once typing pauses
        .p2align 2
_m_ex_text_changed:
        ENTER
        mov     x19, x0
        bl      _object_getIndexedIvars
        mov     x20, x0
        ldr     x9, [x20, #X_TEXT]
        cbz     x9, 9f
        ldr     x9, [x20, #X_DIRTY]
        cbnz    x9, 1f
        mov     x9, #1
        str     x9, [x20, #X_DIRTY]
        mov     x0, x20
        bl      _ex_title
1:      mov     x0, x20
        bl      _ex_lines
        CLS     x0, NSObject
        mov     x2, x19
        SEL     x3, "exHighlight:"
        mov     x4, #0
        MSG     "cancelPreviousPerformRequestsWithTarget:selector:object:"
        ADDR    x9, Lcolor_delay
        ldr     d0, [x9]
        mov     x0, x19
        SEL     x2, "exHighlight:"
        mov     x3, #0
        MSG     "performSelector:withObject:afterDelay:"
9:      LEAVE

// - exHighlight:
        .p2align 2
_m_ex_highlight:
        ENTER
        bl      _object_getIndexedIvars
        bl      _ex_highlight
        LEAVE

// - textViewDidChangeSelection:      the current line's number is brighter
        .p2align 2
_m_ex_sel_moved:
        ENTER
        bl      _object_getIndexedIvars
        ldr     x0, [x0, #X_RULER]
        mov     x2, #1
        MSG     "setNeedsDisplay:"
        LEAVE

// - undoManagerForTextView:      its own (not the window's, which the commit
// message box uses)
        .p2align 2
_m_ex_undo:
        ENTER
        bl      _object_getIndexedIvars
        ldr     x0, [x0, #X_UNDO]
        LEAVE

// - (BOOL)textView:doCommandBySelector:     Return keeps the indentation
        .p2align 2
_m_ex_command:
        ENTER
        mov     x19, x2                         // the text view
        SEL     x9, "insertNewline:"
        cmp     x3, x9
        b.ne    Lcmd_no
        mov     x0, x19
        MSG     "string"
        mov     x20, x0
        mov     x0, x19
        MSG     "selectedRange"
        mov     x21, x0                         // where the new line goes
        mov     x0, x20
        mov     x2, x21
        mov     x3, #0
        MSG     "lineRangeForRange:"
        mov     x22, x0                         // its line's start
        mov     x23, x22
1:      cmp     x23, x21
        b.hs    2f
        mov     x0, x20
        mov     x2, x23
        MSG     "characterAtIndex:"
        and     w0, w0, #0xffff
        cmp     w0, #' '
        b.eq    11f
        cmp     w0, #9
        b.ne    2f
11:     add     x23, x23, #1
        b       1b
2:      mov     x0, x20
        mov     x2, x22
        sub     x3, x23, x22
        MSG     "substringWithRange:"
        MSG     "copy"
        mov     x24, x0                         // the indentation
        mov     x0, x19
        mov     x2, #0
        MSG     "insertNewline:"
        mov     x0, x24
        MSG     "length"
        cbz     x0, 3f
        mov     x0, x19
        mov     x2, x24
        mov     x3, #0x7fffffffffffffff         // NSNotFound: at the selection
        mov     x4, #0
        MSG     "insertText:replacementRange:"
3:      MSGTO   x24, "release"
        mov     x0, #1
        LEAVE
Lcmd_no:
        mov     x0, #0
        LEAVE

// ==================================================================== line numbers

// - drawRect: (PlumbRuler)      the numbers of the visible lines, right
// aligned, the cursor's line brighter
        .p2align 2
_m_ruler_draw:
        ENTER   112
        mov     x19, x0
        CLS     x0, NSColor
        MSG     "textBackgroundColor"
        MSG     "set"
        mov     x0, x19
        MSG     "bounds"
        bl      _NSRectFill
        mov     x0, x19
        MSG     "clientView"
        mov     x20, x0                         // the text view
        cbz     x20, 9f
        MSG     "delegate"
        cbz     x0, 9f
        bl      _object_getIndexedIvars
        mov     x21, x0                         // the explorer's fields
        ldr     x9, [x21, #X_TEXT]
        cbz     x9, 9f
        ldr     x9, [x21, #(X_LINES + 8)]
        lsr     x22, x9, #2                     // lines
        cbz     x22, 9f
        ldr     x23, [x21, #X_LINES]            // where they start
        mov     x0, x20
        MSG     "layoutManager"
        mov     x24, x0
        mov     x0, x20
        MSG     "visibleRect"
        stp     d0, d1, [sp]
        stp     d2, d3, [sp, #16]
        mov     x0, x20
        MSG     "textContainer"
        mov     x2, x0
        ldp     d0, d1, [sp]
        ldp     d2, d3, [sp, #16]
        mov     x0, x24
        MSG     "glyphRangeForBoundingRect:inTextContainer:"
        mov     x2, x0
        mov     x3, x1
        mov     x4, #0
        mov     x0, x24
        MSG     "characterRangeForGlyphRange:actualGlyphRange:"
        add     x25, x0, x1                     // the last visible character
        mov     x2, x0
        mov     x0, x23
        mov     x1, x22
        bl      _ex_line_of
        mov     x26, x0                         // the first visible line
        mov     x0, x20
        MSG     "selectedRange"
        mov     x2, x0
        mov     x0, x23
        mov     x1, x22
        bl      _ex_line_of
        str     x0, [sp, #32]                   // the cursor's line
        mov     x0, x20
        MSG     "textStorage"
        MSG     "length"
        str     x0, [sp, #40]
        mov     x0, x20
        MSG     "textContainerOrigin"
        str     d1, [sp, #48]
        mov     x0, x19
        MSG     "ruleThickness"
        str     d0, [sp, #56]
Lrd_line:
        cmp     x26, x22
        b.hs    9f
        ldr     w27, [x23, x26, lsl #2]         // the line's first character
        cmp     x27, x25
        b.hi    9f
        ldr     x9, [sp, #40]
        cmp     x27, x9
        b.lo    1f
        mov     x0, x24                         // the empty last line
        MSG     "extraLineFragmentRect"
        b       2f
1:      mov     x0, x24
        mov     x2, x27
        MSG     "glyphIndexForCharacterAtIndex:"
        mov     x2, x0
        mov     x3, #0
        mov     x0, x24
        MSG     "lineFragmentRectForGlyphAtIndex:effectiveRange:"
2:      fcmp    d3, #0.0
        b.eq    Lrd_next
        str     d3, [sp, #64]                   // the line's height
        ldr     d4, [sp, #48]
        fadd    d1, d1, d4
        movi    d0, #0
        mov     x0, x19
        mov     x2, x20
        MSG     "convertPoint:fromView:"
        str     d1, [sp, #72]                   // its top, in the ruler
        add     x0, x26, #1
        add     x1, sp, #80
        bl      _ex_number
        mov     x27, x0
        LOAD    x28, g_ruler_attr
        ldr     x9, [sp, #32]
        cmp     x26, x9
        b.ne    3f
        LOAD    x28, g_ruler_attr_cur
3:      mov     x0, x27
        mov     x2, x28
        MSG     "sizeWithAttributes:"
        ldr     d4, [sp, #56]
        FLOAT   d5, 12
        fsub    d4, d4, d5
        fsub    d0, d4, d0                      // right aligned, 12 points from the text
        ldr     d4, [sp, #64]
        fsub    d4, d4, d1
        fmov    d5, #0.5
        fmul    d4, d4, d5
        ldr     d1, [sp, #72]
        fadd    d1, d1, d4                      // centered on the line
        mov     x0, x27
        mov     x2, x28
        MSG     "drawAtPoint:withAttributes:"
Lrd_next:
        add     x26, x26, #1
        b       Lrd_line
9:      LEAVE

// - exScrolled: (PlumbRuler)
        .p2align 2
_m_ruler_scrolled:
        mov     x2, #1
        SEL     x1, "setNeedsDisplay:"
        b       _objc_msgSend

// u64 ex_line_of(const u32 *starts, u64 n, u64 index)     the line holding index
        .p2align 2
_ex_line_of:
        mov     x9, #0                          // starts[lo] <= index
        mov     x10, x1                         // hi (exclusive)
1:      sub     x11, x10, x9
        cmp     x11, #1
        b.ls    2f
        add     x11, x9, x11, lsr #1
        ldr     w12, [x0, x11, lsl #2]
        cmp     x12, x2
        csel    x9, x11, x9, ls
        csel    x10, x10, x11, ls
        b       1b
2:      mov     x0, x9
        ret

// NSString *ex_number(u64 n, char buf[16])
        .p2align 2
_ex_number:
        ENTER
        add     x20, x1, #16
        mov     x21, x20
        mov     x9, #10
1:      udiv    x10, x0, x9
        msub    x11, x10, x9, x0
        add     w11, w11, #'0'
        strb    w11, [x21, #-1]!
        mov     x0, x10
        cbnz    x0, 1b
        mov     x0, x21
        sub     x1, x20, x21
        bl      _nsstr_bytes
        LEAVE

// ==================================================================== alerts

// u64 prompt_text(NSString *title, NSString *info, NSString *text,
//                 NSString *b1, NSString *b2, NSString *b3, NSString **out)
// An alert with a text field (info and b3 may be nil). Returns the button's
// index (0, 1, 2); *out = the text, trimmed.
        .globl  _prompt_text
        .p2align 2
_prompt_text:
        ENTER
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        mov     x23, x4
        mov     x24, x5
        mov     x25, x6
        CLS     x0, NSAlert
        MSG     "new"
        mov     x26, x0
        mov     x2, x19
        MSG     "setMessageText:"
        cbz     x20, 1f
        mov     x0, x26
        mov     x2, x20
        MSG     "setInformativeText:"
1:      CLS     x0, NSTextField
        MSG     "alloc"
        RECT    0, 0, 300, 24
        MSG     "initWithFrame:"
        mov     x27, x0
        mov     x2, x21
        MSG     "setStringValue:"
        mov     x0, x26
        mov     x2, x27
        MSG     "setAccessoryView:"
        mov     x0, x26
        mov     x2, x22
        MSG     "addButtonWithTitle:"
        mov     x0, x26
        mov     x2, x23
        MSG     "addButtonWithTitle:"
        cbz     x24, 2f
        mov     x0, x26
        mov     x2, x24
        MSG     "addButtonWithTitle:"
2:      mov     x0, x26
        MSG     "layout"
        mov     x0, x26
        MSG     "window"
        mov     x2, x27
        MSG     "setInitialFirstResponder:"
        mov     x0, x26
        MSG     "runModal"
        sub     x28, x0, #1000
        mov     x0, x27
        MSG     "stringValue"
        mov     x19, x0
        CLS     x0, NSCharacterSet
        MSG     "whitespaceAndNewlineCharacterSet"
        mov     x2, x0
        mov     x0, x19
        MSG     "stringByTrimmingCharactersInSet:"
        cbz     x25, 3f
        str     x0, [x25]
3:      MSGTO   x27, "release"
        MSGTO   x26, "release"
        mov     x0, x28
        LEAVE

// show_alert(NSString *message, NSString *info or nil)
        .globl  _show_alert
        .p2align 2
_show_alert:
        ENTER
        mov     x19, x0
        mov     x20, x1
        CLS     x0, NSAlert
        MSG     "new"
        mov     x21, x0
        mov     x2, x19
        MSG     "setMessageText:"
        cbz     x20, 1f
        mov     x0, x21
        mov     x2, x20
        MSG     "setInformativeText:"
1:      mov     x0, x21
        MSG     "runModal"
        MSGTO   x21, "release"
        LEAVE

// ==================================================================== data

        .section __TEXT,__const
        .p2align 3
Lbig:           .double 1.0e7           // "unlimited" text container width
Lcolor_delay:   .double 0.15            // seconds of no typing before new colors
Lcode_colors:   .byte   COL_ST_M, COL_ST_A, COL_ST_C, COL_ST_D

// What a remote folder's host runs (ex_sh: sh -c SCRIPT sh $1 $2, in the folder)
Lex_ls:                                         // folder $1: "d<name>" / "f<name>", NUL-separated
        .ascii  "cd -- \"$1\" 2>/dev/null || exit 1\n"
        .ascii  "for f in * .[!.]* ..?*; do\n"
        .ascii  "  if [ -d \"$f\" ]; then printf 'd%s\\000' \"$f\"\n"
        .ascii  "  elif [ -e \"$f\" ] || [ -L \"$f\" ]; then printf 'f%s\\000' \"$f\"; fi\n"
        .asciz  "done\n"
Lex_cat:                                        // file $1, up to 4 MB + 1
        .asciz  "exec head -c 4194305 -- \"$1\""
Lex_save:                                       // input -> file $1, once it all arrived
        .asciz  "cat > \"$1.plumb-save\" && cat -- \"$1.plumb-save\" > \"$1\"; s=$?; rm -f -- \"$1.plumb-save\"; exit $s"
Lex_new:                                        // a new folder (d) or file $1; 17: taken
        .asciz  "[ -e \"$1\" ] && exit 17; if [ \"$2\" = d ]; then mkdir -p -- \"$1\"; else mkdir -p -- \"$(dirname -- \"$1\")\" && : > \"$1\"; fi"
Lex_mv:                                         // rename $1 to $2; 17: taken
        .asciz  "[ -e \"$2\" ] && exit 17; mv -- \"$1\" \"$2\""
Lex_rm:                                         // delete $1 (and what's in it)
        .asciz  "rm -rf -- \"$1\""

        .data
        .p2align 3
g_ex_cls:               .quad 0
g_ruler_cls:            .quad 0
g_ex_all:               .quad 0         // NSMutableArray: every tab's explorer
g_ex_attr_name:         .quad 0
g_ex_attr_dim:          .quad 0
g_ex_attr_code:         .space 4 * 8    // names by status (ex_code_index)
g_ex_attr_letter:       .space 4 * 8    // status letters
g_ex_para:              .quad 0
g_ex_text_attrs:        .quad 0
g_ruler_attr:           .quad 0
g_ruler_attr_cur:       .quad 0

        .subsections_via_symbols
