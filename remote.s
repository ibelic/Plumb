// remote.s — Plumb: the Open Remote Folder window (File > Open Remote…).
//
//   Host    [small-docker-vm               ▾]  [ Connect ]
//   Folder  [/home/ivan/projects/planeena          ] [Go] [⌂]
//   ┌─────────────────────────────────────────────────────────┐
//   │ 📁 ..                                                   │
//   │ 📁 planeena   git                                       │
//   │ 📁 tmp                                                  │
//   └─────────────────────────────────────────────────────────┘
//   ◌                                          [Cancel] [ Open ]
//
// Hosts: the Host entries of ~/.ssh/config and the files it Includes
// (patterns like * left out), then hosts used before. Picking one connects
// and lists its home folder's folders (not hidden ones); like a local
// folder: a double-click goes into a folder, ".." up one. Listing happens in
// the background (the old list stays until the new one is there), so a
// slow or dead host never freezes the window. Folders with a .git in them
// are marked "git". The selected folder (else the one shown) is in the
// Folder field; Go (Return there) and ⌂ go to a typed folder or home. Open
// opens the Folder field's folder; the last one per host is filled in next
// time.
//
// Self-test: plumb --pick-test HOST[:FOLDER] OUT.png    (no dialog: connects,
// prints the folders listed, goes into the first that isn't a repository,
// prints its folders, draws the window to OUT.png, exits)

        .include "macros.inc"
        .include "theme.inc"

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

.equ PK_W, 620                          // the window's starting size
.equ PK_H, 480

        .text

// ==================================================================== the dialog

// NSString *remote_pick(void)      "HOST:FOLDER" to open, or nil (Cancel)
        .globl  _remote_pick
        .p2align 2
_remote_pick:
        ENTER   16
        bl      _pk_build
        bl      _pk_reset
        CLS     x0, NSUserDefaults              // the hosts
        MSG     "standardUserDefaults"
        mov     x19, x0
        bl      _ssh_hosts
        mov     x20, x0
        LOAD    x0, g_pk_combo
        MSG     "removeAllItems"
        LOAD    x0, g_pk_combo
        mov     x2, x20
        MSG     "addItemsWithObjectValues:"
        LOAD    x0, g_pk_combo
        NSSTR   x2, ""
        MSG     "setStringValue:"
        mov     x22, #0                         // (the folder to start in: home)
        LOAD    x0, g_pk_test                   // self-test: HOST[:FOLDER], and the hosts
        cbz     x0, 1f
        bl      _nsstr_utf8
        NSSTR   x2, ":"
        MSG     "componentsSeparatedByString:"
        mov     x21, x0
        MSG     "count"
        cmp     x0, #2
        b.lo    Lrp_nofolder
        mov     x0, x21
        mov     x2, #1
        MSG     "objectAtIndex:"
        mov     x22, x0
Lrp_nofolder:
        mov     x0, x20
        NSSTR   x2, ", "
        MSG     "componentsJoinedByString:"
        mov     x23, x0
        USTR    "hosts: "
        mov     x2, x23
        MSG     "stringByAppendingString:"
        MSG     "UTF8String"
        bl      _puts
        mov     x0, x21
        MSG     "firstObject"
        b       2f
1:      mov     x0, x19                         // the one used last: connect right away
        NSSTR   x2, "LastRemoteHost"
        MSG     "stringForKey:"
2:      mov     x21, x0
        cbz     x21, 3f
        LOAD    x0, g_pk_combo
        mov     x2, x21
        MSG     "setStringValue:"
        mov     x0, x21
        mov     x1, x22
        bl      _pk_connect
3:      LOAD    x0, g_pk_win
        MSG     "center"
        LOAD    x0, g_pk_win
        LOAD    x2, g_pk_combo
        cbz     x21, 4f
        LOAD    x2, g_pk_outline
4:      MSG     "makeFirstResponder:"
        LOAD    x9, g_pk_test                   // (the self-test waits for pkDone:)
        mov     x0, #0
        cbnz    x9, 9f
        CLS     x0, NSApplication
        MSG     "sharedApplication"
        LOAD    x2, g_pk_win
        MSG     "runModalForWindow:"
        mov     x22, x0
        LOAD    x0, g_pk_win
        mov     x2, #0
        MSG     "orderOut:"
        mov     x0, #0
        cmp     x22, #1000
        b.ne    9f
        bl      _pk_result
9:      LEAVE

// NSString *pk_result()      Open: "HOST:FOLDER", and remember them
        .p2align 2
_pk_result:
        ENTER
        LOAD    x19, g_pk_host
        bl      _pk_folder
        mov     x20, x0
        CLS     x0, NSUserDefaults
        MSG     "standardUserDefaults"
        mov     x21, x0
        mov     x2, x19
        NSSTR   x3, "LastRemoteHost"
        MSG     "setObject:forKey:"
        mov     x0, x21                         // its folder, for next time
        NSSTR   x2, "RemoteFolders"
        MSG     "dictionaryForKey:"
        mov     x2, x0
        CLS     x0, NSMutableDictionary
        cbnz    x2, 1f
        MSG     "dictionary"
        b       2f
1:      MSG     "dictionaryWithDictionary:"
2:      mov     x22, x0
        mov     x2, x20
        mov     x3, x19
        MSG     "setObject:forKey:"
        mov     x0, x21
        mov     x2, x22
        NSSTR   x3, "RemoteFolders"
        MSG     "setObject:forKey:"
        mov     x0, x21                         // and the host, for the list
        NSSTR   x2, "RemoteHosts"
        MSG     "arrayForKey:"
        mov     x2, x0
        CLS     x0, NSMutableOrderedSet
        MSG     "orderedSetWithArray:"
        mov     x22, x0
        mov     x2, x19
        MSG     "removeObject:"
        mov     x0, x22
        mov     x2, x19
        mov     x3, #0
        MSG     "insertObject:atIndex:"
        mov     x0, x22
        MSG     "array"
        mov     x2, x0
        mov     x0, x21
        NSSTR   x3, "RemoteHosts"
        MSG     "setObject:forKey:"
        mov     x0, x19                         // HOST:FOLDER
        NSSTR   x2, ":"
        MSG     "stringByAppendingString:"
        mov     x2, x20
        MSG     "stringByAppendingString:"
        LEAVE

// NSString *pk_folder()      the Folder field (trimmed), else the tree's top
        .p2align 2
_pk_folder:
        ENTER
        LOAD    x0, g_pk_field
        MSG     "stringValue"
        mov     x19, x0
        CLS     x0, NSCharacterSet
        MSG     "whitespaceAndNewlineCharacterSet"
        mov     x2, x0
        mov     x0, x19
        MSG     "stringByTrimmingCharactersInSet:"
        mov     x19, x0
        MSG     "length"
        cbnz    x0, 1f
        LOAD    x19, g_pk_root
        cbnz    x19, 1f
        NSSTR   x19, ""
1:      mov     x0, x19
        LEAVE

// pk_reset()      nothing connected
        .p2align 2
_pk_reset:
        ENTER
        LOAD    x9, g_pk_gen                    // late answers are for nothing now
        add     x9, x9, #1
        STORE   x9, g_pk_gen
        LOAD    x0, g_pk_host
        bl      _objc_release
        STORE   xzr, g_pk_host
        LOAD    x0, g_pk_root
        bl      _objc_release
        STORE   xzr, g_pk_root
        LOAD    x0, g_pk_kids
        MSG     "removeAllObjects"
        LOAD    x0, g_pk_repos
        MSG     "removeAllObjects"
        LOAD    x0, g_pk_loading
        MSG     "removeAllObjects"
        LOAD    x0, g_pk_outline
        MSG     "reloadData"
        LOAD    x0, g_pk_field
        NSSTR   x2, ""
        MSG     "setStringValue:"
        NSSTR   x0, ""
        mov     x1, #0
        bl      _pk_status
        LEAVE

// pk_status(NSString *text, u64 busy)      the line at the bottom (+ spinner)
        .p2align 2
_pk_status:
        ENTER
        mov     x19, x0
        mov     x20, x1
        LOAD    x0, g_pk_status
        mov     x2, x19
        MSG     "setStringValue:"
        LOAD    x0, g_pk_spin
        SEL     x1, "stopAnimation:"
        cbz     x20, 1f
        SEL     x1, "startAnimation:"
1:      mov     x2, #0
        bl      _objc_msgSend
        LEAVE

// pk_connect(NSString *host, NSString *folder or nil)      show that host's
// folders, from folder (nil: the home folder) down
        .p2align 2
_pk_connect:
        ENTER
        mov     x19, x0
        mov     x21, x1
        CLS     x0, NSCharacterSet
        MSG     "whitespaceAndNewlineCharacterSet"
        mov     x2, x0
        mov     x0, x19
        MSG     "stringByTrimmingCharactersInSet:"
        mov     x19, x0
        MSG     "length"
        cbz     x0, 9f
        LOAD    x0, g_pk_host                   // already showing it
        cbz     x0, 1f
        mov     x2, x19
        MSG     "isEqualToString:"
        tst     w0, #0xff
        b.eq    1f
        LOAD    x9, g_pk_root
        cbnz    x9, 9f
1:      bl      _pk_reset
        mov     x0, x19
        bl      _objc_retain
        STORE   x0, g_pk_host
        CLS     x0, NSUserDefaults              // its folder from last time
        MSG     "standardUserDefaults"
        NSSTR   x2, "RemoteFolders"
        MSG     "dictionaryForKey:"
        mov     x2, x19
        MSG     "objectForKey:"
        cbz     x0, 2f
        mov     x2, x0
        LOAD    x0, g_pk_field
        MSG     "setStringValue:"
2:      USTR    "Connecting to "
        mov     x2, x19
        MSG     "stringByAppendingString:"
        mov     x20, x0
        USTR    "…"
        mov     x2, x0
        mov     x0, x20
        MSG     "stringByAppendingString:"
        mov     x1, #1
        bl      _pk_status
        NSSTR   x0, "."                         // its home (or folder), as the top
        cbz     x21, 3f
        mov     x0, x21
3:      mov     x1, #1
        bl      _pk_load
9:      LEAVE

// pk_load(NSString *folder, u64 top)     list it in the background; top: it
// becomes the tree's top once it's there
        .p2align 2
_pk_load:
        ENTER   32
        mov     x19, x0
        mov     x20, x1
        LOAD    x9, g_pk_host
        cbz     x9, 9f
        LOAD    x0, g_pk_loading
        mov     x2, x19
        MSG     "containsObject:"
        tst     w0, #0xff
        b.ne    9f
        LOAD    x0, g_pk_loading
        mov     x2, x19
        MSG     "addObject:"
        LOAD    x9, g_pk_host                   // [host, folder, generation, top]
        stp     x9, x19, [sp]
        CLS     x0, NSNumber
        LOAD    x2, g_pk_gen
        MSG     "numberWithUnsignedLongLong:"
        str     x0, [sp, #16]
        CLS     x0, NSNumber
        mov     x2, x20
        MSG     "numberWithUnsignedLongLong:"
        str     x0, [sp, #24]
        CLS     x0, NSArray
        mov     x2, sp
        mov     x3, #4
        MSG     "arrayWithObjects:count:"
        mov     x3, x0
        LOAD    x0, g_pk
        SEL     x2, "pkBg:"
        MSG     "performSelectorInBackground:withObject:"
9:      LEAVE

// - pkBg:      background: ssh HOST, list the folder -> pkDone:
// [folder, generation, top, status, output]
        .p2align 2
_m_pk_bg:
        ENTER   128                             // argv [sp]   output [sp + 64]   result [sp + 88]
        mov     x19, x2
        bl      _objc_autoreleasePoolPush
        mov     x20, x0
        ZBUF    64
        mov     x0, x19                         // "ssh://HOST": in its home folder
        MSG     "firstObject"
        mov     x2, x0
        NSSTR   x0, "ssh://"
        MSG     "stringByAppendingString:"
        MSG     "UTF8String"
        mov     x21, x0
        mov     x0, x19
        mov     x2, #1
        MSG     "objectAtIndex:"
        str     x0, [sp, #88]
        MSG     "UTF8String"
        mov     x22, x0
        CSTR    x9, "sh"
        str     x9, [sp]
        CSTR    x9, "-c"
        str     x9, [sp, #8]
        ADDR    x9, Lpk_ls
        str     x9, [sp, #16]
        CSTR    x9, "sh"
        str     x9, [sp, #24]
        str     x22, [sp, #32]
        str     xzr, [sp, #40]
        mov     x0, x21
        mov     x1, sp
        add     x2, sp, #64
        mov     x3, #1
        bl      _git_run_in
        mov     x2, x0
        CLS     x0, NSNumber
        MSG     "numberWithLongLong:"
        str     x0, [sp, #112]
        mov     x0, x19
        mov     x2, #2
        MSG     "objectAtIndex:"
        str     x0, [sp, #96]
        mov     x0, x19
        mov     x2, #3
        MSG     "objectAtIndex:"
        str     x0, [sp, #104]
        CLS     x0, NSData
        ldp     x2, x3, [sp, #64]
        MSG     "dataWithBytes:length:"
        str     x0, [sp, #120]
        CLS     x0, NSArray
        add     x2, sp, #88
        mov     x3, #5
        MSG     "arrayWithObjects:count:"
        mov     x3, x0
        LOAD    x0, g_pk
        SEL     x2, "pkDone:"
        mov     x4, #0
        MSG     "performSelectorOnMainThread:withObject:waitUntilDone:"
        add     x0, sp, #64
        bl      _buf_free
        mov     x0, x20
        bl      _objc_autoreleasePoolPop
        LEAVE

// - pkDone:      main thread: the folder's subfolders into the tree
        .p2align 2
_m_pk_done:
        ENTER   32
        mov     x19, x2
        mov     x0, x19                         // still the same connection?
        mov     x2, #1
        MSG     "objectAtIndex:"
        MSG     "unsignedLongLongValue"
        LOAD    x9, g_pk_gen
        cmp     x0, x9
        b.ne    Lpd_out
        mov     x0, x19
        mov     x2, #0
        MSG     "objectAtIndex:"
        mov     x20, x0                         // the folder asked for
        LOAD    x0, g_pk_loading
        mov     x2, x20
        MSG     "removeObject:"
        mov     x0, x19
        mov     x2, #2
        MSG     "objectAtIndex:"
        MSG     "unsignedLongLongValue"
        mov     x21, x0                         // 1: the new top
        mov     x0, x19
        mov     x2, #4
        MSG     "objectAtIndex:"
        mov     x22, x0                         // the output
        mov     x0, x19
        mov     x2, #3
        MSG     "objectAtIndex:"
        MSG     "longLongValue"
        cbnz    x0, Lpd_fail
        mov     x0, x22                         // "p<path>", then "d<name>" / "r<name>"
        MSG     "bytes"
        mov     x23, x0
        mov     x0, x22
        MSG     "length"
        add     x24, x23, x0                    // end
        CLS     x0, NSMutableArray
        MSG     "array"
        mov     x25, x0                         // its subfolders
        mov     x26, #0                         // its real path
Lpd_entry:
        cmp     x23, x24
        b.hs    Lpd_parsed
        mov     x0, x23
        mov     w1, #0
        sub     x2, x24, x23
        bl      _memchr
        cbnz    x0, 1f
        mov     x0, x24
1:      mov     x27, x0                         // the entry's end
        sub     x1, x27, x23
        cmp     x1, #2
        b.lo    5f
        ldrb    w28, [x23]                      // kind
        add     x0, x23, #1
        sub     x1, x1, #1
        bl      _nsstr_bytes
        cmp     w28, #'p'
        b.ne    2f
        mov     x26, x0
        b       5f
2:      cbz     x26, 5f
        str     x0, [sp]                        // a subfolder: its full path
        mov     x0, x26
        ldr     x2, [sp]
        MSG     "stringByAppendingPathComponent:"
        bl      _pk_item
        str     x0, [sp, #8]
        mov     x2, x0
        mov     x0, x25
        MSG     "addObject:"
        cmp     w28, #'r'                       // a git repository
        b.ne    5f
        LOAD    x0, g_pk_repos
        ldr     x2, [sp, #8]
        MSG     "addObject:"
5:      add     x23, x27, #1
        b       Lpd_entry
Lpd_parsed:
        cbz     x26, Lpd_fail
        mov     x0, x26
        bl      _pk_item
        mov     x26, x0
        mov     x0, x25
        SEL     x2, "localizedStandardCompare:"
        MSG     "sortUsingSelector:"
        LOAD    x0, g_pk_kids
        mov     x2, x25
        mov     x3, x26
        MSG     "setObject:forKey:"
        LOAD    x0, g_pk_kids                   // ("." / "~": the same)
        mov     x2, x25
        mov     x3, x20
        MSG     "setObject:forKey:"
        cbz     x21, 6f
        mov     x0, x26                         // the new top
        bl      _objc_retain
        mov     x19, x0
        LOAD    x0, g_pk_root
        bl      _objc_release
        STORE   x19, g_pk_root
        LOAD    x0, g_pk_outline
        MSG     "reloadData"
        LOAD    x0, g_pk_outline
        mov     x2, #0
        MSG     "deselectAll:"
        LOAD    x0, g_pk_outline
        mov     x2, #0
        MSG     "scrollRowToVisible:"
        LOAD    x0, g_pk_field                  // the Folder field: where we are
        MSG     "stringValue"
        MSG     "length"
        LOAD    x2, g_pk_root
        cbz     x0, 51f
        mov     x0, x20                         // (moved with Go / ↑ / ⌂: there)
        NSSTR   x2, "."
        MSG     "isEqualToString:"
        tst     w0, #0xff
        b.ne    52f
        LOAD    x2, g_pk_root
51:     LOAD    x0, g_pk_field
        MSG     "setStringValue:"
52:     NSSTR   x0, ""
        mov     x1, #0
        bl      _pk_status
        LOAD    x9, g_pk_test                   // self-test: open a folder in the
        cbz     x9, Lpd_out                     // tree (pk_test_open), or report
        bl      _pk_test_open
        cbnz    x0, Lpd_out
        bl      _pk_test_report
        b       Lpd_out
6:      mov     x0, x20                         // a folder opened in the tree
        bl      _pk_item
        mov     x2, x0
        LOAD    x0, g_pk_outline
        mov     x3, #1
        MSG     "reloadItem:reloadChildren:"
        LOAD    x9, g_pk_test                   // self-test: its folders are here
        cbz     x9, Lpd_out
        bl      _pk_test_report
        b       Lpd_out
Lpd_fail:                                       // what went wrong (its first line)
        mov     x0, x22
        MSG     "bytes"
        mov     x23, x0
        mov     x0, x22
        MSG     "length"
        mov     x1, x0
        mov     x0, x23
        bl      _nsstr_bytes
        NSSTR   x2, "\n"
        MSG     "componentsSeparatedByString:"
        MSG     "firstObject"
        mov     x23, x0
        MSG     "length"
        cbnz    x0, 7f
        USTR    "Couldn't list that folder."
        mov     x23, x0
7:      mov     x0, x23
        mov     x1, #0
        bl      _pk_status
        LOAD    x0, g_pk_status
        COLOR   x2, COL_ERR
        MSG     "setTextColor:"
        cbnz    x21, 8f
        CLS     x0, NSArray                     // an opened folder: empty
        MSG     "array"
        mov     x2, x0
        LOAD    x0, g_pk_kids
        mov     x3, x20
        MSG     "setObject:forKey:"
        mov     x0, x20
        bl      _pk_item
        mov     x2, x0
        LOAD    x0, g_pk_outline
        mov     x3, #1
        MSG     "reloadItem:reloadChildren:"
8:      LOAD    x9, g_pk_test
        cbz     x9, Lpd_out
        bl      _pk_test_report
Lpd_out:
        LEAVE

// NSString *pk_item(NSString *path)      the one item for path
        .p2align 2
_pk_item:
        ENTER
        mov     x19, x0
        LOAD    x0, g_pk_items
        mov     x2, x19
        MSG     "objectForKey:"
        cbnz    x0, 9f
        mov     x0, x19
        MSG     "copy"
        mov     x20, x0
        LOAD    x0, g_pk_items
        mov     x2, x20
        mov     x3, x20
        MSG     "setObject:forKey:"
        mov     x0, x20
        MSG     "release"
        mov     x0, x20
9:      LEAVE

// ==================================================================== the tree

// - outlineView:numberOfChildrenOfItem:      the folder shown: "..", then its
// folders ("Loading…" until it's listed)
        .p2align 2
_m_pk_count:
        ENTER
        mov     x0, #0
        cbnz    x3, 9f                          // (a flat list)
        LOAD    x19, g_pk_root
        cbz     x19, 9f
        LOAD    x0, g_pk_kids
        mov     x2, x19
        MSG     "objectForKey:"
        cbz     x0, 1f
        MSG     "count"
        mov     x20, x0
        bl      _pk_up_row
        add     x0, x20, x0
        LEAVE
1:      mov     x0, #1
9:      LEAVE

// u64 pk_up_row()      1 if the list starts with ".." (not at "/")
        .p2align 2
_pk_up_row:
        ENTER
        LOAD    x0, g_pk_root
        cbz     x0, 9f
        NSSTR   x2, "/"
        MSG     "isEqualToString:"
        and     x0, x0, #1
        eor     x0, x0, #1
9:      LEAVE

// - outlineView:child:ofItem:
        .p2align 2
_m_pk_child:
        ENTER
        mov     x20, x3
        LOAD    x19, g_pk_root
        LOAD    x0, g_pk_kids
        mov     x2, x19
        MSG     "objectForKey:"
        mov     x21, x0
        cbz     x21, 2f
        bl      _pk_up_row
        cbz     x0, 1f
        cbz     x20, 3f
        sub     x20, x20, #1
1:      mov     x0, x21
        mov     x2, x20
        MSG     "objectAtIndex:"
        LEAVE
2:      USTR    "…"                             // its "Loading…" row
        mov     x2, x19
        MSG     "stringByAppendingString:"
        bl      _pk_item
        LEAVE
3:      NSSTR   x0, ".."                        // up one folder
        LEAVE

// id pk_key(id item)      (x19 = item) the folder it stands for: a folder,
// ".." -> the parent; nil for "Loading…"
        .p2align 2
_pk_key:
        stp     x29, x30, [sp, #-16]!
        mov     x29, sp
        mov     x0, x19
        cbz     x0, 8f
        NSSTR   x2, ".."
        MSG     "isEqualToString:"
        tst     w0, #0xff
        b.eq    1f
        LOAD    x0, g_pk_root
        MSG     "stringByDeletingLastPathComponent"
        b       9f
1:      mov     x0, x19                         // real folders: absolute paths
        NSSTR   x2, "/"
        MSG     "hasPrefix:"
        tst     w0, #0xff
        mov     x0, x19
        b.ne    9f
8:      mov     x0, #0
9:      ldp     x29, x30, [sp], #16
        ret

// - outlineView:isItemExpandable:      (a flat list)
        .p2align 2
_m_pk_expandable:
        mov     x0, #0
        ret

// - outlineView:objectValueForTableColumn:byItem:      a folder icon, the name
// (+ "git" for a repository); "Loading…"
        .p2align 2
_m_pk_value:
        ENTER
        mov     x19, x4
        bl      _pk_key
        cbnz    x0, 1f
        USTR    "Loading…"
        mov     x20, x0
        CLS     x0, NSAttributedString
        MSG     "alloc"
        mov     x2, x20
        LOAD    x3, g_pk_attr_dim
        MSG     "initWithString:attributes:"
        MSG     "autorelease"
        LEAVE
1:      CLS     x0, NSMutableAttributedString
        MSG     "new"
        MSG     "autorelease"
        mov     x20, x0
        LOAD    x2, g_pk_folder_icon
        MSG     "appendAttributedString:"
        mov     x0, x19                         // "  name" ("..": as it is)
        NSSTR   x2, ".."
        MSG     "isEqualToString:"
        tst     w0, #0xff
        mov     x21, x19
        b.ne    2f
        mov     x0, x19
        MSG     "lastPathComponent"
        mov     x21, x0
2:      NSSTR   x0, "  "
        mov     x2, x21
        MSG     "stringByAppendingString:"
        mov     x21, x0
        CLS     x0, NSAttributedString
        MSG     "alloc"
        mov     x2, x21
        LOAD    x3, g_pk_attr_name
        MSG     "initWithString:attributes:"
        MSG     "autorelease"
        mov     x2, x0
        mov     x0, x20
        MSG     "appendAttributedString:"
        LOAD    x0, g_pk_repos
        mov     x2, x19
        MSG     "containsObject:"
        tst     w0, #0xff
        b.eq    3f
        USTR    "   git"
        mov     x21, x0
        CLS     x0, NSAttributedString
        MSG     "alloc"
        mov     x2, x21
        LOAD    x3, g_pk_attr_git
        MSG     "initWithString:attributes:"
        MSG     "autorelease"
        mov     x2, x0
        mov     x0, x20
        MSG     "appendAttributedString:"
3:      mov     x0, x20
        LEAVE

// - outlineViewSelectionDidChange:      the selected folder into the Folder
// field (nothing, or "..": the folder shown)
        .p2align 2
_m_pk_selected:
        ENTER
        LOAD    x0, g_pk_outline
        MSG     "selectedRow"
        mov     x19, #0
        tbnz    x0, #63, 1f
        mov     x2, x0
        LOAD    x0, g_pk_outline
        MSG     "itemAtRow:"
        mov     x19, x0
        NSSTR   x2, ".."
        MSG     "isEqualToString:"
        tst     w0, #0xff
        b.eq    2f
        mov     x19, #0
1:      LOAD    x2, g_pk_root
        cbz     x2, 9f
        b       3f
2:      bl      _pk_key
        cbz     x0, 9f
        mov     x2, x0
3:      LOAD    x0, g_pk_field
        MSG     "setStringValue:"
9:      LEAVE

// - pkEnter:      a double-click: into that folder ("..": up one)
        .p2align 2
_m_pk_enter:
        ENTER
        LOAD    x0, g_pk_outline
        MSG     "clickedRow"
        tbnz    x0, #63, 9f
        mov     x2, x0
        LOAD    x0, g_pk_outline
        MSG     "itemAtRow:"
        mov     x19, x0
        bl      _pk_key
        cbz     x0, 9f
        bl      _pk_enter
9:      LEAVE

// pk_enter(NSString *folder)      list it; it's shown once it's there
        .p2align 2
_pk_enter:
        ENTER
        mov     x19, x0
        LOAD    x9, g_pk_root                   // (already there)
        cbz     x9, 1f
        mov     x0, x9
        mov     x2, x19
        MSG     "isEqualToString:"
        tst     w0, #0xff
        b.ne    9f
1:      NSSTR   x0, ""
        mov     x1, #1
        bl      _pk_status
        mov     x0, x19
        mov     x1, #1
        bl      _pk_load
9:      LEAVE

// ==================================================================== buttons

// - pkConnect:      Connect, Return in the Host box
        .p2align 2
_m_pk_connect:
        ENTER
        LOAD    x0, g_pk_combo
        MSG     "stringValue"
        mov     x1, #0
        bl      _pk_connect
        LEAVE

// - comboBoxSelectionDidChange:      a host picked from the list
        .p2align 2
_m_pk_combo_picked:
        ENTER
        LOAD    x0, g_pk_combo
        MSG     "objectValueOfSelectedItem"
        cbz     x0, 9f
        mov     x1, #0
        bl      _pk_connect
9:      LEAVE

// - pkGo:      Go, Return in the Folder field: the tree from there
        .p2align 2
_m_pk_go:
        ENTER
        bl      _pk_folder
        MSG     "length"
        cbz     x0, 9f
        bl      _pk_folder
        bl      _pk_enter
9:      LEAVE

// - pkHome:      ⌂ the tree from the home folder
        .p2align 2
_m_pk_home:
        ENTER
        LOAD    x0, g_pk_field
        NSSTR   x2, "~"
        MSG     "setStringValue:"
        NSSTR   x0, "~"
        bl      _pk_enter
        LEAVE

// - pkOpen:      Open, a double-click
        .p2align 2
_m_pk_open:
        ENTER
        LOAD    x9, g_pk_host
        cbz     x9, 8f
        bl      _pk_folder
        MSG     "length"
        cbz     x0, 8f
        CLS     x0, NSApplication
        MSG     "sharedApplication"
        mov     x2, #1000
        MSG     "stopModalWithCode:"
        LEAVE
8:      bl      _NSBeep
        LEAVE

// - pkCancel:
        .p2align 2
_m_pk_cancel:
        ENTER
        CLS     x0, NSApplication
        MSG     "sharedApplication"
        mov     x2, #1001
        MSG     "stopModalWithCode:"
        LEAVE

// ==================================================================== ~/.ssh/config

// NSArray *ssh_hosts()      Host names from ~/.ssh/config (and its Includes),
// without patterns, then the hosts used before
        .globl  _ssh_hosts
        .p2align 2
_ssh_hosts:
        ENTER
        CLS     x0, NSMutableOrderedSet
        MSG     "orderedSet"
        mov     x19, x0
        NSSTR   x0, "~/.ssh/config"
        MSG     "stringByExpandingTildeInPath"
        mov     x1, x19
        mov     x2, #0
        bl      _ssh_hosts_file
        CLS     x0, NSUserDefaults
        MSG     "standardUserDefaults"
        NSSTR   x2, "RemoteHosts"
        MSG     "arrayForKey:"
        cbz     x0, 1f
        mov     x2, x0
        mov     x0, x19
        MSG     "addObjectsFromArray:"
1:      mov     x0, x19
        MSG     "array"
        LEAVE

// ssh_hosts_file(NSString *path, NSMutableOrderedSet *hosts, u64 depth)
        .p2align 2
_ssh_hosts_file:
        ENTER   112                             // [sp] glob_t (88 bytes)
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        cmp     x21, #4                         // (Includes in Includes: enough)
        b.hs    9f
        CLS     x0, NSString
        mov     x2, x19
        mov     x3, #4
        mov     x4, #0
        MSG     "stringWithContentsOfFile:encoding:error:"
        cbz     x0, 9f
        mov     x22, x0
        CLS     x0, NSCharacterSet
        MSG     "newlineCharacterSet"
        mov     x2, x0
        mov     x0, x22
        MSG     "componentsSeparatedByCharactersInSet:"
        mov     x22, x0                         // the lines
        MSG     "count"
        mov     x23, x0
        mov     x24, #0
Lsh_line:
        cmp     x24, x23
        b.hs    9f
        mov     x0, x22
        mov     x2, x24
        MSG     "objectAtIndex:"
        add     x24, x24, #1
        mov     x25, x0
        CLS     x0, NSCharacterSet              // "Keyword value value", or "Keyword=value"
        NSSTR   x2, " \t="
        MSG     "characterSetWithCharactersInString:"
        str     x0, [sp, #96]
        mov     x2, x0
        mov     x0, x25
        MSG     "stringByTrimmingCharactersInSet:"
        mov     x25, x0
        MSG     "length"
        cbz     x0, Lsh_line
        mov     x0, x25
        NSSTR   x2, "#"
        MSG     "hasPrefix:"
        tst     w0, #0xff
        b.ne    Lsh_line
        mov     x0, x25
        ldr     x2, [sp, #96]
        MSG     "rangeOfCharacterFromSet:"
        mov     x9, #0x7fffffffffffffff
        cmp     x0, x9
        b.eq    Lsh_line
        mov     x26, x0
        mov     x0, x25
        mov     x2, x26
        MSG     "substringToIndex:"
        MSG     "lowercaseString"
        mov     x27, x0                         // the keyword
        mov     x0, x25
        mov     x2, x26
        MSG     "substringFromIndex:"
        ldr     x2, [sp, #96]
        MSG     "stringByTrimmingCharactersInSet:"
        mov     x2, x0
        CLS     x0, NSCharacterSet
        mov     x26, x2
        MSG     "whitespaceCharacterSet"
        mov     x2, x0
        mov     x0, x26
        MSG     "componentsSeparatedByCharactersInSet:"
        mov     x26, x0                         // its values
        mov     x0, x27
        NSSTR   x2, "host"
        MSG     "isEqualToString:"
        tst     w0, #0xff
        b.ne    Lsh_host
        mov     x0, x27
        NSSTR   x2, "include"
        MSG     "isEqualToString:"
        tst     w0, #0xff
        b.ne    Lsh_include
        b       Lsh_line
Lsh_host:                                       // names, not patterns (*, ?, !)
        mov     x0, x26
        MSG     "count"
        mov     x27, x0
        mov     x28, #0
1:      cmp     x28, x27
        b.hs    Lsh_line
        mov     x0, x26
        mov     x2, x28
        MSG     "objectAtIndex:"
        add     x28, x28, #1
        str     x0, [sp, #104]
        MSG     "length"
        cbz     x0, 1b
        CLS     x0, NSCharacterSet
        NSSTR   x2, "*?!"
        MSG     "characterSetWithCharactersInString:"
        mov     x2, x0
        ldr     x0, [sp, #104]
        MSG     "rangeOfCharacterFromSet:"
        mov     x9, #0x7fffffffffffffff
        cmp     x0, x9
        b.ne    1b
        mov     x0, x20
        ldr     x2, [sp, #104]
        MSG     "addObject:"
        b       1b
Lsh_include:                                    // files (~/…, relative to ~/.ssh, globs)
        mov     x0, x26
        MSG     "count"
        mov     x27, x0
        mov     x28, #0
2:      cmp     x28, x27
        b.hs    Lsh_line
        mov     x0, x26
        mov     x2, x28
        MSG     "objectAtIndex:"
        add     x28, x28, #1
        MSG     "stringByExpandingTildeInPath"
        str     x0, [sp, #104]
        MSG     "length"
        cbz     x0, 2b
        ldr     x0, [sp, #104]
        NSSTR   x2, "/"
        MSG     "hasPrefix:"
        tst     w0, #0xff
        b.ne    3f
        NSSTR   x0, "~/.ssh"
        MSG     "stringByExpandingTildeInPath"
        ldr     x2, [sp, #104]
        MSG     "stringByAppendingPathComponent:"
        str     x0, [sp, #104]
3:      ldr     x0, [sp, #104]
        MSG     "fileSystemRepresentation"
        mov     w1, #0
        mov     x2, #0
        mov     x3, sp
        bl      _glob
        cbnz    w0, 2b                          // (no match: nothing to free)
        ldr     x25, [sp]                       // gl_pathc
        mov     x0, #0
4:      cmp     x0, x25
        b.hs    5f
        str     x0, [sp, #104]                  // (the match's index)
        ldr     x9, [sp, #32]                   // gl_pathv
        ldr     x0, [x9, x0, lsl #3]
        bl      _nsstr_utf8
        mov     x1, x20
        add     x2, x21, #1
        bl      _ssh_hosts_file
        ldr     x0, [sp, #104]
        add     x0, x0, #1
        b       4b
5:      mov     x0, sp
        bl      _globfree
        b       2b
9:      LEAVE

// ==================================================================== the window

// pk_build()     the window, its class, attributes and state (once)
        .p2align 2
_pk_build:
        ENTER   32
        LOAD    x9, g_pk_win
        cbnz    x9, 9f
        CLS     x0, NSObject                    // PlumbRemotePicker: the tree's data
        CSTR    x1, "PlumbRemotePicker"         // source, delegate, the buttons' target
        mov     x2, #0
        bl      _objc_allocateClassPair
        mov     x20, x0
        METHOD  "outlineView:numberOfChildrenOfItem:", _m_pk_count, "q@:@@"
        METHOD  "outlineView:child:ofItem:", _m_pk_child, "@@:@q@"
        METHOD  "outlineView:isItemExpandable:", _m_pk_expandable, "B@:@@"
        METHOD  "outlineView:objectValueForTableColumn:byItem:", _m_pk_value, "@@:@@@"
        METHOD  "outlineViewSelectionDidChange:", _m_pk_selected, "v@:@"
        METHOD  "comboBoxSelectionDidChange:", _m_pk_combo_picked, "v@:@"
        METHOD  "pkConnect:", _m_pk_connect, "v@:@"
        METHOD  "pkGo:", _m_pk_go, "v@:@"
        METHOD  "pkEnter:", _m_pk_enter, "v@:@"
        METHOD  "pkHome:", _m_pk_home, "v@:@"
        METHOD  "pkOpen:", _m_pk_open, "v@:@"
        METHOD  "pkCancel:", _m_pk_cancel, "v@:@"
        METHOD  "pkBg:", _m_pk_bg, "v@:@"
        METHOD  "pkDone:", _m_pk_done, "v@:@"
        mov     x0, x20
        bl      _objc_registerClassPair
        mov     x0, x20
        MSG     "new"
        STORE   x0, g_pk
        CLS     x0, NSMutableDictionary         // state
        MSG     "new"
        STORE   x0, g_pk_kids
        CLS     x0, NSMutableDictionary
        MSG     "new"
        STORE   x0, g_pk_items
        CLS     x0, NSMutableSet
        MSG     "new"
        STORE   x0, g_pk_repos
        CLS     x0, NSMutableSet
        MSG     "new"
        STORE   x0, g_pk_loading
        CLS     x0, NSFont                      // names, "git", "Loading…"
        FLOAT   d0, 13
        MSG     "systemFontOfSize:"
        mov     x19, x0
        mov     x0, x19
        COLOR   x1, COL_TEXT
        bl      _attrs
        STORE   x0, g_pk_attr_name
        mov     x0, x19
        COLOR   x1, COL_DIM
        bl      _attrs
        STORE   x0, g_pk_attr_dim
        CLS     x0, NSFont
        FLOAT   d0, 11
        MSG     "systemFontOfSize:"
        COLOR   x1, COL_ST_A
        bl      _attrs
        STORE   x0, g_pk_attr_git
        CLS     x0, NSColor                     // a folder icon in the accent color
        MSG     "controlAccentColor"
        str     x0, [sp]
        CLS     x0, NSArray
        mov     x2, sp
        mov     x3, #1
        MSG     "arrayWithObjects:count:"
        mov     x2, x0
        CLS     x0, NSImageSymbolConfiguration
        MSG     "configurationWithPaletteColors:"
        mov     x19, x0
        CLS     x0, NSImage
        NSSTR   x2, "folder.fill"
        NSSTR   x3, "Folder"
        MSG     "imageWithSystemSymbolName:accessibilityDescription:"
        mov     x2, x19
        MSG     "imageWithSymbolConfiguration:"
        mov     x19, x0
        CLS     x0, NSTextAttachment
        MSG     "new"
        mov     x21, x0
        mov     x2, x19
        MSG     "setImage:"
        mov     x0, x21
        RECT    0, -2, 17, 13
        MSG     "setBounds:"
        CLS     x0, NSAttributedString
        mov     x2, x21
        MSG     "attributedStringWithAttachment:"
        MSG     "retain"
        STORE   x0, g_pk_folder_icon

        CLS     x0, NSPanel                     // the window
        MSG     "alloc"
        RECT    0, 0, PK_W, PK_H
        mov     x2, #9                          // titled | resizable
        mov     x3, #2
        mov     x4, #0
        MSG     "initWithContentRect:styleMask:backing:defer:"
        mov     x19, x0
        STORE   x19, g_pk_win
        NSSTR   x2, "Open Remote Folder"
        MSG     "setTitle:"
        mov     x0, x19
        mov     x2, #0
        MSG     "setReleasedWhenClosed:"
        SIZE    480, 320
        mov     x0, x19
        MSG     "setContentMinSize:"
        mov     x0, x19
        MSG     "contentView"
        mov     x20, x0                         // where everything goes

        NSSTR   x0, "Host"                      // Host [combo] [Connect]
        mov     x1, x20
        RECT    20, (PK_H - 37), 56, 20
        bl      _pk_label
        CLS     x0, NSComboBox
        MSG     "alloc"
        RECT    0, 0, 100, 26
        MSG     "initWithFrame:"
        mov     x21, x0
        STORE   x21, g_pk_combo
        mov     x2, #1
        MSG     "setCompletes:"
        mov     x0, x21
        mov     x2, #14
        MSG     "setNumberOfVisibleItems:"
        mov     x0, x21
        NSSTR   x2, "A host from ~/.ssh/config, or user@host"
        MSG     "setPlaceholderString:"
        mov     x0, x21
        LOAD    x2, g_pk
        MSG     "setDelegate:"
        mov     x0, x21
        LOAD    x2, g_pk
        MSG     "setTarget:"
        mov     x0, x21
        SEL     x2, "pkConnect:"
        MSG     "setAction:"
        mov     x0, x21
        mov     x1, x20
        mov     x2, #10
        RECT    84, (PK_H - 42), (PK_W - 84 - 128), 26
        bl      _place
        NSSTR   x0, "Connect"
        SEL     x1, "pkConnect:"
        mov     x2, x20
        RECT    (PK_W - 120), (PK_H - 44), 100, 32
        bl      _pk_button

        NSSTR   x0, "Folder"                    // Folder [field] [Go] [↑] [⌂]
        mov     x1, x20
        RECT    20, (PK_H - 77), 56, 20
        bl      _pk_label
        CLS     x0, NSTextField
        MSG     "alloc"
        RECT    0, 0, 100, 24
        MSG     "initWithFrame:"
        mov     x21, x0
        STORE   x21, g_pk_field
        NSSTR   x2, "A folder on the host (~ is your home folder there)"
        MSG     "setPlaceholderString:"
        mov     x0, x21
        LOAD    x2, g_pk
        MSG     "setTarget:"
        mov     x0, x21
        SEL     x2, "pkGo:"
        MSG     "setAction:"
        mov     x0, x21
        MSG     "cell"
        mov     x2, #1
        MSG     "setScrollable:"
        mov     x0, x21
        mov     x1, x20
        mov     x2, #10
        RECT    84, (PK_H - 80), (PK_W - 84 - 120), 24
        bl      _place
        NSSTR   x0, "Go"
        SEL     x1, "pkGo:"
        mov     x2, x20
        RECT    (PK_W - 112), (PK_H - 82), 56, 32
        bl      _pk_button
        NSSTR   x0, "house"
        NSSTR   x1, "Home Folder"
        SEL     x2, "pkHome:"
        mov     x3, x20
        RECT    (PK_W - 54), (PK_H - 82), 34, 32
        bl      _pk_symbol_button

        CLS     x0, NSScrollView                // the tree
        MSG     "alloc"
        RECT    0, 0, 100, 100
        MSG     "initWithFrame:"
        mov     x21, x0
        mov     x2, #1
        MSG     "setHasVerticalScroller:"
        mov     x0, x21
        mov     x2, #1
        MSG     "setAutohidesScrollers:"
        mov     x0, x21
        mov     x2, #2                          // NSBezelBorder
        MSG     "setBorderType:"
        CLS     x0, NSOutlineView
        MSG     "alloc"
        RECT    0, 0, 100, 100
        MSG     "initWithFrame:"
        mov     x22, x0
        STORE   x22, g_pk_outline
        CLS     x0, NSTableColumn
        MSG     "alloc"
        NSSTR   x2, "name"
        MSG     "initWithIdentifier:"
        mov     x23, x0
        FLOAT   d0, 540
        MSG     "setWidth:"
        mov     x0, x23
        mov     x2, #1
        MSG     "setResizingMask:"
        mov     x0, x23
        mov     x2, #0
        MSG     "setEditable:"
        mov     x0, x22
        mov     x2, x23
        MSG     "addTableColumn:"
        mov     x0, x22                         // (no outline column: a flat list,
        mov     x2, #0                          // no room kept for triangles)
        MSG     "setHeaderView:"
        mov     x0, x22
        FLOAT   d0, 20
        MSG     "setRowHeight:"
        mov     x0, x22
        mov     x2, #5                          // the column takes the width
        MSG     "setColumnAutoresizingStyle:"
        mov     x0, x22
        mov     x2, #1                          // NSTableViewStyleFullWidth
        MSG     "setStyle:"
        mov     x0, x22
        LOAD    x2, g_pk
        MSG     "setDataSource:"
        mov     x0, x22
        LOAD    x2, g_pk
        MSG     "setDelegate:"
        mov     x0, x22
        LOAD    x2, g_pk
        MSG     "setTarget:"
        mov     x0, x22
        SEL     x2, "pkEnter:"
        MSG     "setDoubleAction:"
        mov     x0, x21
        mov     x2, x22
        MSG     "setDocumentView:"
        mov     x0, x21
        mov     x1, x20
        mov     x2, #18
        RECT    20, 60, (PK_W - 40), (PK_H - 60 - 96)
        bl      _place

        CLS     x0, NSProgressIndicator         // the bottom: spinner, status, buttons
        MSG     "alloc"
        RECT    0, 0, 16, 16
        MSG     "initWithFrame:"
        mov     x21, x0
        STORE   x21, g_pk_spin
        mov     x2, #1                          // NSProgressIndicatorStyleSpinning
        MSG     "setStyle:"
        mov     x0, x21
        mov     x2, #1                          // small
        MSG     "setControlSize:"
        mov     x0, x21
        mov     x2, #0
        MSG     "setDisplayedWhenStopped:"
        mov     x0, x21
        mov     x1, x20
        mov     x2, #36                         // stick to the bottom left
        RECT    20, 24, 16, 16
        bl      _place
        NSSTR   x0, ""
        mov     x1, #11
        mov     x2, #0
        bl      _make_label
        mov     x21, x0
        STORE   x21, g_pk_status
        mov     x1, x20
        mov     x2, #34
        RECT    42, 22, (PK_W - 42 - 236), 18
        bl      _place
        NSSTR   x0, "Cancel"
        SEL     x1, "pkCancel:"
        mov     x2, x20
        RECT    (PK_W - 228), 14, 100, 32
        bl      _pk_button
        mov     x21, x0
        mov     w9, #27                         // Escape
        strh    w9, [sp]
        CLS     x0, NSString
        mov     x2, sp
        mov     x3, #1
        MSG     "stringWithCharacters:length:"
        mov     x2, x0
        mov     x0, x21
        MSG     "setKeyEquivalent:"
        NSSTR   x0, "Open"
        SEL     x1, "pkOpen:"
        mov     x2, x20
        RECT    (PK_W - 120), 14, 100, 32
        bl      _pk_button
        mov     x21, x0
        NSSTR   x2, "\r"
        MSG     "setKeyEquivalent:"
        CLS     x0, NSColor
        MSG     "controlAccentColor"
        mov     x2, x0
        mov     x0, x21
        MSG     "setBezelColor:"
9:      LEAVE

// pk_label(NSString *text, NSView *parent, d0-d3 frame)
        .p2align 2
_pk_label:
        ENTER   32
        mov     x19, x0
        mov     x20, x1
        stp     d0, d1, [sp]
        stp     d2, d3, [sp, #16]
        mov     x0, x19
        mov     x1, #13
        mov     x2, #0
        bl      _make_label
        mov     x1, x20
        mov     x2, #8                          // stick to the top
        ldp     d0, d1, [sp]
        ldp     d2, d3, [sp, #16]
        bl      _place
        LEAVE

// NSButton *pk_button(NSString *title, SEL action, NSView *parent, d0-d3)
// (sticks to the right; to the top if it's in the upper half)
        .p2align 2
_pk_button:
        ENTER   32
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        stp     d0, d1, [sp]
        stp     d2, d3, [sp, #16]
        mov     x2, x19
        LOAD    x3, g_pk
        mov     x4, x20
        CLS     x0, NSButton
        MSG     "buttonWithTitle:target:action:"
        mov     x22, x0
        bl      Lpk_place_right
        mov     x0, x22
        LEAVE
// internal (pk_button, pk_symbol_button): x22 into x21 at [sp] (their frame)
Lpk_place_right:
        stp     x29, x30, [sp, #-16]!
        mov     x29, sp
        ldp     d0, d1, [sp, #16]
        ldp     d2, d3, [sp, #32]
        FLOAT   d4, (PK_H / 2)
        mov     x2, #33                         // the right, the bottom
        fcmp    d1, d4
        b.lt    1f
        mov     x2, #9                          // the right, the top
1:      mov     x0, x22
        mov     x1, x21
        bl      _place
        ldp     x29, x30, [sp], #16
        ret

// NSButton *pk_symbol_button(NSString *symbol, NSString *tip, SEL action, NSView *parent, d0-d3)
        .p2align 2
_pk_symbol_button:
        ENTER   32
        mov     x19, x0
        mov     x23, x1
        mov     x20, x2
        mov     x21, x3
        stp     d0, d1, [sp]
        stp     d2, d3, [sp, #16]
        CLS     x0, NSImage
        mov     x2, x19
        mov     x3, x23
        MSG     "imageWithSystemSymbolName:accessibilityDescription:"
        mov     x2, x0
        LOAD    x3, g_pk
        mov     x4, x20
        CLS     x0, NSButton
        MSG     "buttonWithImage:target:action:"
        mov     x22, x0
        mov     x2, x23
        MSG     "setToolTip:"
        bl      Lpk_place_right
        mov     x0, x22
        LEAVE

// ==================================================================== self-test

// u64 pk_test_open()     --pick-test: open the first folder of the top that
// isn't a repository in the tree (it's listed in the background); 0: none
        .p2align 2
_pk_test_open:
        ENTER
        LOAD    x0, g_pk_root
        mov     x2, x0
        LOAD    x0, g_pk_kids
        MSG     "objectForKey:"
        mov     x19, x0
        MSG     "count"
        mov     x20, x0
        mov     x21, #0
1:      cmp     x21, x20
        b.hs    8f
        mov     x0, x19
        mov     x2, x21
        MSG     "objectAtIndex:"
        mov     x22, x0
        add     x21, x21, #1
        LOAD    x0, g_pk_repos
        mov     x2, x22
        MSG     "containsObject:"
        tst     w0, #0xff
        b.ne    1b
        LOAD    x9, g_pk_test_opened            // (once)
        cbnz    x9, 8f
        STORE   x22, g_pk_test_opened
        mov     x0, x22
        bl      _pk_enter
        mov     x0, #1
        LEAVE
8:      mov     x0, #0
        LEAVE

// pk_test_report()     --pick-test: the tree's top and folders, the window
// drawn to a PNG, exit
        .p2align 2
_pk_test_report:
        ENTER   32
        LOAD    x0, g_pk_status
        MSG     "stringValue"
        MSG     "length"
        cbz     x0, 1f
        LOAD    x0, g_pk_status                 // (an error)
        MSG     "stringValue"
        MSG     "UTF8String"
        bl      _puts
1:      LOAD    x0, g_pk_root
        cbz     x0, 3f
        MSG     "UTF8String"
        bl      _puts
        LOAD    x0, g_pk_root
        mov     x2, x0
        LOAD    x0, g_pk_kids
        MSG     "objectForKey:"
        mov     x19, x0
        MSG     "count"
        mov     x20, x0
        mov     x21, #0
2:      cmp     x21, x20
        b.hs    3f
        mov     x0, x19
        mov     x2, x21
        MSG     "objectAtIndex:"
        mov     x22, x0
        MSG     "lastPathComponent"
        MSG     "UTF8String"
        mov     x23, x0
        LOAD    x0, g_pk_repos
        mov     x2, x22
        MSG     "containsObject:"
        tst     w0, #0xff
        CSTR    x1, "  %s\n"
        b.eq    21f
        CSTR    x1, "  %s   git\n"
21:     mov     x0, x1
        str     x23, [sp]
        bl      _printf
        add     x21, x21, #1
        b       2b
3:      LOAD    x19, g_pk_test_opened           // and the folder opened in the tree
        cbz     x19, 31f
        mov     x0, x19
        MSG     "lastPathComponent"
        MSG     "UTF8String"
        str     x0, [sp]
        CSTR    x0, "opened %s:\n"
        bl      _printf
        LOAD    x0, g_pk_kids
        mov     x2, x19
        MSG     "objectForKey:"
        mov     x19, x0
        MSG     "count"
        mov     x20, x0
        mov     x21, #0
32:     cmp     x21, x20
        b.hs    31f
        mov     x0, x19
        mov     x2, x21
        MSG     "objectAtIndex:"
        mov     x22, x0
        MSG     "lastPathComponent"
        MSG     "UTF8String"
        mov     x23, x0
        LOAD    x0, g_pk_repos
        mov     x2, x22
        MSG     "containsObject:"
        tst     w0, #0xff
        CSTR    x1, "    %s\n"
        b.eq    33f
        CSTR    x1, "    %s   git\n"
33:     mov     x0, x1
        str     x23, [sp]
        bl      _printf
        add     x21, x21, #1
        b       32b
31:     LOAD    x0, g_pk_test_png
        cbz     x0, 4f
        bl      _pk_png
4:      mov     x0, #0
        bl      _fflush
        mov     w0, #0
        bl      _exit

// pk_png(const char *path)      the window (title bar and all) as a PNG
        .p2align 2
_pk_png:
        ENTER   32
        mov     x19, x0
        LOAD    x0, g_pk_win
        MSG     "contentView"
        MSG     "superview"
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
        mov     x2, #4                          // PNG
        MSG     "representationUsingType:properties:"
        mov     x21, x0
        mov     x0, x19
        bl      _nsstr_utf8
        mov     x2, x0
        mov     x0, x21
        mov     x3, #1
        MSG     "writeToFile:atomically:"
        LEAVE

// ==================================================================== data

        .section __TEXT,__const
// The listing, on the host (sh -c Lpk_ls sh FOLDER): "p<its real path>",
// then "d<name>" per subfolder ("r<name>": a git repository), NUL-separated.
// FOLDER "~" or "~/x" is in the home folder.
Lpk_ls:
        .ascii  "case $1 in \"~\") set -- \"$HOME\";; \"~/\"*) set -- \"$HOME/${1#\\~/}\";; esac\n"
        .ascii  "cd -- \"$1\" || exit 1\n"
        .ascii  "printf 'p%s\\000' \"$(pwd -P)\"\n"
        .ascii  "for f in *; do [ -d \"$f\" ] || continue\n"
        .ascii  "  if [ -e \"$f/.git\" ]; then printf 'r%s\\000' \"$f\"; else printf 'd%s\\000' \"$f\"; fi\n"
        .asciz  "done\n"

        .data
        .p2align 3
        .globl  g_pk_test, g_pk_test_png
g_pk_test:              .quad 0         // --pick-test HOST[:FOLDER] (C string)
g_pk_test_png:          .quad 0         //   OUT.png
g_pk_test_opened:       .quad 0         //   the folder it opened in the tree
g_pk:                   .quad 0         // the PlumbRemotePicker
g_pk_win:               .quad 0
g_pk_combo:             .quad 0
g_pk_field:             .quad 0
g_pk_outline:           .quad 0
g_pk_status:            .quad 0
g_pk_spin:              .quad 0
g_pk_host:              .quad 0         // NSString: the connected host
g_pk_root:              .quad 0         // NSString: the tree's top folder (real path)
g_pk_kids:              .quad 0         // NSMutableDictionary: folder -> its subfolders
g_pk_items:             .quad 0         // NSMutableDictionary: path -> the one item
g_pk_repos:             .quad 0         // NSMutableSet: folders that are repositories
g_pk_loading:           .quad 0         // NSMutableSet: folders being listed
g_pk_gen:               .quad 0         // the connection's number
g_pk_attr_name:         .quad 0
g_pk_attr_dim:          .quad 0
g_pk_attr_git:          .quad 0
g_pk_folder_icon:       .quad 0         // NSAttributedString: a folder icon

        .subsections_via_symbols
