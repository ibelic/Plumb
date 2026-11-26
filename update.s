// update.s — Plumb updates itself from its GitHub releases.
//
// Check: Plumb > Check for Updates…, and once a day while "Check for Updates
// Automatically" is on (an hourly tick looks at when the last check was). A
// background thread asks GitHub for the latest release (curl; the URL is
// PlumbUpdateURL in Info.plist). A newer version is offered with its release
// notes: Install and Relaunch, Later, or Skip This Version.
//
// Install: a background thread downloads Plumb-<v>.zip and its .sha256 file
// (curl), checks the checksum, unpacks it (ditto) and checks that it's Plumb
// (bundle id, version) with a valid signature (codesign). Then a detached
// shell script waits for Plumb to quit, moves the old app aside, puts the new
// one in its place and opens it; the session brings the tabs back, and the
// new Plumb moves the old one to the Trash. Downloaded by curl, the new app
// has no quarantine flag, so it opens without Gatekeeper's Open Anyway.
//
// Only Plumb.app updates (not ./plumb in its build folder), and only from a
// folder it can write to (not a copy opened where it was downloaded, which
// macOS runs from a read-only place: App Translocation).
//
// Self-test: plumb --update-test FEED_URL (no window: checks FEED_URL,
// installs without asking, doesn't open the new version).

        .include "macros.inc"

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

.macro ZBUF off                         // zero a 24-byte buf at [sp + off]
        stp     xzr, xzr, [sp, #\off]
        str     xzr, [sp, #(\off + 16)]
.endm

.macro ARG idx, text                    // argv[idx] = "text"   (argv at [sp])
        CSTR    x9, "\text"
        str     x9, [sp, #(\idx * 8)]
.endm
.macro ARGR idx, reg
        str     \reg, [sp, #(\idx * 8)]
.endm
.macro ARGEND idx
        str     xzr, [sp, #(\idx * 8)]
.endm

.macro CAT reg, a, b                    // reg = [a stringByAppendingString:b]
        mov     x2, \b                  // (b first: it may be x0; a is never x2)
        mov     x0, \a
        MSG     "stringByAppendingString:"
        mov     \reg, x0
.endm

        .text

// ==================================================================== setup

// upd_register(Class controller)        (before objc_registerClassPair)
        .globl  _upd_register
        .p2align 2
_upd_register:
        ENTER
        mov     x20, x0
        METHOD  "checkForUpdates:", _m_upd_check, "v@:@"
        METHOD  "updToggleAuto:", _m_upd_toggle_auto, "v@:@"
        METHOD  "updTick:", _m_upd_tick, "v@:@"
        METHOD  "updBgCheck:", _m_upd_bg_check, "v@:@"
        METHOD  "updChecked:", _m_upd_checked, "v@:@"
        METHOD  "updBgDownload:", _m_upd_bg_download, "v@:@"
        METHOD  "updDownloaded:", _m_upd_downloaded, "v@:@"
        LEAVE

// upd_menu(NSMenu *appMenu)     Check for Updates…, and the daily check on / off
        .globl  _upd_menu
        .p2align 2
_upd_menu:
        ENTER
        mov     x19, x0
        USTR    "Check for Updates…"
        mov     x2, x0
        mov     x0, x19
        SEL     x3, "checkForUpdates:"
        NSSTR   x4, ""
        MSG     "addItemWithTitle:action:keyEquivalent:"
        mov     x0, x19
        NSSTR   x2, "Check for Updates Automatically"
        SEL     x3, "updToggleAuto:"
        NSSTR   x4, ""
        MSG     "addItemWithTitle:action:keyEquivalent:"
        mov     x20, x0
        STORE   x20, g_upd_auto_item
        bl      _upd_auto
        mov     x2, x0
        mov     x0, x20
        MSG     "setState:"
        LEAVE

// upd_launch()     after launch (not in tests): put away what the last update
// left, and the first daily check in a few seconds
        .globl  _upd_launch
        .p2align 2
_upd_launch:
        ENTER
        bl      _upd_app_path
        cbz     x0, 9f
        bl      _upd_cleanup
        LOAD    x0, g_ctl
        SEL     x2, "updTick:"
        mov     x3, #0
        FLOAT   d0, 5
        MSG     "performSelector:withObject:afterDelay:"
9:      LEAVE

// upd_test_start()     --update-test: check now, as if from the menu
        .globl  _upd_test_start
        .p2align 2
_upd_test_start:
        mov     x0, #1
        b       _upd_check

// upd_cleanup()     the previous version (moved aside by the update) to the
// Trash, where it can still be put back; the rest of the download goes
        .p2align 2
_upd_cleanup:
        ENTER
        bl      _upd_dir
        mov     x19, x0
        CLS     x0, NSFileManager
        MSG     "defaultManager"
        mov     x20, x0
        mov     x0, x19
        NSSTR   x2, "old/Plumb.app"
        MSG     "stringByAppendingPathComponent:"
        mov     x21, x0
        mov     x0, x20
        mov     x2, x21
        MSG     "fileExistsAtPath:"
        tst     w0, #0xff
        b.eq    1f
        CLS     x0, NSURL
        mov     x2, x21
        MSG     "fileURLWithPath:"
        mov     x2, x0
        mov     x0, x20
        mov     x3, #0
        mov     x4, #0
        MSG     "trashItemAtURL:resultingItemURL:error:"
1:      mov     x0, x20
        mov     x2, x19
        mov     x3, #0
        MSG     "removeItemAtPath:error:"
        LEAVE

// NSString *upd_dir()      where updates are downloaded and unpacked
        .p2align 2
_upd_dir:
        ENTER
        bl      _NSTemporaryDirectory
        NSSTR   x2, "plumb-update"
        MSG     "stringByAppendingPathComponent:"
        LEAVE

// ==================================================================== settings, facts

// u64 upd_auto()      daily checks on? (yes, unless turned off)
        .p2align 2
_upd_auto:
        ENTER
        CLS     x0, NSUserDefaults
        MSG     "standardUserDefaults"
        NSSTR   x2, "UpdateAutoCheck"
        MSG     "objectForKey:"
        mov     x9, x0
        mov     x0, #1
        cbz     x9, 9f
        mov     x0, x9
        MSG     "boolValue"
        and     x0, x0, #1
9:      LEAVE

// - updToggleAuto:      the menu item
        .p2align 2
_m_upd_toggle_auto:
        ENTER
        bl      _upd_auto
        eor     x19, x0, #1
        CLS     x0, NSUserDefaults
        MSG     "standardUserDefaults"
        mov     x2, x19
        NSSTR   x3, "UpdateAutoCheck"
        MSG     "setBool:forKey:"
        LOAD    x0, g_upd_auto_item
        mov     x2, x19
        MSG     "setState:"
        LEAVE

// NSString *upd_app_path()     the running Plumb.app, or nil (./plumb)
        .p2align 2
_upd_app_path:
        ENTER
        CLS     x0, NSBundle
        MSG     "mainBundle"
        MSG     "bundlePath"
        mov     x19, x0
        MSG     "pathExtension"
        NSSTR   x2, "app"
        MSG     "isEqualToString:"
        mov     x9, x0
        mov     x0, #0
        tst     w9, #0xff
        b.eq    9f
        mov     x0, x19
9:      LEAVE

// NSString *upd_current()      this Plumb's version
        .p2align 2
_upd_current:
        ENTER
        CLS     x0, NSBundle
        MSG     "mainBundle"
        NSSTR   x2, "CFBundleShortVersionString"
        MSG     "objectForInfoDictionaryKey:"
        cbnz    x0, 9f
        NSSTR   x0, "0"
9:      LEAVE

// NSString *upd_feed()      where GitHub describes the latest release (or nil)
        .p2align 2
_upd_feed:
        ENTER
        LOAD    x0, _g_upd_test
        cbz     x0, 1f
        bl      _nsstr_utf8
        LEAVE
1:      CLS     x0, NSBundle
        MSG     "mainBundle"
        NSSTR   x2, "PlumbUpdateURL"
        MSG     "objectForInfoDictionaryKey:"
        LEAVE

// upd_say(NSString *message, NSString *info or nil, u64 exit_status)
// An alert; in the self-test, a line on stdout and exit.
        .p2align 2
_upd_say:
        ENTER
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        LOAD    x9, _g_upd_test
        cbnz    x9, 1f
        mov     x0, x19
        mov     x1, x20
        bl      _show_alert
        LEAVE
1:      mov     x0, x19
        MSG     "UTF8String"
        bl      _puts
        cbz     x20, 2f
        mov     x0, x20
        MSG     "UTF8String"
        bl      _puts
2:      mov     x0, #0
        bl      _fflush
        mov     w0, w21
        bl      _exit

// ==================================================================== checking

// - updTick:      every hour: is a daily check due?
        .p2align 2
_m_upd_tick:
        ENTER   16
        LOAD    x0, g_ctl
        SEL     x2, "updTick:"
        mov     x3, #0
        FLOAT   d0, 3600
        MSG     "performSelector:withObject:afterDelay:"
        bl      _upd_auto
        cbz     x0, 9f
        CLS     x0, NSUserDefaults
        MSG     "standardUserDefaults"
        NSSTR   x2, "UpdateLastCheck"
        MSG     "doubleForKey:"
        str     d0, [sp]
        bl      _CFAbsoluteTimeGetCurrent
        ldr     d1, [sp]
        fsub    d0, d0, d1
        ADDR    x9, Lday
        ldr     d1, [x9]
        fcmp    d0, d1
        b.lt    9f
        mov     x0, #0
        bl      _upd_check
9:      LEAVE

// - checkForUpdates:      the menu item
        .p2align 2
_m_upd_check:
        mov     x0, #1
        b       _upd_check

// upd_check(u64 manual)     ask GitHub (in the background). A manual check
// also says when there's nothing new, or what went wrong.
        .p2align 2
_upd_check:
        ENTER
        mov     x19, x0
        LOAD    x9, g_upd_busy
        cbz     x9, 1f
        cbz     x19, 9f
        bl      _NSBeep                         // a check or download is running
        b       9f
1:      bl      _upd_feed
        mov     x20, x0
        cbnz    x20, 2f
        cbz     x19, 9f
        USTR    "Updates aren't set up for this copy of Plumb."
        mov     x1, #0
        mov     x2, #1
        bl      _upd_say
        b       9f
2:      mov     x9, #1
        STORE   x9, g_upd_busy
        STORE   x19, g_upd_manual
        LOAD    x0, g_ctl
        SEL     x2, "updBgCheck:"
        mov     x3, x20
        MSG     "performSelectorInBackground:withObject:"
9:      LEAVE

// - updBgCheck:(NSString *url)     background: curl the latest release
// -> updChecked: [status, JSON data]
        .p2align 2
_m_upd_bg_check:
        ENTER   96                              // argv [sp]   output [sp + 64]
        mov     x19, x2
        bl      _objc_autoreleasePoolPush
        mov     x20, x0
        ZBUF    64
        mov     x0, x19
        MSG     "UTF8String"
        mov     x21, x0
        ARG     0, "curl"
        ARG     1, "-fsSL"
        ARG     2, "--max-time"
        ARG     3, "20"
        ARG     4, "-H"
        ARG     5, "Accept: application/vnd.github+json"
        ARGR    6, x21
        ARGEND  7
        mov     x0, #0
        mov     x1, sp
        add     x2, sp, #64
        mov     x3, #0
        bl      _git_run_in
        mov     x22, x0
        CLS     x0, NSNumber
        mov     x2, x22
        MSG     "numberWithLongLong:"
        str     x0, [sp]
        CLS     x0, NSData
        ldp     x2, x3, [sp, #64]
        MSG     "dataWithBytes:length:"
        str     x0, [sp, #8]
        CLS     x0, NSArray
        mov     x2, sp
        mov     x3, #2
        MSG     "arrayWithObjects:count:"
        mov     x3, x0
        LOAD    x0, g_ctl
        SEL     x2, "updChecked:"
        mov     x4, #0
        MSG     "performSelectorOnMainThread:withObject:waitUntilDone:"
        add     x0, sp, #64
        bl      _buf_free
        mov     x0, x20
        bl      _objc_autoreleasePoolPop
        LEAVE

// - updChecked:(NSArray *)[status, data]     main thread: newer than this one?
        .p2align 2
_m_upd_checked:
        ENTER   16
        mov     x19, x2
        STORE   xzr, g_upd_busy
        mov     x0, x19
        mov     x2, #0
        MSG     "objectAtIndex:"
        MSG     "longLongValue"
        cbnz    x0, Lck_fail
        mov     x0, x19
        mov     x2, #1
        MSG     "objectAtIndex:"
        mov     x2, x0
        CLS     x0, NSJSONSerialization
        mov     x3, #0
        mov     x4, #0
        MSG     "JSONObjectWithData:options:error:"
        mov     x20, x0                         // the release
        cbz     x20, Lck_fail
        CLS     x2, NSDictionary
        MSG     "isKindOfClass:"
        tst     w0, #0xff
        b.eq    Lck_fail
        mov     x0, x20
        NSSTR   x2, "tag_name"
        bl      Lck_string
        mov     x21, x0
        cbz     x21, Lck_fail
        mov     x0, x21                         // "v0.3.0" -> "0.3.0"
        NSSTR   x2, "v"
        MSG     "hasPrefix:"
        tst     w0, #0xff
        b.eq    1f
        mov     x0, x21
        mov     x2, #1
        MSG     "substringFromIndex:"
        mov     x21, x0
1:      LOAD    x9, _g_upd_test                 // (the self-test keeps out of the settings)
        cbnz    x9, 2f
        bl      _CFAbsoluteTimeGetCurrent       // checked: the next one in a day
        str     d0, [sp]
        CLS     x0, NSUserDefaults
        MSG     "standardUserDefaults"
        ldr     d0, [sp]
        NSSTR   x2, "UpdateLastCheck"
        MSG     "setDouble:forKey:"
2:      bl      _upd_current
        mov     x22, x0
        mov     x0, x21
        mov     x2, x22
        mov     x3, #64                         // NSNumericSearch: 0.10 comes after 0.9
        MSG     "compare:options:"
        cmp     x0, #1                          // NSOrderedDescending: newer
        b.eq    3f
        LOAD    x9, g_upd_manual                // nothing new
        cbz     x9, Lck_done
        NSSTR   x0, "Version "
        CAT     x23, x0, x22
        USTR    " is the newest."
        CAT     x1, x23, x0
        USTR    "Plumb is up to date."
        mov     x2, #0
        bl      _upd_say
        b       Lck_done
3:      LOAD    x9, g_upd_manual                // skipped (by an automatic check)?
        cbnz    x9, 4f
        CLS     x0, NSUserDefaults
        MSG     "standardUserDefaults"
        NSSTR   x2, "UpdateSkipVersion"
        MSG     "stringForKey:"
        mov     x2, x21
        MSG     "isEqualToString:"
        tst     w0, #0xff
        b.ne    Lck_done
4:      NSSTR   x0, "Plumb-"                    // its assets: Plumb-<v>.zip (+ .sha256)
        CAT     x23, x0, x21
        NSSTR   x2, ".zip"
        CAT     x23, x23, x2
        NSSTR   x2, ".sha256"
        CAT     x24, x23, x2
        mov     x25, #0                         // zip URL
        mov     x26, #0                         // checksum URL
        mov     x0, x20
        NSSTR   x2, "assets"
        MSG     "objectForKey:"
        mov     x27, x0
        cbz     x27, 6f
        CLS     x2, NSArray
        MSG     "isKindOfClass:"
        tst     w0, #0xff
        b.eq    6f
        mov     x0, x27
        MSG     "count"
        mov     x28, x0
5:      cbz     x28, 6f
        sub     x28, x28, #1
        mov     x0, x27
        mov     x2, x28
        MSG     "objectAtIndex:"
        str     x0, [sp]
        CLS     x2, NSDictionary
        MSG     "isKindOfClass:"
        tst     w0, #0xff
        b.eq    5b
        ldr     x0, [sp]
        NSSTR   x2, "name"
        MSG     "objectForKey:"
        str     x0, [sp, #8]
        mov     x2, x23
        MSG     "isEqual:"
        tst     w0, #0xff
        b.eq    51f
        ldr     x0, [sp]
        NSSTR   x2, "browser_download_url"
        bl      Lck_string
        mov     x25, x0
51:     ldr     x0, [sp, #8]
        mov     x2, x24
        MSG     "isEqual:"
        tst     w0, #0xff
        b.eq    5b
        ldr     x0, [sp]
        NSSTR   x2, "browser_download_url"
        bl      Lck_string
        mov     x26, x0
        b       5b
6:      mov     x0, x20                         // its page and notes
        NSSTR   x2, "html_url"
        bl      Lck_string
        mov     x4, x0
        str     x4, [sp]
        mov     x0, x20
        NSSTR   x2, "body"
        bl      Lck_string
        mov     x5, x0
        ldr     x4, [sp]
        mov     x0, x21
        mov     x1, x22
        mov     x2, x25
        mov     x3, x26
        bl      _upd_offer
Lck_done:
        LEAVE
Lck_fail:
        LOAD    x9, g_upd_manual
        cbz     x9, Lck_done
        USTR    "GitHub didn't answer. Check the internet connection and try again."
        mov     x19, x0
        USTR    "Couldn't check for updates."
        mov     x1, x19
        mov     x2, #1
        bl      _upd_say
        b       Lck_done
// internal: x0 = dictionary, x2 = key -> x0 = its NSString value, or 0
Lck_string:
        stp     x29, x30, [sp, #-16]!
        mov     x29, sp
        MSG     "objectForKey:"
        cbz     x0, 1f
        stp     x0, xzr, [sp, #-16]!
        CLS     x2, NSString
        MSG     "isKindOfClass:"
        tst     w0, #0xff
        ldp     x0, xzr, [sp], #16
        b.ne    1f
        mov     x0, #0
1:      ldp     x29, x30, [sp], #16
        ret

// upd_offer(NSString *version, NSString *current, NSString *zipURL,
//           NSString *checksumURL, NSString *page, NSString *notes)
// "Plumb 0.3.0 is available": Install and Relaunch, Later, Skip This Version
        .p2align 2
_upd_offer:
        ENTER
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        mov     x23, x4
        mov     x24, x5
        LOAD    x9, _g_upd_test                 // self-test: install, no questions
        cbz     x9, 1f
        cbz     x21, Lof_nopkg
        cbz     x22, Lof_nopkg
        mov     x0, x19
        mov     x1, x21
        mov     x2, x22
        bl      _upd_install
        LEAVE
1:      CLS     x0, NSAlert
        MSG     "new"
        mov     x25, x0
        NSSTR   x0, "Plumb "
        CAT     x26, x0, x19
        NSSTR   x2, " is available"
        CAT     x2, x26, x2
        mov     x0, x25
        MSG     "setMessageText:"
        cbz     x21, Lof_page
        cbz     x22, Lof_page
        NSSTR   x0, "You have "
        CAT     x26, x0, x20
        USTR    ". Plumb downloads the new version, then quits and opens it; your tabs stay as they are."
        CAT     x2, x26, x0
        mov     x0, x25
        MSG     "setInformativeText:"
        mov     x0, x24                         // the release notes
        bl      _upd_notes_view
        cbz     x0, 2f
        mov     x2, x0
        mov     x0, x25
        MSG     "setAccessoryView:"
2:      mov     x0, x25
        NSSTR   x2, "Install and Relaunch"
        MSG     "addButtonWithTitle:"
        mov     x0, x25
        NSSTR   x2, "Later"
        MSG     "addButtonWithTitle:"
        mov     x0, x25
        NSSTR   x2, "Skip This Version"
        MSG     "addButtonWithTitle:"
        mov     x0, x25
        MSG     "runModal"
        mov     x26, x0
        MSGTO   x25, "release"
        cmp     x26, #1000
        b.ne    3f
        mov     x0, x19
        mov     x1, x21
        mov     x2, x22
        bl      _upd_install
        LEAVE
3:      cmp     x26, #1002
        b.ne    9f
        CLS     x0, NSUserDefaults              // don't offer this one again
        MSG     "standardUserDefaults"
        mov     x2, x19
        NSSTR   x3, "UpdateSkipVersion"
        MSG     "setObject:forKey:"
9:      LEAVE
Lof_page:                                       // no update package: the release page
        mov     x0, x25
        NSSTR   x2, "This release has no update package. You can download it from its release page."
        MSG     "setInformativeText:"
        mov     x0, x25
        NSSTR   x2, "Open Release Page"
        MSG     "addButtonWithTitle:"
        mov     x0, x25
        NSSTR   x2, "Later"
        MSG     "addButtonWithTitle:"
        mov     x0, x25
        MSG     "runModal"
        mov     x26, x0
        MSGTO   x25, "release"
        cmp     x26, #1000
        b.ne    9b
        cbz     x23, 9b
        CLS     x0, NSURL
        mov     x2, x23
        MSG     "URLWithString:"
        cbz     x0, 9b
        mov     x2, x0
        CLS     x0, NSWorkspace
        MSG     "sharedWorkspace"
        MSG     "openURL:"
        b       9b
Lof_nopkg:
        USTR    "The latest release has no update package (Plumb-<version>.zip and .sha256)."
        mov     x1, #0
        mov     x2, #1
        bl      _upd_say
        LEAVE

// NSScrollView *upd_notes_view(NSString *notes or nil)     the release notes
// (without the install instructions after "---"), rendered; nil if none
        .p2align 2
_upd_notes_view:
        ENTER
        mov     x19, x0
        cbz     x19, 8f
        CLS     x2, NSString
        MSG     "isKindOfClass:"
        tst     w0, #0xff
        b.eq    8f
        mov     x0, x19
        NSSTR   x2, "\n---"
        MSG     "rangeOfString:"
        mov     x9, #0x7fffffffffffffff         // NSNotFound
        cmp     x0, x9
        b.eq    1f
        mov     x2, x0
        mov     x0, x19
        MSG     "substringToIndex:"
        mov     x19, x0
1:      CLS     x0, NSCharacterSet
        MSG     "whitespaceAndNewlineCharacterSet"
        mov     x2, x0
        mov     x0, x19
        MSG     "stringByTrimmingCharactersInSet:"
        mov     x19, x0
        MSG     "length"
        cbz     x0, 8f
        mov     x0, x19
        MSG     "UTF8String"
        mov     x20, x0
        bl      _strlen
        mov     x1, x0
        mov     x0, x20
        NSSTR   x2, "/"
        bl      _md_attributed
        mov     x20, x0
        CLS     x0, NSTextView
        MSG     "scrollableTextView"
        mov     x21, x0
        RECT    0, 0, 440, 200
        MSG     "setFrame:"
        mov     x0, x21
        mov     x2, #2                          // NSBezelBorder
        MSG     "setBorderType:"
        mov     x0, x21
        MSG     "documentView"
        mov     x22, x0
        mov     x2, #0
        MSG     "setEditable:"
        mov     x0, x22
        SIZE    4, 6
        MSG     "setTextContainerInset:"
        mov     x0, x22
        MSG     "textStorage"
        mov     x2, x20
        MSG     "setAttributedString:"
        mov     x0, x21
        LEAVE
8:      mov     x0, #0
        LEAVE

// ==================================================================== installing

// upd_install(NSString *version, NSString *zipURL, NSString *checksumURL)
// Can it be replaced? Then download and check it in the background.
        .p2align 2
_upd_install:
        ENTER
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        bl      _upd_app_path
        mov     x22, x0
        cbnz    x22, 1f
        USTR    "This copy of Plumb isn't an app, so it can't update itself."
        mov     x1, #0
        mov     x2, #1
        bl      _upd_say
        LEAVE
1:      mov     x0, x22                         // opened where it was downloaded
        NSSTR   x2, "/AppTranslocation/"
        MSG     "containsString:"
        tst     w0, #0xff
        b.eq    2f
        USTR    "macOS runs this copy from a temporary read-only place, because it was opened where it was downloaded. Drag Plumb to the Applications folder, open it from there and update again."
        mov     x1, x0
        USTR    "Move Plumb to Applications first."
        mov     x2, #1
        bl      _upd_say
        LEAVE
2:      CLS     x0, NSFileManager               // a folder this user can change
        MSG     "defaultManager"
        mov     x23, x0
        mov     x0, x22
        MSG     "stringByDeletingLastPathComponent"
        mov     x24, x0
        mov     x2, x24
        mov     x0, x23
        MSG     "isWritableFileAtPath:"
        tst     w0, #0xff
        b.ne    3f
        USTR    "Your user can't change apps in "
        CAT     x24, x0, x24
        USTR    ". Download the new version from its release page instead."
        CAT     x1, x24, x0
        USTR    "Plumb can't update itself there."
        mov     x2, #1
        bl      _upd_say
        LEAVE
3:      LOAD    x9, g_busy                      // a commit / push first
        cbz     x9, 4f
        USTR    "Update again when it's done."
        mov     x1, x0
        USTR    "Plumb is committing or pushing."
        mov     x2, #1
        bl      _upd_say
        LEAVE
4:      mov     x9, #1
        STORE   x9, g_upd_busy
        USTR    "Downloading Plumb "            // shown under the window title
        CAT     x24, x0, x19
        USTR    "…"
        CAT     x2, x24, x0
        LOAD    x0, g_window
        MSG     "setSubtitle:"
        stp     x20, x21, [sp, #-32]!           // [zip, checksum, version, bundle id]
        str     x19, [sp, #16]
        CLS     x0, NSBundle
        MSG     "mainBundle"
        MSG     "bundleIdentifier"
        str     x0, [sp, #24]
        CLS     x0, NSArray
        mov     x2, sp
        mov     x3, #4
        MSG     "arrayWithObjects:count:"
        add     sp, sp, #32
        mov     x3, x0
        LOAD    x0, g_ctl
        SEL     x2, "updBgDownload:"
        MSG     "performSelectorInBackground:withObject:"
        LEAVE

// - updBgDownload:(NSArray *)[zip URL, checksum URL, version, bundle id]
// background: download, check, unpack -> updDownloaded: [0, new app] or [1, why]
        .p2align 2
_m_upd_bg_download:
        ENTER   112                             // argv [sp]   output [sp + 80]
        mov     x19, x2
        bl      _objc_autoreleasePoolPush
        mov     x20, x0
        ZBUF    80
        bl      _upd_dir                        // a fresh folder
        mov     x21, x0
        CLS     x0, NSFileManager
        MSG     "defaultManager"
        mov     x22, x0
        mov     x2, x21
        mov     x3, #0
        MSG     "removeItemAtPath:error:"
        mov     x0, x22
        mov     x2, x21
        mov     x3, #1
        mov     x4, #0
        mov     x5, #0
        MSG     "createDirectoryAtPath:withIntermediateDirectories:attributes:error:"
        mov     x0, x21
        NSSTR   x2, "Plumb.zip"
        MSG     "stringByAppendingPathComponent:"
        MSG     "fileSystemRepresentation"
        mov     x23, x0                         // the zip
        mov     x0, x21
        NSSTR   x2, "Plumb.zip.sha256"
        MSG     "stringByAppendingPathComponent:"
        mov     x24, x0                         // its checksum (NSString)
        mov     x0, x19
        mov     x2, #0
        MSG     "objectAtIndex:"
        MSG     "UTF8String"
        mov     x25, x0
        ARG     0, "curl"                       // the zip
        ARG     1, "-fsSL"
        ARG     2, "--max-time"
        ARG     3, "600"
        ARG     4, "-o"
        ARGR    5, x23
        ARGR    6, x25
        ARGEND  7
        bl      Ldl_run
        cbnz    x0, Ldl_fail_get
        mov     x0, x19                         // its checksum
        mov     x2, #1
        MSG     "objectAtIndex:"
        MSG     "UTF8String"
        mov     x25, x0
        mov     x0, x24
        MSG     "fileSystemRepresentation"
        ARG     0, "curl"
        ARG     1, "-fsSL"
        ARG     2, "--max-time"
        ARG     3, "60"
        ARG     4, "-o"
        ARGR    5, x0
        ARGR    6, x25
        ARGEND  7
        bl      Ldl_run
        cbnz    x0, Ldl_fail_get
        ARG     0, "shasum"                     // do they match?
        ARG     1, "-a"
        ARG     2, "256"
        ARGR    3, x23
        ARGEND  4
        bl      Ldl_run
        cbnz    x0, Ldl_fail_sum
        ldr     x9, [sp, #88]
        cmp     x9, #64
        b.lo    Ldl_fail_sum
        ldr     x0, [sp, #80]
        mov     x1, #64
        bl      _nsstr_bytes
        mov     x25, x0                         // the zip's checksum
        CLS     x0, NSString
        mov     x2, x24
        mov     x3, #4
        mov     x4, #0
        MSG     "stringWithContentsOfFile:encoding:error:"
        cbz     x0, Ldl_fail_sum
        mov     x26, x0
        MSG     "length"
        cmp     x0, #64
        b.lo    Ldl_fail_sum
        mov     x0, x26
        mov     x2, #64
        MSG     "substringToIndex:"
        mov     x2, x25
        MSG     "caseInsensitiveCompare:"
        cbnz    x0, Ldl_fail_sum
        mov     x0, x21                         // unpack it
        NSSTR   x2, "new"
        MSG     "stringByAppendingPathComponent:"
        mov     x25, x0
        MSG     "fileSystemRepresentation"
        ARG     0, "ditto"
        ARG     1, "-x"
        ARG     2, "-k"
        ARGR    3, x23
        ARGR    4, x0
        ARGEND  5
        bl      Ldl_run
        cbnz    x0, Ldl_fail_unpack
        mov     x0, x25                         // Plumb, the version offered?
        NSSTR   x2, "Plumb.app"
        MSG     "stringByAppendingPathComponent:"
        mov     x25, x0                         // the new app
        CLS     x0, NSBundle
        mov     x2, x25
        MSG     "bundleWithPath:"
        mov     x26, x0
        cbz     x26, Ldl_fail_what
        MSG     "bundleIdentifier"
        mov     x27, x0
        mov     x0, x19
        mov     x2, #3
        MSG     "objectAtIndex:"
        mov     x2, x0
        mov     x0, x27
        MSG     "isEqual:"
        tst     w0, #0xff
        b.eq    Ldl_fail_what
        mov     x0, x26
        NSSTR   x2, "CFBundleShortVersionString"
        MSG     "objectForInfoDictionaryKey:"
        mov     x27, x0
        mov     x0, x19
        mov     x2, #2
        MSG     "objectAtIndex:"
        mov     x2, x0
        mov     x0, x27
        MSG     "isEqual:"
        tst     w0, #0xff
        b.eq    Ldl_fail_what
        mov     x0, x25                         // and its signature
        MSG     "fileSystemRepresentation"
        ARG     0, "codesign"
        ARG     1, "--verify"
        ARG     2, "--deep"
        ARG     3, "--strict"
        ARGR    4, x0
        ARGEND  5
        bl      Ldl_run
        cbnz    x0, Ldl_fail_sign
        mov     x26, #0
        b       Ldl_done
Ldl_fail_get:
        USTR    "The download failed. Check the internet connection and try again."
        b       Ldl_fail
Ldl_fail_sum:
        USTR    "The download is damaged: its checksum doesn't match. Try again."
        b       Ldl_fail
Ldl_fail_unpack:
        USTR    "The download couldn't be unpacked."
        b       Ldl_fail
Ldl_fail_what:
        USTR    "The download isn't the version of Plumb that was offered."
        b       Ldl_fail
Ldl_fail_sign:
        USTR    "The new version's code signature isn't valid."
Ldl_fail:
        mov     x25, x0                         // the reason instead of the app
        mov     x26, #1
Ldl_done:
        CLS     x0, NSNumber
        mov     x2, x26
        MSG     "numberWithLongLong:"
        str     x0, [sp]
        str     x25, [sp, #8]
        CLS     x0, NSArray
        mov     x2, sp
        mov     x3, #2
        MSG     "arrayWithObjects:count:"
        mov     x3, x0
        LOAD    x0, g_ctl
        SEL     x2, "updDownloaded:"
        mov     x4, #0
        MSG     "performSelectorOnMainThread:withObject:waitUntilDone:"
        add     x0, sp, #80
        bl      _buf_free
        mov     x0, x20
        bl      _objc_autoreleasePoolPop
        LEAVE
// internal: run argv at the caller's [sp] (output into its [sp + 80]) -> x0 = status
Ldl_run:
        stp     x29, x30, [sp, #-16]!
        mov     x29, sp
        add     x0, sp, #(16 + 80)
        bl      _buf_clear
        mov     x0, #0
        add     x1, sp, #16
        add     x2, sp, #(16 + 80)
        mov     x3, #1
        bl      _git_run_in
        ldp     x29, x30, [sp], #16
        ret

// - updDownloaded:(NSArray *)[0, new app path] or [1, reason]      main thread:
// unsaved edits first, then the helper, then quit (it opens the new version)
        .p2align 2
_m_upd_downloaded:
        ENTER
        mov     x19, x2
        STORE   xzr, g_upd_busy
        LOAD    x0, g_window
        NSSTR   x2, ""
        MSG     "setSubtitle:"
        mov     x0, x19
        mov     x2, #1
        MSG     "objectAtIndex:"
        mov     x20, x0
        mov     x0, x19
        mov     x2, #0
        MSG     "objectAtIndex:"
        MSG     "longLongValue"
        cbz     x0, 1f
        USTR    "Couldn't update Plumb."
        mov     x1, x20
        mov     x2, #1
        bl      _upd_say
        LEAVE
1:      LOAD    x9, _g_upd_test
        cbnz    x9, 2f
        bl      _ex_confirm_all                 // unsaved edits: saved, dropped or cancel
        cbz     x0, 9f
        LOAD    x9, g_busy
        cbz     x9, 2f
        bl      _NSBeep
        b       9f
2:      bl      _upd_app_path
        mov     x1, x20
        bl      _upd_spawn_helper
        cbz     x0, 3f
        USTR    "Couldn't start the update."
        mov     x1, #0
        mov     x2, #1
        bl      _upd_say
        b       9f
3:      LOAD    x9, _g_upd_test
        cbz     x9, 4f
        CSTR    x0, "plumb: update downloaded and checked, installing"
        bl      _puts
        mov     x0, #0
        bl      _fflush
4:      CLS     x0, NSApplication
        MSG     "sharedApplication"
        mov     x2, #0
        MSG     "terminate:"
9:      LEAVE

// i64 upd_spawn_helper(NSString *app, NSString *newApp)     0 = started
// /bin/sh -c Lhelper plumb-update PID APP NEW BACKUP [no-open]
        .p2align 2
_upd_spawn_helper:
        ENTER   128                             // argv [sp]   pid text [sp + 88]
        mov     x19, x0
        mov     x20, x1
        ZBUF    88
        bl      _getpid
        mov     x1, x0
        add     x0, sp, #88
        bl      _buf_put_dec
        add     x0, sp, #88
        bl      _buf_terminate
        mov     x0, x19
        MSG     "fileSystemRepresentation"
        mov     x21, x0
        mov     x0, x20
        MSG     "fileSystemRepresentation"
        mov     x22, x0
        bl      _upd_dir
        NSSTR   x2, "old/Plumb.app"
        MSG     "stringByAppendingPathComponent:"
        MSG     "fileSystemRepresentation"
        mov     x23, x0
        CSTR    x24, ""
        LOAD    x9, _g_upd_test                 // self-test: don't open it
        cbz     x9, 1f
        CSTR    x24, "1"
1:      ARG     0, "/bin/sh"
        ARG     1, "-c"
        ADDR    x9, Lhelper
        ARGR    2, x9
        ARG     3, "plumb-update"
        ldr     x9, [sp, #88]
        ARGR    4, x9
        ARGR    5, x21
        ARGR    6, x22
        ARGR    7, x23
        ARGR    8, x24
        ARGEND  9
        mov     x0, sp
        bl      _upd_spawn
        mov     x19, x0
        add     x0, sp, #88
        bl      _buf_free
        mov     x0, x19
        LEAVE

// i64 upd_spawn(char **argv)     start argv[0] (a full path) on its own: its own
// session, no inherited files, /dev/null for input and output; not waited for
        .p2align 2
_upd_spawn:
        ENTER   32                              // [sp] pid  [sp + 8] file actions  [sp + 16] attributes
        mov     x19, x0
        add     x0, sp, #8
        bl      _posix_spawn_file_actions_init
        add     x0, sp, #8
        mov     w1, #0
        CSTR    x2, "/dev/null"
        mov     w3, #0                          // O_RDONLY
        mov     w4, #0
        bl      _posix_spawn_file_actions_addopen
        add     x0, sp, #8
        mov     w1, #1
        CSTR    x2, "/dev/null"
        mov     w3, #1                          // O_WRONLY
        mov     w4, #0
        bl      _posix_spawn_file_actions_addopen
        add     x0, sp, #8
        mov     w1, #2
        CSTR    x2, "/dev/null"
        mov     w3, #1
        mov     w4, #0
        bl      _posix_spawn_file_actions_addopen
        add     x0, sp, #16
        bl      _posix_spawnattr_init
        add     x0, sp, #16
        mov     w1, #0x4400                     // POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT
        bl      _posix_spawnattr_setflags
        bl      __NSGetEnviron
        ldr     x5, [x0]
        mov     x0, sp
        ldr     x1, [x19]
        add     x2, sp, #8
        add     x3, sp, #16
        mov     x4, x19
        bl      _posix_spawn
        mov     x20, x0
        add     x0, sp, #16
        bl      _posix_spawnattr_destroy
        add     x0, sp, #8
        bl      _posix_spawn_file_actions_destroy
        mov     x0, x20
        LEAVE

// ==================================================================== data

        .section __TEXT,__const
        .p2align 3
Lday:   .double 86400.0                         // seconds between automatic checks

// The helper: wait (up to a minute) for Plumb to quit, move it aside (the new
// Plumb puts it in the Trash), put the new one in its place (or the old one
// back), open it.
Lhelper:
        .ascii  "pid=$1 app=$2 new=$3 backup=$4 noopen=$5\n"
        .ascii  "n=0\n"
        .ascii  "while kill -0 \"$pid\" 2>/dev/null; do\n"
        .ascii  "  n=$((n + 1)); [ \"$n\" -gt 600 ] && exit 1\n"
        .ascii  "  sleep 0.1\n"
        .ascii  "done\n"
        .ascii  "rm -rf \"$backup\"; mkdir -p \"${backup%/*}\"\n"
        .ascii  "mv \"$app\" \"$backup\" || exit 1\n"
        .ascii  "mv \"$new\" \"$app\" || mv \"$backup\" \"$app\"\n"
        .asciz  "[ -n \"$noopen\" ] || open \"$app\"\n"

        .data
        .p2align 3
        .globl  _g_upd_test
_g_upd_test:            .quad 0         // --update-test FEED_URL (C string)
g_upd_busy:             .quad 0         // a check or download is running
g_upd_manual:           .quad 0         // the running check came from the menu
g_upd_auto_item:        .quad 0         // Check for Updates Automatically

        .subsections_via_symbols
