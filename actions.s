// actions.s — the GitHub Actions panel: workflow runs of the current branch,
// like VS Code's "GitHub Actions" view.
//
//   GITHUB ACTIONS                       ↻
//   ⌄ ◉ Deploy #16
//     ⌄ ◉ build-and-push
//         ✓ Set up job
//         ◉ Build and push image
//   › ✓ CI #16   v1.6.2 Business trips…
//   › ⊘ Deploy #15
//   › ✕ CI #15   v1.6.1 Business trips…
//
// Data comes from the GitHub CLI, started like git (posix_spawnp, no shell):
//   gh run list --branch B --json ...      the runs
//   gh run view ID --json jobs             jobs and steps of one run
//   gh run view [--job] ID --log           a finished job's / run's log
// gh does the authentication (`gh auth login`) and finds the repository
// from the remotes. Every gh call runs on a background thread; results come
// back to the main thread as NSData and are parsed with NSJSONSerialization.
//
// Tree items are PlumbNode objects: a runtime-built NSObject subclass with
// a small struct after the isa (N_* below). Nodes are cached by GitHub id and
// updated in place, so the outline keeps expansion and selection across
// reloads. They are never freed (a few hundred bytes per run seen).
//
// Selecting an item shows it on the right: a finished job's / run's log
// (ghlog.s + diff.s rendering), or a live list of jobs and steps while it
// runs. Double-click opens it on github.com.
//
// Polling: every 5 s while a run is queued or in progress (and for a minute
// after a push), otherwise every 60 s.

        .include "macros.inc"
        .include "theme.inc"

.equ N_INFO,    0       // NSDictionary from gh's JSON              (retained)
.equ N_KIDS,    8       // NSArray of child nodes; nil = not loaded (retained)
.equ N_KIND,   16       // 0 run, 1 job, 2 step, 3 "Loading…" placeholder
.equ N_PARENT, 24       // parent node (not retained: nodes live forever)
.equ N_TITLE,  32       // NSAttributedString shown in the outline  (retained)
.equ N_NAME,   40       // "CI #16" / job name / step name          (retained)
.equ N_STATE,  48       // ST_*
.equ N_FINAL,  56       // run: its jobs were loaded after it had finished
.equ N_ID,     64       // NSNumber databaseId (runs, jobs)         (retained)
.equ N_PH,     72       // run: its placeholder child
.equ N_SIZE,   80

.equ ST_OK,      0
.equ ST_FAIL,    1      // failure, timed_out, startup_failure
.equ ST_CANCEL,  2
.equ ST_SKIP,    3
.equ ST_RUN,     4      // ST_RUN and ST_QUEUE must stay adjacent ("active")
.equ ST_QUEUE,   5      // queued, waiting, pending, requested
.equ ST_ATTN,    6      // action_required
.equ ST_NEUTRAL, 7
.equ ST_COUNT,   8

.equ POLL_ACTIVE, 5     // seconds
.equ POLL_IDLE,  60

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

.macro FLD reg, obj                     // reg = &node fields (clobbers x16)
        LOAD    x16, g_ac_isz
        add     \reg, \obj, x16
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

.macro ISSTR var, text, state           // [@"text" isEqualToString:var] -> return state
        NSSTR   x0, "\text"
        mov     x2, \var
        MSG     "isEqualToString:"
        mov     x9, #\state
        tst     w0, #0xff
        b.ne    Lst_ret
.endm

.macro ICON st, name, col, filled
        NSSTR   x0, "\name"
        mov     x1, #\col
        mov     x2, #\filled
        mov     x3, #\st
        bl      _ac_icon
.endm

        .text

// ==================================================================== gh

// i64 gh_runs(const char *branch, buf *out)
        .p2align 2
_gh_runs:
        ENTER   96
        mov     x19, x0
        mov     x20, x1
        ARG     0, "gh"
        ARG     1, "run"
        ARG     2, "list"
        ARG     3, "--branch"
        ARGR    4, x19
        ARG     5, "--limit"
        ARG     6, "25"
        ARG     7, "--json"
        ARG     8, "databaseId,number,workflowName,displayTitle,status,conclusion,url,event"
        ARGEND  9
        mov     x0, sp
        mov     x1, x20
        mov     x2, #1                          // stderr too: it explains failures
        bl      _git_run
        LEAVE

// i64 gh_jobs(const char *run_id, buf *out)
        .p2align 2
_gh_jobs:
        ENTER   64
        mov     x19, x0
        mov     x20, x1
        ARG     0, "gh"
        ARG     1, "run"
        ARG     2, "view"
        ARGR    3, x19
        ARG     4, "--json"
        ARG     5, "jobs"
        ARGEND  6
        mov     x0, sp
        mov     x1, x20
        mov     x2, #1
        bl      _git_run
        LEAVE

// i64 gh_log(u64 kind, const char *id, buf *out)     kind 0 run, 1 job
        .p2align 2
_gh_log:
        ENTER   64
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        ARG     0, "gh"
        ARG     1, "run"
        ARG     2, "view"
        cbz     x19, 1f
        ARG     3, "--job"
        ARGR    4, x20
        ARG     5, "--log"
        ARGEND  6
        b       2f
1:      ARGR    3, x20
        ARG     4, "--log"
        ARGEND  5
2:      mov     x0, sp
        mov     x1, x21
        mov     x2, #1
        bl      _git_run
        LEAVE

// NSData *ac_json_data(const buf *b, u8 open, u8 close, i64 status)
// The JSON part of gh's output (first `open` .. last `close`); on failure
// the whole output (the error text).
        .p2align 2
_ac_json_data:
        ENTER
        mov     x19, x0
        mov     w20, w1
        mov     w21, w2
        ldp     x22, x23, [x19]
        cbnz    x3, Ljd_all
        cbz     x22, Ljd_empty
        mov     x0, x22
        mov     w1, w20
        mov     x2, x23
        bl      _memchr
        cbz     x0, Ljd_empty
        mov     x24, x0
        add     x25, x22, x23
1:      cmp     x25, x24
        b.ls    Ljd_empty
        sub     x25, x25, #1
        ldrb    w9, [x25]
        cmp     w9, w21
        b.ne    1b
        CLS     x0, NSData
        mov     x2, x24
        sub     x3, x25, x24
        add     x3, x3, #1
        MSG     "dataWithBytes:length:"
        LEAVE
Ljd_all:
        CLS     x0, NSData
        mov     x2, x22
        mov     x3, x23
        MSG     "dataWithBytes:length:"
        LEAVE
Ljd_empty:
        CLS     x0, NSData
        MSG     "data"
        LEAVE

// NSString *ac_error_text(i64 status, NSData *output)    for the user
        .p2align 2
_ac_error_text:
        ENTER
        mov     x19, x0
        mov     x20, x1
        cmn     x19, #1
        b.ne    1f
        USTR    "GitHub CLI (gh) was not found. Install it (brew install gh), then run “gh auth login” in a terminal."
        LEAVE
1:      cmp     x19, #4
        b.ne    2f
        USTR    "Not signed in to the GitHub CLI. Run “gh auth login” in a terminal."
        LEAVE
2:      CLS     x0, NSString
        MSG     "alloc"
        mov     x2, x20
        mov     x3, #4                          // NSUTF8StringEncoding
        MSG     "initWithData:encoding:"
        MSG     "autorelease"
        mov     x21, x0
        CLS     x0, NSCharacterSet
        MSG     "whitespaceAndNewlineCharacterSet"
        mov     x2, x0
        mov     x0, x21
        MSG     "stringByTrimmingCharactersInSet:"
        mov     x21, x0
        mov     x0, x21
        NSSTR   x2, "GitHub host"
        MSG     "rangeOfString:"
        cbnz    x1, 3f
        mov     x0, x21
        NSSTR   x2, "no git remotes"
        MSG     "rangeOfString:"
        cbz     x1, 4f
3:      USTR    "This repository has no GitHub remote, so there are no workflow runs to show."
        LEAVE
4:      mov     x0, x21
        MSG     "length"
        cbnz    x0, 5f
        NSSTR   x0, "gh failed."
        LEAVE
5:      cmp     x0, #400                        // keep it short
        b.ls    6f
        mov     x0, x21
        mov     x2, #400
        MSG     "substringToIndex:"
        mov     x21, x0
6:      mov     x0, x21
        LEAVE

// ==================================================================== nodes

// PlumbNode *ac_node_new(u64 kind, PlumbNode *parent)       (+1)
        .p2align 2
_ac_node_new:
        ENTER
        mov     x19, x0
        mov     x20, x1
        LOAD    x0, g_ac_node_cls
        mov     x1, #N_SIZE
        bl      _class_createInstance           // zero-filled
        mov     x21, x0
        FLD     x9, x21
        str     x19, [x9, #N_KIND]
        str     x20, [x9, #N_PARENT]
        mov     x0, x21
        LEAVE

// void ac_set(node, u64 field, id value)     retain new, release old
        .p2align 2
_ac_set:
        ENTER
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        FLD     x22, x19
        mov     x0, x21
        bl      _objc_retain
        ldr     x0, [x22, x20]
        str     x21, [x22, x20]
        bl      _objc_release
        LEAVE

// NSString *ac_text(NSDictionary *d, NSString *key)    string or number, else @""
        .p2align 2
_ac_text:
        ENTER
        mov     x2, x1
        MSG     "objectForKey:"
        mov     x19, x0
        cbz     x19, 2f
        CLS     x2, NSString
        MSG     "isKindOfClass:"
        tst     w0, #0xff
        b.ne    1f
        mov     x0, x19
        CLS     x2, NSNumber
        MSG     "isKindOfClass:"
        tst     w0, #0xff
        b.eq    2f
        mov     x0, x19
        MSG     "stringValue"
        LEAVE
1:      mov     x0, x19
        LEAVE
2:      NSSTR   x0, ""
        LEAVE

// u64 ac_state(NSDictionary *info)     ST_* from status / conclusion
        .p2align 2
_ac_state:
        ENTER
        mov     x19, x0
        NSSTR   x1, "status"
        bl      _ac_text
        mov     x20, x0
        NSSTR   x0, "completed"
        mov     x2, x20
        MSG     "isEqualToString:"
        tst     w0, #0xff
        b.ne    1f
        ISSTR   x20, "in_progress", ST_RUN
        mov     x0, #ST_QUEUE
        LEAVE
1:      mov     x0, x19
        NSSTR   x1, "conclusion"
        bl      _ac_text
        mov     x20, x0
        ISSTR   x20, "success", ST_OK
        ISSTR   x20, "failure", ST_FAIL
        ISSTR   x20, "timed_out", ST_FAIL
        ISSTR   x20, "startup_failure", ST_FAIL
        ISSTR   x20, "cancelled", ST_CANCEL
        ISSTR   x20, "skipped", ST_SKIP
        ISSTR   x20, "action_required", ST_ATTN
        mov     x0, #ST_NEUTRAL
        LEAVE
Lst_ret:
        mov     x0, x9
        LEAVE

// u64 ac_is_active(node)        queued or in progress
        .p2align 2
_ac_is_active:
        FLD     x9, x0
        ldr     x10, [x9, #N_STATE]
        sub     x10, x10, #ST_RUN
        cmp     x10, #1
        cset    x0, ls
        ret

// node *ac_root(node)           the run a node belongs to
        .p2align 2
_ac_root:
        mov     x10, x0
1:      cbz     x10, 2f
        FLD     x9, x10
        ldr     x11, [x9, #N_KIND]
        cbz     x11, 2f
        ldr     x10, [x9, #N_PARENT]
        b       1b
2:      mov     x0, x10
        ret

// NSAttributedString *ac_title(i64 state, NSString *name, NSString *sub, NSDictionary *attrs)
// [icon] name  sub            (state < 0: no icon; sub may be nil)
        .p2align 2
_ac_title:
        ENTER
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x23, x3
        CLS     x0, NSMutableAttributedString
        MSG     "new"
        MSG     "autorelease"
        mov     x22, x0
        tbnz    x19, #63, 1f
        ADDR    x9, g_ac_icons
        ldr     x2, [x9, x19, lsl #3]
        mov     x0, x22
        MSG     "appendAttributedString:"
        NSSTR   x0, " "
        mov     x2, x20
        MSG     "stringByAppendingString:"
        mov     x20, x0
1:      mov     x0, x22
        mov     x1, x20
        mov     x2, x23
        bl      _ac_append
        cbz     x21, 2f
        mov     x0, x21
        MSG     "length"
        cbz     x0, 2f
        NSSTR   x0, "   "
        mov     x2, x21
        MSG     "stringByAppendingString:"
        mov     x1, x0
        mov     x0, x22
        LOAD    x2, g_ac_attr_sub
        bl      _ac_append
2:      mov     x0, x22                         // one truncating paragraph
        MSG     "length"
        mov     x5, x0
        mov     x0, x22
        EXTERN  x2, _NSParagraphStyleAttributeName
        LOAD    x3, g_ac_para
        mov     x4, #0
        MSG     "addAttribute:value:range:"
        mov     x0, x22
        LEAVE

// ac_append(NSMutableAttributedString *m, NSString *s, NSDictionary *attrs)
        .p2align 2
_ac_append:
        ENTER
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        CLS     x0, NSAttributedString
        MSG     "alloc"
        mov     x2, x20
        mov     x3, x21
        MSG     "initWithString:attributes:"
        mov     x22, x0
        mov     x0, x19
        mov     x2, x22
        MSG     "appendAttributedString:"
        MSGTO   x22, "release"
        LEAVE

// void ac_fill(node)       state, name and outline title from N_INFO
        .p2align 2
_ac_fill:
        ENTER
        mov     x19, x0
        FLD     x20, x19
        ldr     x21, [x20, #N_INFO]
        mov     x0, x21
        bl      _ac_state
        str     x0, [x20, #N_STATE]
        ldr     x9, [x20, #N_KIND]
        cbnz    x9, 1f
        mov     x0, x21                         // run: "CI #16", subtitle = commit title
        NSSTR   x1, "workflowName"
        bl      _ac_text
        mov     x22, x0
        mov     x0, x21
        NSSTR   x1, "number"
        bl      _ac_text
        mov     x23, x0
        mov     x0, x22
        NSSTR   x2, " #"
        MSG     "stringByAppendingString:"
        mov     x2, x23
        MSG     "stringByAppendingString:"
        mov     x24, x0
        mov     x0, x21
        NSSTR   x1, "displayTitle"
        bl      _ac_text
        mov     x25, x0
        mov     x2, x22                         // "Deploy" run of "Deploy": no subtitle
        MSG     "isEqualToString:"
        tst     w0, #0xff
        b.eq    2f
        mov     x25, #0
        b       2f
1:      mov     x0, x21
        NSSTR   x1, "name"
        bl      _ac_text
        mov     x24, x0
        mov     x25, #0
2:      mov     x0, x19
        mov     x1, #N_NAME
        mov     x2, x24
        bl      _ac_set
        ldr     x0, [x20, #N_STATE]
        mov     x1, x24
        mov     x2, x25
        LOAD    x3, g_ac_attr_name
        bl      _ac_title
        mov     x2, x0
        mov     x0, x19
        mov     x1, #N_TITLE
        bl      _ac_set
        LEAVE

// node *ac_placeholder(run)      its "Loading…" child
        .p2align 2
_ac_placeholder:
        ENTER
        mov     x19, x0
        FLD     x20, x19
        ldr     x0, [x20, #N_PH]
        cbnz    x0, 1f
        mov     x0, #3
        mov     x1, x19
        bl      _ac_node_new
        mov     x21, x0
        str     x21, [x20, #N_PH]
        USTR    "Loading…"
        mov     x1, x0
        mov     x0, #-1
        mov     x2, #0
        LOAD    x3, g_ac_attr_dim
        bl      _ac_title
        mov     x2, x0
        mov     x0, x21
        mov     x1, #N_TITLE
        bl      _ac_set
        FLD     x9, x21
        mov     x10, #ST_QUEUE
        str     x10, [x9, #N_STATE]
        mov     x0, x21
1:      LEAVE

// NSString *ac_path(node)      "CI #16  ›  check  ›  Run npm test"
        .p2align 2
_ac_path:
        ENTER
        FLD     x9, x0
        ldr     x20, [x9, #N_NAME]
        ldr     x21, [x9, #N_KIND]
        ldr     x22, [x9, #N_PARENT]
        cmp     x21, #3
        b.ne    1f
        mov     x0, x22                         // placeholder: its run
        bl      _ac_path
        LEAVE
1:      cbnz    x21, 2f
        mov     x0, x20
        LEAVE
2:      mov     x0, x22
        bl      _ac_path
        mov     x23, x0
        USTR    "  ›  "
        mov     x2, x0
        mov     x0, x23
        MSG     "stringByAppendingString:"
        mov     x2, x20
        MSG     "stringByAppendingString:"
        LEAVE

// NSString *ac_key(node)       log cache key: "r<id>" / "j<id>"
        .p2align 2
_ac_key:
        ENTER
        FLD     x20, x0
        ldr     x0, [x20, #N_ID]
        MSG     "stringValue"
        mov     x2, x0
        NSSTR   x0, "r"
        ldr     x9, [x20, #N_KIND]
        cbz     x9, 1f
        NSSTR   x0, "j"
1:      MSG     "stringByAppendingString:"
        LEAVE

// NSString *ac_url(node)       its page on github.com (a step: the job, at that step)
        .p2align 2
_ac_url:
        ENTER
        FLD     x19, x0
        ldr     x9, [x19, #N_KIND]
        cmp     x9, #3
        b.ne    1f
        ldr     x0, [x19, #N_PARENT]
        bl      _ac_url
        LEAVE
1:      cmp     x9, #2
        b.ne    2f
        ldr     x0, [x19, #N_PARENT]
        bl      _ac_url
        mov     x20, x0
        ldr     x0, [x19, #N_INFO]
        NSSTR   x1, "number"
        bl      _ac_text
        mov     x21, x0
        mov     x0, x20
        NSSTR   x2, "#step:"
        MSG     "stringByAppendingString:"
        mov     x2, x21
        MSG     "stringByAppendingString:"
        NSSTR   x2, ":1"
        MSG     "stringByAppendingString:"
        LEAVE
2:      ldr     x0, [x19, #N_INFO]
        NSSTR   x1, "url"
        bl      _ac_text
        LEAVE

// ==================================================================== updates

// void ac_update_runs(NSArray *runs)        from `gh run list --json`
        .p2align 2
_ac_update_runs:
        ENTER
        mov     x19, x0
        CLS     x0, NSMutableArray
        MSG     "new"
        mov     x20, x0
        mov     x0, x19
        MSG     "count"
        mov     x21, x0
        mov     x22, #0
Lur_loop:
        cmp     x22, x21
        b.hs    Lur_done
        mov     x0, x19
        mov     x2, x22
        MSG     "objectAtIndex:"
        mov     x23, x0
        add     x22, x22, #1
        CLS     x2, NSDictionary
        MSG     "isKindOfClass:"
        tst     w0, #0xff
        b.eq    Lur_loop
        mov     x0, x23
        NSSTR   x2, "databaseId"
        MSG     "objectForKey:"
        mov     x24, x0
        cbz     x24, Lur_loop
        LOAD    x0, g_ac_run_nodes
        mov     x2, x24
        MSG     "objectForKey:"
        mov     x25, x0
        cbnz    x25, 1f
        mov     x0, #0
        mov     x1, #0
        bl      _ac_node_new
        mov     x25, x0
        mov     x1, #N_ID
        mov     x2, x24
        bl      _ac_set
        LOAD    x0, g_ac_run_nodes
        mov     x2, x25
        mov     x3, x24
        MSG     "setObject:forKey:"
        MSGTO   x25, "release"
1:      mov     x0, x25
        mov     x1, #N_INFO
        mov     x2, x23
        bl      _ac_set
        mov     x0, x25
        bl      _ac_fill
        mov     x0, x25                         // running (again, e.g. re-run): jobs go stale
        bl      _ac_is_active
        cbz     x0, 2f
        FLD     x9, x25
        str     xzr, [x9, #N_FINAL]
2:      mov     x0, x20
        mov     x2, x25
        MSG     "addObject:"
        b       Lur_loop
Lur_done:
        LOAD    x0, g_ac_runs
        MSG     "release"
        STORE   x20, g_ac_runs
        LEAVE

// void ac_update_jobs(NSDictionary *jobs)     run id -> `gh run view --json jobs` output
        .p2align 2
_ac_update_jobs:
        ENTER   16
        mov     x19, x0
        MSG     "allKeys"
        mov     x20, x0
        MSG     "count"
        mov     x21, x0
        mov     x22, #0
Luj_run:
        cmp     x22, x21
        b.hs    Luj_done
        mov     x0, x20
        mov     x2, x22
        MSG     "objectAtIndex:"
        mov     x23, x0                         // run id
        add     x22, x22, #1
        LOAD    x0, g_ac_run_nodes
        mov     x2, x23
        MSG     "objectForKey:"
        mov     x24, x0                         // run node
        cbz     x24, Luj_run
        mov     x0, x19
        mov     x2, x23
        MSG     "objectForKey:"
        mov     x2, x0
        CLS     x0, NSJSONSerialization
        mov     x3, #0
        mov     x4, #0
        MSG     "JSONObjectWithData:options:error:"
        cbz     x0, Luj_run
        mov     x25, x0
        CLS     x2, NSDictionary
        MSG     "isKindOfClass:"
        tst     w0, #0xff
        b.eq    Luj_run
        mov     x0, x25
        NSSTR   x2, "jobs"
        MSG     "objectForKey:"
        mov     x25, x0
        cbz     x25, Luj_run
        CLS     x2, NSArray
        MSG     "isKindOfClass:"
        tst     w0, #0xff
        b.eq    Luj_run
        CLS     x0, NSMutableArray
        MSG     "new"
        mov     x26, x0                         // new kids
        mov     x0, x25
        MSG     "count"
        str     x0, [sp]
        mov     x27, #0
Luj_job:
        ldr     x9, [sp]
        cmp     x27, x9
        b.hs    Luj_job_done
        mov     x0, x25
        mov     x2, x27
        MSG     "objectAtIndex:"
        mov     x28, x0                         // job dict
        add     x27, x27, #1
        CLS     x2, NSDictionary
        MSG     "isKindOfClass:"
        tst     w0, #0xff
        b.eq    Luj_job
        mov     x0, x28
        NSSTR   x2, "databaseId"
        MSG     "objectForKey:"
        str     x0, [sp, #8]
        cbz     x0, Luj_job
        LOAD    x0, g_ac_job_nodes
        ldr     x2, [sp, #8]
        MSG     "objectForKey:"
        mov     x23, x0                         // (run id no longer needed)
        cbnz    x23, 1f
        mov     x0, #1
        mov     x1, x24
        bl      _ac_node_new
        mov     x23, x0
        mov     x1, #N_ID
        ldr     x2, [sp, #8]
        bl      _ac_set
        LOAD    x0, g_ac_job_nodes
        mov     x2, x23
        ldr     x3, [sp, #8]
        MSG     "setObject:forKey:"
        MSGTO   x23, "release"
1:      mov     x0, x23
        mov     x1, #N_INFO
        mov     x2, x28
        bl      _ac_set
        mov     x0, x23
        bl      _ac_fill
        mov     x0, x28
        NSSTR   x2, "steps"
        MSG     "objectForKey:"
        mov     x1, x0
        mov     x0, x23
        bl      _ac_update_steps
        mov     x0, x26
        mov     x2, x23
        MSG     "addObject:"
        b       Luj_job
Luj_job_done:
        mov     x0, x24
        mov     x1, #N_KIDS
        mov     x2, x26
        bl      _ac_set
        MSGTO   x26, "release"
        mov     x0, x24                         // loaded after it finished: final
        bl      _ac_is_active
        cmp     x0, #0
        cset    x9, eq
        FLD     x10, x24
        str     x9, [x10, #N_FINAL]
        b       Luj_run
Luj_done:
        LEAVE

// void ac_update_steps(job node, NSArray *steps)     step nodes are reused by index
        .p2align 2
_ac_update_steps:
        ENTER
        mov     x19, x0
        mov     x20, x1
        FLD     x9, x19
        ldr     x21, [x9, #N_KIDS]              // old steps (kept alive until replaced)
        CLS     x0, NSMutableArray
        MSG     "new"
        mov     x22, x0
        mov     x0, x20
        CLS     x2, NSArray
        MSG     "isKindOfClass:"
        tst     w0, #0xff
        b.eq    Lus_done
        mov     x0, x20
        MSG     "count"
        mov     x23, x0
        mov     x24, #0
        mov     x0, x21
        MSG     "count"
        mov     x26, x0                         // old count (nil -> 0)
Lus_loop:
        cmp     x24, x23
        b.hs    Lus_done
        mov     x0, x20
        mov     x2, x24
        MSG     "objectAtIndex:"
        mov     x25, x0
        CLS     x2, NSDictionary
        MSG     "isKindOfClass:"
        tst     w0, #0xff
        b.eq    Lus_next
        mov     x0, x22
        MSG     "count"
        cmp     x0, x26
        b.hs    1f
        mov     x2, x0
        mov     x0, x21
        MSG     "objectAtIndex:"
        mov     x27, x0
        MSGTO   x27, "retain"
        b       2f
1:      mov     x0, #2
        mov     x1, x19
        bl      _ac_node_new
        mov     x27, x0
2:      mov     x0, x27
        mov     x1, #N_INFO
        mov     x2, x25
        bl      _ac_set
        mov     x0, x27
        bl      _ac_fill
        mov     x0, x22
        mov     x2, x27
        MSG     "addObject:"
        MSGTO   x27, "release"
Lus_next:
        add     x24, x24, #1
        b       Lus_loop
Lus_done:
        mov     x0, x19
        mov     x1, #N_KIDS
        mov     x2, x22
        bl      _ac_set
        MSGTO   x22, "release"
        LEAVE

// u64 ac_any_active(void)
        .p2align 2
_ac_any_active:
        ENTER
        LOAD    x0, g_ac_runs
        MSG     "count"
        mov     x19, x0
        mov     x20, #0
1:      cmp     x20, x19
        b.hs    2f
        LOAD    x0, g_ac_runs
        mov     x2, x20
        MSG     "objectAtIndex:"
        add     x20, x20, #1
        bl      _ac_is_active
        cbz     x0, 1b
        LEAVE
2:      mov     x0, #0
        LEAVE

// ==================================================================== outline

// node *ac_selected(void)      selected tree item, or 0
        .p2align 2
_ac_selected:
        ENTER
        LOAD    x0, g_ac_outline
        cbz     x0, 1f
        MSG     "selectedRow"
        tbnz    x0, #63, 1f
        mov     x2, x0
        LOAD    x0, g_ac_outline
        MSG     "itemAtRow:"
        LEAVE
1:      mov     x0, #0
        LEAVE

// u64 ac_wants_jobs(run)     load its jobs: open or selected, and not final yet
        .p2align 2
_ac_wants_jobs:
        ENTER
        mov     x19, x0
        FLD     x9, x19
        ldr     x9, [x9, #N_FINAL]
        cbnz    x9, 2f
        LOAD    x0, g_ac_outline
        mov     x2, x19
        MSG     "isItemExpanded:"
        tst     w0, #0xff
        b.ne    1f
        bl      _ac_selected
        bl      _ac_root
        cmp     x0, x19
        cset    x0, eq
        LEAVE
1:      mov     x0, #1
        LEAVE
2:      mov     x0, #0
        LEAVE

// Reload the tree, keeping the selected item selected (by identity).
        .p2align 2
_ac_reload:
        ENTER
        bl      _ac_selected
        mov     x19, x0
        mov     x9, #1
        STORE   x9, g_ac_reloading
        LOAD    x0, g_ac_outline
        MSG     "reloadData"
        cbz     x19, 2f
        LOAD    x0, g_ac_outline
        mov     x2, x19
        MSG     "rowForItem:"
        mov     x20, x0
        tbnz    x20, #63, 1f
        CLS     x0, NSIndexSet
        mov     x2, x20
        MSG     "indexSetWithIndex:"
        mov     x2, x0
        LOAD    x0, g_ac_outline
        mov     x3, #0
        MSG     "selectRowIndexes:byExtendingSelection:"
        b       2f
1:      LOAD    x0, g_ac_outline
        mov     x2, #0
        MSG     "deselectAll:"
2:      STORE   xzr, g_ac_reloading
        LEAVE

// void ac_set_msg(NSString *s)    the note in the empty panel; nil hides it
        .p2align 2
_ac_set_msg:
        ENTER
        mov     x19, x0
        LOAD    x0, g_ac_msg
        cbz     x0, 1f
        cmp     x19, #0
        cset    x2, eq
        MSG     "setHidden:"
        cbz     x19, 1f
        LOAD    x0, g_ac_msg
        mov     x2, x19
        MSG     "setStringValue:"
1:      LEAVE

// ==================================================================== polling

// void ac_poll(u64 force)
// Starts a background refresh. force=0 (app activation, ⌘R) is skipped
// within 4 s of the last one; force=1 queues another one if busy.
        .globl  _ac_poll
        .p2align 2
_ac_poll:
        ENTER   32
        mov     x19, x0
        LOAD    x9, g_ac_outline
        cbz     x9, 9f
        LOAD    x9, g_ac_branch
        cbz     x9, 9f
        LOAD    x9, g_ac_busy
        cbz     x9, 1f
        cbz     x19, 9f
        mov     x9, #1
        STORE   x9, g_ac_again
        b       9f
1:      cbnz    x19, 2f
        bl      _CFAbsoluteTimeGetCurrent
        ADDR    x9, g_ac_last
        ldr     d1, [x9]
        fsub    d0, d0, d1
        fmov    d1, #4.0
        fcmp    d0, d1
        b.lt    9f
2:      bl      _ac_cancel_timer
        CLS     x0, NSMutableArray              // runs whose jobs to (re)load
        MSG     "array"
        mov     x20, x0
        LOAD    x0, g_ac_runs
        MSG     "count"
        mov     x21, x0
        mov     x22, #0
3:      cmp     x22, x21
        b.hs    4f
        LOAD    x0, g_ac_runs
        mov     x2, x22
        MSG     "objectAtIndex:"
        mov     x23, x0
        add     x22, x22, #1
        bl      _ac_wants_jobs
        cbz     x0, 3b
        FLD     x9, x23
        ldr     x2, [x9, #N_ID]
        mov     x0, x20
        MSG     "addObject:"
        b       3b
4:      CLS     x0, NSNumber                    // + which tab asked (see ac_tab_leave)
        LOAD    x2, g_ac_gen
        MSG     "numberWithUnsignedLongLong:"
        str     x0, [sp, #16]
        LOAD    x0, g_ac_branch
        stp     x0, x20, [sp]
        CLS     x0, NSArray
        mov     x2, sp
        mov     x3, #3
        MSG     "arrayWithObjects:count:"
        mov     x20, x0
        mov     x9, #1
        STORE   x9, g_ac_busy
        LOAD    x0, g_ac_ctl
        LOAD    x9, _g_ac_sync
        cbz     x9, 5f
        mov     x2, x20
        MSG     "acBg:"                         // snapshot tests: right here
        b       9f
5:      SEL     x2, "acBg:"
        mov     x3, x20
        MSG     "performSelectorInBackground:withObject:"
9:      LEAVE

        .p2align 2
_ac_cancel_timer:
        ENTER
        CLS     x0, NSObject
        LOAD    x2, g_ac_ctl
        SEL     x3, "acPoll:"
        mov     x4, #0
        MSG     "cancelPreviousPerformRequestsWithTarget:selector:object:"
        LEAVE

// void ac_schedule(u64 seconds)     the next poll
        .p2align 2
_ac_schedule:
        ENTER
        mov     x19, x0
        LOAD    x9, _g_ac_sync
        cbnz    x9, 1f
        bl      _ac_cancel_timer
        ucvtf   d0, x19
        LOAD    x0, g_ac_ctl
        SEL     x2, "acPoll:"
        mov     x3, #0
        MSG     "performSelector:withObject:afterDelay:"
1:      LEAVE

// A push starts workflows: look sooner, and keep looking for a minute.
        .globl  _ac_after_push
        .p2align 2
_ac_after_push:
        ENTER
        mov     x9, #12
        STORE   x9, g_ac_boost
        LOAD    x9, g_ac_branch
        cbz     x9, 1f
        LOAD    x9, _g_ac_sync
        cbnz    x9, 1f
        mov     x0, #3
        bl      _ac_schedule
1:      LEAVE

// void ac_set_branch(const u8 *name, u64 len)     from main.s on every refresh
// "detached at …" (or nothing) means no branch.
        .globl  _ac_set_branch
        .p2align 2
_ac_set_branch:
        ENTER
        mov     x19, x0
        mov     x20, x1
        LOAD    x9, g_ac_outline
        cbz     x9, 9f
        mov     x21, #0
        cbz     x20, 2f
        cmp     x20, #12
        b.lo    1f
        mov     x0, x19
        CSTR    x1, "detached at "
        mov     x2, #12
        bl      _strncmp
        cbz     w0, 2f
1:      mov     x0, x19
        mov     x1, x20
        bl      _nsstr_bytes
        mov     x21, x0
2:      LOAD    x22, g_ac_branch
        LOAD    x9, g_ac_started                // the first call always sets things up
        cbz     x9, 3f
        cmp     x21, x22
        b.eq    9f
        cbz     x21, 3f
        cbz     x22, 3f
        mov     x0, x21
        mov     x2, x22
        MSG     "isEqualToString:"
        tst     w0, #0xff
        b.ne    9f
3:      mov     x9, #1
        STORE   x9, g_ac_started
        mov     x0, x22
        bl      _objc_release
        mov     x0, x21
        bl      _objc_retain
        STORE   x0, g_ac_branch
        LOAD    x0, g_ac_runs                   // another branch: start over
        MSG     "removeAllObjects"
        bl      _ac_reload
        bl      _ac_show_selected
        bl      _ac_cancel_timer
        LOAD    x9, g_ac_branch
        cbnz    x9, 4f
        USTR    "Not on a branch. Check out a branch to see its workflow runs."
        bl      _ac_set_msg
        b       9f
4:      USTR    "Loading workflow runs…"
        bl      _ac_set_msg
        mov     x0, #1
        bl      _ac_poll
9:      LEAVE

// ==================================================================== tabs
// (tabs.s) Each window tab has its own copy of the variables listed in
// Lac_tab_vars; the active tab's copy is the one in the globals.

// ac_tab_leave()     the active tab is being put away: stop its timer, and
// make whatever it still has in flight (a poll, a log download) stale.
        .globl  _ac_tab_leave
        .p2align 2
_ac_tab_leave:
        ENTER
        bl      _ac_cancel_timer
        LOAD    x9, g_ac_gen
        add     x9, x9, #1
        STORE   x9, g_ac_gen
        LEAVE

// x0, x1 = start, end of {address, size} pairs: this file's per-tab variables
        .globl  _ac_tab_table
        .p2align 2
_ac_tab_table:
        ADDR    x0, Lac_tab_vars
        ADDR    x1, Lac_tab_vars_end
        ret

// ==================================================================== right pane

// Show the selected tree item on the right (or hand the pane back to the
// file list when nothing is selected). Called on selection changes and
// after every poll / log download.
        .globl  _ac_show_selected
        .p2align 2
_ac_show_selected:
        ENTER   80
        LOAD    x9, g_ac_reloading
        cbnz    x9, Lsh_ret
        LOAD    x9, g_ac_outline
        cbz     x9, Lsh_ret
        bl      _ac_selected
        mov     x19, x0
        cbnz    x19, 1f
        STORE   xzr, g_ac_shown
        LOAD    x9, _g_right_actions
        cbz     x9, Lsh_ret
        STORE   xzr, _g_right_actions
        bl      _show_selected
        b       Lsh_ret
1:      LOAD    x9, _g_right_actions
        cbnz    x9, 2f
        mov     x9, #1
        STORE   x9, _g_right_actions
        STORE   xzr, g_ac_shown
        bl      _files_leave
2:      mov     x0, x19
        bl      _ac_path
        bl      _set_path_title
        mov     x20, x19                        // target: a step shows its job,
        FLD     x9, x19                         // the placeholder its run
        ldr     x10, [x9, #N_KIND]
        cmp     x10, #2
        b.lo    3f
        ldr     x20, [x9, #N_PARENT]
3:      mov     x0, x20
        bl      _ac_root
        mov     x21, x0
        mov     x0, x20                         // logs exist once it (and its run) finished
        bl      _ac_is_active
        cbnz    x0, Lsh_live
        mov     x0, x21
        bl      _ac_is_active
        cbnz    x0, Lsh_live
        mov     x0, x20
        bl      _ac_key
        mov     x22, x0
        LOAD    x0, g_ac_logs
        mov     x2, x22
        MSG     "objectForKey:"
        mov     x23, x0
        cbz     x23, Lsh_nolog
        mov     x0, #1
        bl      Lsh_same
        cbnz    x0, Lsh_ret
        mov     x0, x23
        mov     x1, x19
        bl      _ac_render_log
        b       Lsh_ret
Lsh_nolog:
        LOAD    x0, g_ac_errs
        mov     x2, x22
        MSG     "objectForKey:"
        mov     x23, x0
        cbz     x23, Lsh_fetch
        mov     x0, #2
        bl      Lsh_same
        cbnz    x0, Lsh_ret
        mov     x0, x23
        bl      _ac_message
        b       Lsh_ret
Lsh_fetch:
        mov     x0, #3
        bl      Lsh_same
        cbnz    x0, 4f
        USTR    "Loading log…"
        bl      _ac_message
4:      LOAD    x9, g_ac_log_busy               // one download at a time; the
        cbnz    x9, Lsh_ret                     // next one starts when it's done
        mov     x0, x20
        mov     x1, x22
        bl      _ac_fetch_log
        b       Lsh_ret
Lsh_live:                                       // still running: jobs and steps
        ZBUF    0                               // text
        ZBUF    24                              // spans
        ZBUF    48                              // lines (none)
        mov     x0, x20
        mov     x1, sp
        add     x2, sp, #24
        bl      _ac_summary
        LOAD    x9, g_ac_shown
        cmp     x9, x19
        cset    x24, eq                         // same item as before?
        LOAD    x9, g_ac_shown_mode
        cmp     x9, #0
        csel    x24, x24, xzr, eq
        cbz     x24, 5f
        mov     x0, sp
        ADDR    x1, g_ac_view
        bl      _buf_eq
        cbnz    x0, 6f                          // unchanged
5:      ADDR    x0, g_ac_view
        bl      _buf_clear
        ADDR    x0, g_ac_view
        ldp     x1, x2, [sp]
        bl      _buf_put
        STORE   x19, g_ac_shown
        STORE   xzr, g_ac_shown_mode
        mov     x9, #2
        STORE   x9, _g_gutter_chars
        mov     x0, sp
        add     x1, sp, #24
        add     x2, sp, #48
        bl      _diff_attributed
        bl      _set_content
        cbnz    x24, 6f                         // same item: keep the scroll position
        bl      _scroll_to_top
6:      mov     x0, sp
        bl      _buf_free
        add     x0, sp, #24
        bl      _buf_free
        add     x0, sp, #48
        bl      _buf_free
Lsh_ret:
        LEAVE
// internal: x0 = mode. Already showing this item (x19) in this mode? -> x0 = 1.
// Otherwise records it as shown and returns 0. Clobbers x9, x10.
Lsh_same:
        LOAD    x9, g_ac_shown
        LOAD    x10, g_ac_shown_mode
        cmp     x9, x19
        b.ne    1f
        cmp     x10, x0
        b.ne    1f
        mov     x0, #1
        ret
1:      STORE   x19, g_ac_shown, x9
        STORE   x0, g_ac_shown_mode, x9
        mov     x0, #0
        ret

// void ac_message(NSString *s)      a dim note in the right pane
        .p2align 2
_ac_message:
        ENTER
        bl      _make_message
        bl      _set_content
        bl      _scroll_to_top
        LEAVE

// void ac_fetch_log(node target, NSString *key)
        .p2align 2
_ac_fetch_log:
        ENTER   32
        mov     x19, x0
        mov     x20, x1
        mov     x9, #1
        STORE   x9, g_ac_log_busy
        CLS     x0, NSNumber
        LOAD    x2, g_ac_gen
        MSG     "numberWithUnsignedLongLong:"
        str     x0, [sp, #24]
        str     x20, [sp]
        FLD     x9, x19
        ldr     x2, [x9, #N_KIND]
        CLS     x0, NSNumber
        MSG     "numberWithUnsignedLongLong:"
        str     x0, [sp, #8]
        FLD     x9, x19
        ldr     x0, [x9, #N_ID]
        MSG     "stringValue"
        str     x0, [sp, #16]
        CLS     x0, NSArray
        mov     x2, sp
        mov     x3, #4
        MSG     "arrayWithObjects:count:"
        mov     x21, x0
        LOAD    x0, g_ac_ctl
        LOAD    x9, _g_ac_sync
        cbz     x9, 1f
        mov     x2, x21
        MSG     "acBgLog:"
        LEAVE
1:      SEL     x2, "acBgLog:"
        mov     x3, x21
        MSG     "performSelectorInBackground:withObject:"
        LEAVE

// void ac_render_log(NSData *log, node selected)
// Renders a log; scrolls to the selected step, else to the first error.
        .p2align 2
_ac_render_log:
        ENTER   112
        ZBUF    0                               // text
        ZBUF    24                              // spans
        ZBUF    48                              // lines
        ZBUF    72                              // steps
        mov     x19, x0
        mov     x20, x1
        mov     x0, x19
        MSG     "bytes"
        mov     x21, x0
        mov     x0, x19
        MSG     "length"
        mov     x22, x0
        mov     x9, #0x400000                   // only the last 4 MB of huge logs
        cmp     x22, x9
        b.ls    1f
        sub     x10, x22, x9
        add     x21, x21, x10
        mov     x22, x9
        mov     x0, x21
        mov     w1, #10
        mov     x2, x22
        bl      _memchr
        cbz     x0, 1f
        add     x0, x0, #1
        sub     x9, x0, x21
        sub     x22, x22, x9
        mov     x21, x0
        mov     x0, sp
        CSTR    x1, "… (the start of this log is not shown)\n"
        bl      _buf_puts
1:      mov     x0, x21
        mov     x1, x22
        mov     x2, sp
        add     x3, sp, #24
        add     x4, sp, #48
        add     x5, sp, #72
        bl      _log_build
        cbnz    x0, 2f
        mov     x0, x20                         // empty: say why, if we know
        FLD     x9, x0
        ldr     x10, [x9, #N_KIND]
        cmp     x10, #2
        b.lo    Lrl_e1
        ldr     x0, [x9, #N_PARENT]
Lrl_e1: FLD     x9, x0
        ldr     x10, [x9, #N_STATE]
        cmp     x10, #ST_SKIP
        b.ne    Lrl_e2
        USTR    "This was skipped, so there is no log."
        b       Lrl_e3
Lrl_e2: USTR    "This log is empty."
Lrl_e3: bl      _ac_message
        b       Lrl_free
2:      mov     x9, #2
        STORE   x9, _g_gutter_chars
        mov     x0, sp
        add     x1, sp, #24
        add     x2, sp, #48
        bl      _diff_attributed
        bl      _set_content
        FLD     x9, x20                         // a step: find its header
        ldr     x10, [x9, #N_KIND]
        cmp     x10, #2
        b.ne    Lrl_error
        ldr     x0, [x9, #N_NAME]
        MSG     "UTF8String"
        mov     x23, x0
        bl      _strlen
        mov     x24, x0
        ldp     x25, x26, [sp, #72]
        add     x26, x25, x26
3:      cmp     x25, x26
        b.hs    Lrl_error
        ldr     w9, [x25, #16]
        cmp     x9, x24
        b.ne    4f
        ldr     x0, [x25, #8]
        mov     x1, x23
        mov     x2, x24
        bl      _memcmp
        cbz     w0, 5f
4:      add     x25, x25, #32
        b       3b
5:      CLS     x0, NSString                    // byte offset -> UTF-16 offset
        MSG     "alloc"
        ldr     x2, [sp]
        ldr     x3, [x25]
        mov     x4, #4
        MSG     "initWithBytes:length:encoding:"
        mov     x23, x0
        MSG     "length"
        mov     x24, x0
        MSGTO   x23, "release"
        mov     x0, x24
        bl      _scroll_to_char
        b       Lrl_free
Lrl_error:
        LOAD    x0, _g_first_change             // first ##[error] block
        tbnz    x0, #63, 6f
        bl      _scroll_to_char
        b       Lrl_free
6:      bl      _scroll_to_top
Lrl_free:
        mov     x0, sp
        bl      _buf_free
        add     x0, sp, #24
        bl      _buf_free
        add     x0, sp, #48
        bl      _buf_free
        add     x0, sp, #72
        bl      _buf_free
        LEAVE

// void ac_summary(node target, buf *text, buf *spans)
// What a queued / running run or job looks like right now:
//      Deploy #16  —  in progress
//
//      ● build-and-push
//          ✓ Set up job
//          ● Build and push image
        .p2align 2
_ac_summary:
        ENTER   16
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        FLD     x22, x19
        ldr     x23, [x20, #8]                  // heading
        ldr     x0, [x22, #N_NAME]
        MSG     "UTF8String"
        mov     x1, x0
        mov     x0, x20
        bl      _buf_puts
        mov     x0, x21
        mov     x1, x23
        ldr     x2, [x20, #8]
        mov     w3, #SYN_HEADING
        bl      _buf_put_span
        ldr     x23, [x20, #8]
        mov     x0, x20
        CSTR    x1, "  —  "
        bl      _buf_puts
        ldr     x9, [x22, #N_STATE]
        ADDR    x10, l_words
        ldr     x1, [x10, x9, lsl #3]
        mov     x0, x20
        bl      _buf_puts
        mov     x0, x21
        mov     x1, x23
        ldr     x2, [x20, #8]
        mov     w3, #COL_DIM
        bl      _buf_put_span
        mov     x0, x20
        mov     w1, #10
        bl      _buf_putc
        mov     x0, x20
        mov     w1, #10
        bl      _buf_putc
        ldr     x23, [x22, #N_KIDS]
        ldr     x9, [x22, #N_KIND]
        cbnz    x9, Lsu_job
        cbnz    x23, 1f                         // a run: its jobs, each with its steps
        mov     x0, x20
        mov     x1, x21
        CSTR    x2, "Loading jobs…"
        bl      _ac_sum_note
        b       Lsu_foot
1:      mov     x0, x23
        MSG     "count"
        mov     x24, x0
        mov     x25, #0
2:      cmp     x25, x24
        b.hs    Lsu_foot
        mov     x0, x23
        mov     x2, x25
        MSG     "objectAtIndex:"
        mov     x26, x0
        add     x25, x25, #1
        mov     x0, x20
        mov     x1, x21
        mov     x2, x26
        mov     x3, #0
        bl      _ac_sum_line
        FLD     x9, x26
        ldr     x27, [x9, #N_KIDS]
        mov     x0, x27
        MSG     "count"
        str     x0, [sp]
        mov     x28, #0
3:      ldr     x9, [sp]
        cmp     x28, x9
        b.hs    2b
        mov     x0, x27
        mov     x2, x28
        MSG     "objectAtIndex:"
        mov     x2, x0
        add     x28, x28, #1
        mov     x0, x20
        mov     x1, x21
        mov     x3, #4
        bl      _ac_sum_line
        b       3b
Lsu_job:                                        // a job: its steps
        mov     x0, x23
        MSG     "count"
        mov     x24, x0
        cbnz    x24, 4f
        mov     x0, x20
        mov     x1, x21
        CSTR    x2, "Waiting for a runner…"
        bl      _ac_sum_note
        b       Lsu_foot
4:      mov     x25, #0
5:      cmp     x25, x24
        b.hs    Lsu_foot
        mov     x0, x23
        mov     x2, x25
        MSG     "objectAtIndex:"
        mov     x2, x0
        add     x25, x25, #1
        mov     x0, x20
        mov     x1, x21
        mov     x3, #0
        bl      _ac_sum_line
        b       5b
Lsu_foot:
        mov     x0, x20
        mov     w1, #10
        bl      _buf_putc
        mov     x0, x20
        mov     x1, x21
        CSTR    x2, "The log shows up here when the run has finished."
        bl      _ac_sum_note
        LEAVE

// ac_sum_line(buf *text, buf *spans, node, u64 indent)     "    ✓ name"
        .p2align 2
_ac_sum_line:
        ENTER
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x0, x19
        mov     x1, x3
        bl      _buf_put_spaces
        FLD     x22, x21
        ldr     x23, [x22, #N_STATE]
        ldr     x24, [x19, #8]
        ADDR    x9, l_glyphs
        ldr     x1, [x9, x23, lsl #3]
        mov     x0, x19
        bl      _buf_puts
        ADDR    x9, l_glyph_colors
        ldrb    w3, [x9, x23]
        mov     x0, x20
        mov     x1, x24
        ldr     x2, [x19, #8]
        bl      _buf_put_span
        mov     x0, x19
        mov     w1, #' '
        bl      _buf_putc
        ldr     x0, [x22, #N_NAME]
        MSG     "UTF8String"
        mov     x1, x0
        mov     x0, x19
        bl      _buf_puts
        mov     x0, x19
        mov     w1, #10
        bl      _buf_putc
        LEAVE

// ac_sum_note(buf *text, buf *spans, const char *s)     a dim line
        .p2align 2
_ac_sum_note:
        ENTER
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        ldr     x22, [x19, #8]
        mov     x0, x19
        mov     x1, x21
        bl      _buf_puts
        mov     x0, x20
        mov     x1, x22
        ldr     x2, [x19, #8]
        mov     w3, #COL_DIM
        bl      _buf_put_span
        mov     x0, x19
        mov     w1, #10
        bl      _buf_putc
        LEAVE

// main.s: a file was selected in the list.
        .globl  _ac_deselect
        .p2align 2
_ac_deselect:
        ENTER
        STORE   xzr, g_ac_shown
        LOAD    x0, g_ac_outline
        cbz     x0, 1f
        mov     x2, #0
        MSG     "deselectAll:"
1:      LEAVE

// ==================================================================== controller methods
// (id self, SEL _cmd, args...) — added to PlumbController by ac_register.

// - (NSInteger)outlineView:(NSOutlineView *)ov numberOfChildrenOfItem:(id)item
        .p2align 2
_m_ol_count:
        ENTER
        cbnz    x3, 1f
        LOAD    x0, g_ac_runs
        MSG     "count"
        LEAVE
1:      FLD     x19, x3
        ldr     x0, [x19, #N_KIDS]
        cbz     x0, 2f
        MSG     "count"
        LEAVE
2:      ldr     x9, [x19, #N_KIND]              // a run still loading: "Loading…"
        cmp     x9, #0
        cset    x0, eq
        LEAVE

// - (id)outlineView:(NSOutlineView *)ov child:(NSInteger)i ofItem:(id)item
        .p2align 2
_m_ol_child:
        ENTER
        mov     x20, x3
        cbnz    x4, 1f
        LOAD    x0, g_ac_runs
        mov     x2, x20
        MSG     "objectAtIndex:"
        LEAVE
1:      mov     x21, x4
        FLD     x19, x21
        ldr     x0, [x19, #N_KIDS]
        cbz     x0, 2f
        mov     x2, x20
        MSG     "objectAtIndex:"
        LEAVE
2:      mov     x0, x21
        bl      _ac_placeholder
        LEAVE

// - (BOOL)outlineView:(NSOutlineView *)ov isItemExpandable:(id)item
        .p2align 2
_m_ol_expandable:
        ENTER
        mov     x0, #0
        cbz     x3, 2f
        FLD     x19, x3
        ldr     x9, [x19, #N_KIND]
        cbz     x9, 1f                          // runs
        cmp     x9, #1                          // jobs with steps
        b.ne    2f
        ldr     x0, [x19, #N_KIDS]
        MSG     "count"
        cmp     x0, #0
        cset    x0, ne
        LEAVE
1:      mov     x0, #1
2:      LEAVE

// - (id)outlineView:objectValueForTableColumn:byItem:
        .p2align 2
_m_ol_value:
        mov     x0, #0
        cbz     x4, 1f
        FLD     x9, x4
        ldr     x0, [x9, #N_TITLE]
1:      ret

        .p2align 2
_m_ol_sel_changed:
        ENTER
        bl      _ac_show_selected
        LEAVE

// - (void)outlineViewItemDidExpand:(NSNotification *)n     load a run's jobs
        .p2align 2
_m_ol_expanded:
        ENTER
        mov     x0, x2
        MSG     "userInfo"
        NSSTR   x2, "NSObject"
        MSG     "objectForKey:"
        mov     x19, x0
        cbz     x19, 1f
        FLD     x9, x19
        ldr     x10, [x9, #N_KIND]
        cbnz    x10, 1f
        LOAD    x9, _g_ac_sync                  // snapshot tests load it themselves
        cbnz    x9, 1f
        mov     x0, x19
        bl      _ac_wants_jobs
        cbz     x0, 1f
        mov     x0, #1
        bl      _ac_poll
1:      LEAVE

// - (void)acOpen:(id)sender      double-click / context menu: open on github.com
        .p2align 2
_m_ac_open:
        ENTER
        LOAD    x0, g_ac_outline
        MSG     "clickedRow"
        mov     x19, x0
        tbz     x19, #63, 1f
        LOAD    x0, g_ac_outline
        MSG     "selectedRow"
        mov     x19, x0
        tbnz    x19, #63, 9f
1:      LOAD    x0, g_ac_outline
        mov     x2, x19
        MSG     "itemAtRow:"
        cbz     x0, 9f
        bl      _ac_url
        mov     x20, x0
        MSG     "length"
        cbz     x0, 9f
        CLS     x0, NSURL
        mov     x2, x20
        MSG     "URLWithString:"
        cbz     x0, 9f
        mov     x20, x0
        CLS     x0, NSWorkspace
        MSG     "sharedWorkspace"
        mov     x2, x20
        MSG     "openURL:"
9:      LEAVE

// - (void)acRefresh:(id)sender    ↻ button / context menu
        .p2align 2
_m_ac_refresh:
        ENTER
        LOAD    x0, g_ac_errs                   // let failed log downloads try again
        MSG     "removeAllObjects"
        mov     x0, #1
        bl      _ac_poll
        bl      _ac_show_selected
        LEAVE

// - (void)acPoll:(id)unused      timer
        .p2align 2
_m_ac_poll:
        ENTER
        mov     x0, #1
        bl      _ac_poll
        LEAVE

// - (void)acBg:(NSArray *)req     background thread: [branch, run ids, gen]
// -> acDone: [branch, status, runs JSON (or error text), {run id: jobs JSON}, gen]
        .p2align 2
_m_ac_bg:
        ENTER   64
        mov     x19, x2
        bl      _objc_autoreleasePoolPush
        mov     x20, x0
        ZBUF    0
        mov     x0, x19
        mov     x2, #0
        MSG     "objectAtIndex:"
        mov     x21, x0                         // branch
        mov     x0, x19
        mov     x2, #1
        MSG     "objectAtIndex:"
        mov     x22, x0                         // run ids
        mov     x0, x21
        MSG     "UTF8String"
        mov     x1, sp
        bl      _gh_runs
        mov     x23, x0
        mov     x0, sp
        mov     w1, #'['
        mov     w2, #']'
        mov     x3, x23
        bl      _ac_json_data
        mov     x24, x0
        CLS     x0, NSMutableDictionary
        MSG     "dictionary"
        mov     x25, x0
        cbnz    x23, 3f
        mov     x0, x22
        MSG     "count"
        mov     x26, x0
        mov     x27, #0
1:      cmp     x27, x26
        b.hs    3f
        mov     x0, x22
        mov     x2, x27
        MSG     "objectAtIndex:"
        mov     x28, x0
        add     x27, x27, #1
        mov     x0, sp
        bl      _buf_clear
        mov     x0, x28
        MSG     "stringValue"
        MSG     "UTF8String"
        mov     x1, sp
        bl      _gh_jobs
        cbnz    x0, 1b
        mov     x0, sp
        mov     w1, #'{'
        mov     w2, #'}'
        mov     x3, #0
        bl      _ac_json_data
        mov     x2, x0
        mov     x3, x28
        mov     x0, x25
        MSG     "setObject:forKey:"
        b       1b
3:      mov     x0, sp
        bl      _buf_free
        str     x21, [sp, #24]
        CLS     x0, NSNumber
        mov     x2, x23
        MSG     "numberWithLongLong:"
        str     x0, [sp, #32]
        stp     x24, x25, [sp, #40]
        mov     x0, x19
        mov     x2, #2
        MSG     "objectAtIndex:"
        str     x0, [sp, #56]
        CLS     x0, NSArray
        add     x2, sp, #24
        mov     x3, #5
        MSG     "arrayWithObjects:count:"
        mov     x3, x0
        LOAD    x0, g_ac_ctl
        SEL     x2, "acDone:"
        LOAD    x4, _g_ac_sync
        MSG     "performSelectorOnMainThread:withObject:waitUntilDone:"
        mov     x0, x20
        bl      _objc_autoreleasePoolPop
        LEAVE

// - (void)acDone:(NSArray *)res      main thread
        .p2align 2
_m_ac_done:
        ENTER
        mov     x19, x2
        STORE   xzr, g_ac_busy
        bl      _CFAbsoluteTimeGetCurrent
        ADDR    x9, g_ac_last
        str     d0, [x9]
        mov     x0, x19
        mov     x2, #0
        MSG     "objectAtIndex:"
        mov     x20, x0
        mov     x0, x19                         // asked by another tab: stale
        mov     x2, #4
        MSG     "objectAtIndex:"
        MSG     "unsignedLongLongValue"
        LOAD    x9, g_ac_gen
        cmp     x0, x9
        b.ne    Lad_stale
        LOAD    x0, g_ac_branch                 // branch changed meanwhile: stale
        cbz     x0, Lad_stale
        mov     x2, x20
        MSG     "isEqual:"
        tst     w0, #0xff
        b.eq    Lad_stale
        mov     x0, x19
        mov     x2, #1
        MSG     "objectAtIndex:"
        MSG     "longLongValue"
        mov     x21, x0
        mov     x0, x19
        mov     x2, #2
        MSG     "objectAtIndex:"
        mov     x22, x0
        mov     x0, x19
        mov     x2, #3
        MSG     "objectAtIndex:"
        mov     x23, x0
        cbnz    x21, Lad_error
        CLS     x0, NSJSONSerialization
        mov     x2, x22
        mov     x3, #0
        mov     x4, #0
        MSG     "JSONObjectWithData:options:error:"
        mov     x24, x0
        cbz     x24, Lad_bad
        CLS     x2, NSArray
        MSG     "isKindOfClass:"
        tst     w0, #0xff
        b.eq    Lad_bad
        mov     x0, x24
        bl      _ac_update_runs
        mov     x0, x23
        bl      _ac_update_jobs
        bl      _ac_reload
        LOAD    x0, g_ac_header
        mov     x2, #0
        MSG     "setToolTip:"
        LOAD    x0, g_ac_runs
        MSG     "count"
        mov     x9, x0
        mov     x0, #0
        cbnz    x9, 1f
        USTR    "No workflow runs on this branch yet."
1:      bl      _ac_set_msg
        bl      _ac_show_selected
        b       Lad_next
Lad_bad:
        USTR    "Unexpected output from gh."
        mov     x24, x0
        b       2f
Lad_error:
        mov     x0, x21
        mov     x1, x22
        bl      _ac_error_text
        mov     x24, x0
2:      LOAD    x0, g_ac_header                 // keep the runs we have; hover for why
        mov     x2, x24
        MSG     "setToolTip:"
        LOAD    x0, g_ac_runs
        MSG     "count"
        cbnz    x0, Lad_next
        mov     x0, x24
        bl      _ac_set_msg
Lad_next:
        LOAD    x9, g_ac_again
        cbz     x9, 3f
        STORE   xzr, g_ac_again
        mov     x0, #1
        bl      _ac_poll
        LEAVE
3:      bl      _ac_any_active
        LOAD    x9, g_ac_boost
        orr     x10, x0, x9
        cbz     x9, 4f
        sub     x9, x9, #1
        STORE   x9, g_ac_boost
4:      mov     x0, #POLL_IDLE
        cbz     x10, 5f
        mov     x0, #POLL_ACTIVE
5:      bl      _ac_schedule
        LEAVE
Lad_stale:
        STORE   xzr, g_ac_again
        mov     x0, #1
        bl      _ac_poll
        LEAVE

// - (void)acBgLog:(NSArray *)req     background: [key, kind, id, gen]
// -> acLogDone: [key, status, output, gen]
        .p2align 2
_m_ac_bg_log:
        ENTER   64
        mov     x19, x2
        bl      _objc_autoreleasePoolPush
        mov     x20, x0
        ZBUF    0
        mov     x0, x19
        mov     x2, #1
        MSG     "objectAtIndex:"
        MSG     "unsignedLongLongValue"
        mov     x21, x0
        mov     x0, x19
        mov     x2, #2
        MSG     "objectAtIndex:"
        MSG     "UTF8String"
        mov     x1, x0
        mov     x0, x21
        mov     x2, sp
        bl      _gh_log
        mov     x21, x0
        mov     x0, x19
        mov     x2, #0
        MSG     "objectAtIndex:"
        str     x0, [sp, #24]
        CLS     x0, NSNumber
        mov     x2, x21
        MSG     "numberWithLongLong:"
        str     x0, [sp, #32]
        CLS     x0, NSData
        ldp     x2, x3, [sp]
        MSG     "dataWithBytes:length:"
        str     x0, [sp, #40]
        mov     x0, sp
        bl      _buf_free
        mov     x0, x19
        mov     x2, #3
        MSG     "objectAtIndex:"
        str     x0, [sp, #48]
        CLS     x0, NSArray
        add     x2, sp, #24
        mov     x3, #4
        MSG     "arrayWithObjects:count:"
        mov     x3, x0
        LOAD    x0, g_ac_ctl
        SEL     x2, "acLogDone:"
        LOAD    x4, _g_ac_sync
        MSG     "performSelectorOnMainThread:withObject:waitUntilDone:"
        mov     x0, x20
        bl      _objc_autoreleasePoolPop
        LEAVE

// - (void)acLogDone:(NSArray *)res      main thread
        .p2align 2
_m_ac_log_done:
        ENTER
        mov     x19, x2
        STORE   xzr, g_ac_log_busy
        mov     x0, x19                         // fetched for another tab: drop it
        mov     x2, #3
        MSG     "objectAtIndex:"
        MSG     "unsignedLongLongValue"
        LOAD    x9, g_ac_gen
        cmp     x0, x9
        b.ne    2f
        mov     x0, x19
        mov     x2, #0
        MSG     "objectAtIndex:"
        mov     x20, x0                         // key
        mov     x0, x19
        mov     x2, #1
        MSG     "objectAtIndex:"
        MSG     "longLongValue"
        mov     x21, x0
        mov     x0, x19
        mov     x2, #2
        MSG     "objectAtIndex:"
        mov     x22, x0
        cbnz    x21, 1f
        LOAD    x0, g_ac_logs                   // logs can be big: keep the last few
        MSG     "count"
        cmp     x0, #16
        b.lo    3f
        LOAD    x0, g_ac_logs
        MSG     "removeAllObjects"
3:      LOAD    x0, g_ac_logs
        mov     x2, x22
        mov     x3, x20
        MSG     "setObject:forKey:"
        b       2f
1:      mov     x0, x21
        mov     x1, x22
        bl      _ac_error_text
        mov     x2, x0
        LOAD    x0, g_ac_errs
        mov     x3, x20
        MSG     "setObject:forKey:"
2:      bl      _ac_show_selected               // shows it, or starts the next download
        LEAVE

// ==================================================================== setup

// void ac_register(Class controller)     (before objc_registerClassPair)
        .globl  _ac_register
        .p2align 2
_ac_register:
        ENTER
        mov     x20, x0
        METHOD  "outlineView:numberOfChildrenOfItem:", _m_ol_count, "q@:@@"
        METHOD  "outlineView:child:ofItem:", _m_ol_child, "@@:@q@"
        METHOD  "outlineView:isItemExpandable:", _m_ol_expandable, "B@:@@"
        METHOD  "outlineView:objectValueForTableColumn:byItem:", _m_ol_value, "@@:@@@"
        METHOD  "outlineViewSelectionDidChange:", _m_ol_sel_changed, "v@:@"
        METHOD  "outlineViewItemDidExpand:", _m_ol_expanded, "v@:@"
        METHOD  "acOpen:", _m_ac_open, "v@:@"
        METHOD  "acRefresh:", _m_ac_refresh, "v@:@"
        METHOD  "acPoll:", _m_ac_poll, "v@:@"
        METHOD  "acBg:", _m_ac_bg, "v@:@"
        METHOD  "acDone:", _m_ac_done, "v@:@"
        METHOD  "acBgLog:", _m_ac_bg_log, "v@:@"
        METHOD  "acLogDone:", _m_ac_log_done, "v@:@"
        CLS     x0, NSObject                    // the tree item class
        CSTR    x1, "PlumbNode"
        mov     x2, #0
        bl      _objc_allocateClassPair
        mov     x19, x0
        bl      _objc_registerClassPair
        STORE   x19, g_ac_node_cls
        mov     x0, x19
        bl      _class_getInstanceSize
        STORE   x0, g_ac_isz
        LEAVE

// One status icon: an SF Symbol in a text attachment, so it can sit in
// the outline's attributed titles.
// ac_icon(NSString *symbol, u64 colorIndex, u64 filled, u64 state)
        .p2align 2
_ac_icon:
        ENTER   16
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        CLS     x0, NSImage
        mov     x2, x19
        mov     x3, #0
        MSG     "imageWithSystemSymbolName:accessibilityDescription:"
        mov     x23, x0
        cbnz    x23, 1f
        CLS     x0, NSImage
        NSSTR   x2, "circle"
        mov     x3, #0
        MSG     "imageWithSystemSymbolName:accessibilityDescription:"
        mov     x23, x0
1:      cbz     x21, 2f                         // filled: white mark on a colored disc
        CLS     x0, NSColor
        MSG     "whiteColor"
        str     x0, [sp]
        ADDR    x9, _g_colors
        ldr     x0, [x9, x20, lsl #3]
        str     x0, [sp, #8]
        mov     x3, #2
        b       3f
2:      ADDR    x9, _g_colors
        ldr     x0, [x9, x20, lsl #3]
        str     x0, [sp]
        mov     x3, #1
3:      CLS     x0, NSArray
        mov     x2, sp
        MSG     "arrayWithObjects:count:"
        mov     x2, x0
        CLS     x0, NSImageSymbolConfiguration
        MSG     "configurationWithPaletteColors:"
        mov     x2, x0
        mov     x0, x23
        MSG     "imageWithSymbolConfiguration:"
        cbz     x0, 4f
        mov     x23, x0
4:      CLS     x0, NSTextAttachment
        MSG     "new"
        mov     x24, x0
        mov     x2, x23
        MSG     "setImage:"
        RECT    0, -3, 14, 14
        mov     x0, x24
        MSG     "setBounds:"
        CLS     x0, NSAttributedString
        mov     x2, x24
        MSG     "attributedStringWithAttachment:"
        MSG     "retain"
        ADDR    x9, g_ac_icons
        str     x0, [x9, x22, lsl #3]
        MSGTO   x24, "release"
        LEAVE

// void ac_build(NSView *pane, id controller)
// The panel: header + ↻, the outline, and a note for the empty states.
        .globl  _ac_build
        .p2align 2
_ac_build:
        ENTER   16
        mov     x19, x0
        STORE   x1, g_ac_ctl
        mov     x0, x19
        MSG     "bounds"
        stp     d2, d3, [sp]                    // width, height

        CLS     x0, NSMutableArray              // state
        MSG     "new"
        STORE   x0, g_ac_runs
        CLS     x0, NSMutableDictionary
        MSG     "new"
        STORE   x0, g_ac_run_nodes
        CLS     x0, NSMutableDictionary
        MSG     "new"
        STORE   x0, g_ac_job_nodes
        CLS     x0, NSMutableDictionary
        MSG     "new"
        STORE   x0, g_ac_logs
        CLS     x0, NSMutableDictionary
        MSG     "new"
        STORE   x0, g_ac_errs

        CLS     x0, NSMutableParagraphStyle     // text attributes
        MSG     "new"
        STORE   x0, g_ac_para
        mov     x2, #4                          // NSLineBreakByTruncatingTail
        MSG     "setLineBreakMode:"
        CLS     x0, NSFont
        FLOAT   d0, 13
        MSG     "systemFontOfSize:"
        mov     x20, x0
        mov     x0, x20
        COLOR   x1, COL_TEXT
        bl      _attrs
        STORE   x0, g_ac_attr_name
        mov     x0, x20
        COLOR   x1, COL_DIM
        bl      _attrs
        STORE   x0, g_ac_attr_dim
        CLS     x0, NSFont
        FLOAT   d0, 11
        MSG     "systemFontOfSize:"
        COLOR   x1, COL_DIM
        bl      _attrs
        STORE   x0, g_ac_attr_sub

        ICON    ST_OK,      "checkmark.circle.fill",       COL_OK,      1
        ICON    ST_FAIL,    "xmark.circle.fill",           COL_ERR,     1
        ICON    ST_CANCEL,  "slash.circle",                COL_DIM,     0
        ICON    ST_SKIP,    "slash.circle",                COL_DIM,     0
        ICON    ST_RUN,     "smallcircle.filled.circle",   COL_RUNNING, 0
        ICON    ST_QUEUE,   "circle.dashed",               COL_DIM,     0
        ICON    ST_ATTN,    "exclamationmark.circle.fill", COL_RUNNING, 1
        ICON    ST_NEUTRAL, "minus.circle",                COL_DIM,     0

        NSSTR   x0, "GITHUB ACTIONS"            // header
        mov     x1, #11
        mov     x2, #1
        bl      _make_label
        mov     x20, x0
        STORE   x20, g_ac_header
        COLOR   x2, COL_DIM
        MSG     "setTextColor:"
        ldp     d2, d3, [sp]
        FLOAT   d4, 22
        fsub    d1, d3, d4
        FLOAT   d4, 50
        fsub    d2, d2, d4
        FLOAT   d0, 14
        FLOAT   d3, 16
        mov     x0, x20
        mov     x1, x19
        mov     x2, #10
        bl      _place

        CLS     x0, NSImage                     // ↻
        NSSTR   x2, "arrow.clockwise"
        NSSTR   x3, "Refresh"
        MSG     "imageWithSystemSymbolName:accessibilityDescription:"
        mov     x2, x0
        LOAD    x3, g_ac_ctl
        SEL     x4, "acRefresh:"
        CLS     x0, NSButton
        MSG     "buttonWithImage:target:action:"
        mov     x20, x0
        mov     x2, #0
        MSG     "setBordered:"
        mov     x0, x20
        NSSTR   x2, "Refresh GitHub Actions"
        MSG     "setToolTip:"
        ldp     d2, d3, [sp]
        FLOAT   d4, 32
        fsub    d0, d2, d4
        FLOAT   d4, 25
        fsub    d1, d3, d4
        FLOAT   d2, 22
        FLOAT   d3, 22
        mov     x0, x20
        mov     x1, x19
        mov     x2, #9
        bl      _place

        CLS     x0, NSScrollView                // the tree
        MSG     "alloc"
        RECT    0, 0, 300, 200
        MSG     "initWithFrame:"
        mov     x21, x0
        mov     x2, #1
        MSG     "setHasVerticalScroller:"
        mov     x0, x21
        mov     x2, #0
        MSG     "setBorderType:"
        CLS     x0, NSOutlineView
        MSG     "alloc"
        RECT    0, 0, 300, 200
        MSG     "initWithFrame:"
        mov     x22, x0
        STORE   x22, g_ac_outline
        CLS     x0, NSTableColumn
        MSG     "alloc"
        NSSTR   x2, "run"
        MSG     "initWithIdentifier:"
        mov     x23, x0
        FLOAT   d0, 280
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
        mov     x0, x22
        mov     x2, x23
        MSG     "setOutlineTableColumn:"
        mov     x0, x22
        mov     x2, #0
        MSG     "setHeaderView:"
        mov     x0, x22
        FLOAT   d0, 20
        MSG     "setRowHeight:"
        mov     x0, x22
        mov     x2, #5                          // the column takes the width
        MSG     "setColumnAutoresizingStyle:"
        mov     x0, x22
        mov     x2, #0
        MSG     "setAutoresizesOutlineColumn:"
        mov     x0, x22
        mov     x2, #1                          // NSTableViewStyleFullWidth
        MSG     "setStyle:"
        mov     x0, x22
        LOAD    x2, g_ac_ctl
        MSG     "setDataSource:"
        mov     x0, x22
        LOAD    x2, g_ac_ctl
        MSG     "setDelegate:"
        mov     x0, x22
        LOAD    x2, g_ac_ctl
        MSG     "setTarget:"
        mov     x0, x22
        SEL     x2, "acOpen:"
        MSG     "setDoubleAction:"
        CLS     x0, NSMenu                      // right-click menu
        MSG     "new"
        mov     x24, x0
        NSSTR   x2, "Open on GitHub"
        SEL     x3, "acOpen:"
        NSSTR   x4, ""
        MSG     "addItemWithTitle:action:keyEquivalent:"
        LOAD    x2, g_ac_ctl
        MSG     "setTarget:"
        mov     x0, x24
        NSSTR   x2, "Refresh"
        SEL     x3, "acRefresh:"
        NSSTR   x4, ""
        MSG     "addItemWithTitle:action:keyEquivalent:"
        LOAD    x2, g_ac_ctl
        MSG     "setTarget:"
        mov     x0, x22
        mov     x2, x24
        MSG     "setMenu:"
        mov     x0, x21
        mov     x2, x22
        MSG     "setDocumentView:"
        ldp     d2, d3, [sp]
        FLOAT   d4, 28
        fsub    d3, d3, d4
        FLOAT   d0, 0
        FLOAT   d1, 0
        mov     x0, x21
        mov     x1, x19
        mov     x2, #18
        bl      _place

        USTR    "Loading workflow runs…"        // note for the empty states
        mov     x2, x0
        CLS     x0, NSTextField
        MSG     "wrappingLabelWithString:"
        mov     x20, x0
        STORE   x20, g_ac_msg
        CLS     x0, NSFont
        FLOAT   d0, 11
        MSG     "systemFontOfSize:"
        mov     x2, x0
        mov     x0, x20
        MSG     "setFont:"
        mov     x0, x20
        COLOR   x2, COL_DIM
        MSG     "setTextColor:"
        ldp     d2, d3, [sp]
        FLOAT   d4, 100
        fsub    d1, d3, d4
        FLOAT   d4, 28
        fsub    d2, d2, d4
        FLOAT   d0, 14
        FLOAT   d3, 66
        mov     x0, x20
        mov     x1, x19
        mov     x2, #10
        bl      _place
        LEAVE

// ==================================================================== test hooks (--snapshot)

// --expand N: open run N and its jobs (loading them right away)
        .globl  _ac_snap_expand
        .p2align 2
_ac_snap_expand:
        ENTER
        mov     x19, x0
        LOAD    x0, g_ac_runs
        MSG     "count"
        cmp     x19, x0
        b.hs    2f
        LOAD    x0, g_ac_runs
        mov     x2, x19
        MSG     "objectAtIndex:"
        mov     x20, x0
        LOAD    x0, g_ac_outline
        mov     x2, x20
        MSG     "expandItem:"
        mov     x0, #1
        bl      _ac_poll
        FLD     x9, x20
        ldr     x21, [x9, #N_KIDS]
        mov     x0, x21
        MSG     "count"
        mov     x22, x0
        mov     x23, #0
1:      cmp     x23, x22
        b.hs    2f
        mov     x0, x21
        mov     x2, x23
        MSG     "objectAtIndex:"
        mov     x2, x0
        LOAD    x0, g_ac_outline
        MSG     "expandItem:"
        add     x23, x23, #1
        b       1b
2:      mov     x0, #1                          // one more poll, like the next timer tick:
        bl      _ac_poll                        // the tree must stay open across reloads
        LEAVE

// --action-row N: select tree row N (its log / summary shows on the right)
        .globl  _ac_snap_select
        .p2align 2
_ac_snap_select:
        ENTER
        mov     x2, x0
        CLS     x0, NSIndexSet
        MSG     "indexSetWithIndex:"
        mov     x2, x0
        LOAD    x0, g_ac_outline
        mov     x3, #0
        MSG     "selectRowIndexes:byExtendingSelection:"
        mov     x0, #1                          // and it survives a reload
        bl      _ac_poll
        LEAVE

// ==================================================================== data
        .section __DATA,__const
        .p2align 3
l_words:                                        // ST_* -> state in words
        .quad   l_w_ok, l_w_fail, l_w_cancel, l_w_skip, l_w_run, l_w_queue, l_w_attn, l_w_neutral
l_glyphs:                                       // ST_* -> glyph in the live summary
        .quad   l_g_ok, l_g_fail, l_g_skip, l_g_skip, l_g_run, l_g_queue, l_g_attn, l_g_neutral

        .section __TEXT,__const
l_glyph_colors:
        .byte   COL_OK, COL_ERR, COL_DIM, COL_DIM, COL_RUNNING, COL_DIM, COL_RUNNING, COL_DIM

        .section __TEXT,__cstring,cstring_literals
l_w_ok:         .asciz "succeeded"
l_w_fail:       .asciz "failed"
l_w_cancel:     .asciz "cancelled"
l_w_skip:       .asciz "skipped"
l_w_run:        .asciz "in progress"
l_w_queue:      .asciz "queued"
l_w_attn:       .asciz "needs attention"
l_w_neutral:    .asciz "finished"
l_g_ok:         .asciz "✓"
l_g_fail:       .asciz "✕"
l_g_skip:       .asciz "⊘"
l_g_run:        .asciz "●"
l_g_queue:      .asciz "○"
l_g_attn:       .asciz "!"
l_g_neutral:    .asciz "–"

        .data
        .p2align 3
        .globl  _g_right_actions
_g_right_actions:       .quad 0         // 1: the right pane shows a tree item
        .globl  _g_ac_sync
_g_ac_sync:             .quad 0         // snapshot tests: run gh synchronously
g_ac_ctl:               .quad 0
g_ac_node_cls:          .quad 0
g_ac_isz:               .quad 8         // PlumbNode instance size (fields follow)
g_ac_outline:           .quad 0
g_ac_header:            .quad 0
g_ac_msg:               .quad 0
g_ac_runs:              .quad 0         // NSMutableArray of run nodes, newest first
g_ac_run_nodes:         .quad 0         // NSMutableDictionary id -> node
g_ac_job_nodes:         .quad 0
g_ac_logs:              .quad 0         // NSMutableDictionary "r1"/"j2" -> NSData
g_ac_errs:              .quad 0         //                              -> NSString
g_ac_branch:            .quad 0         // NSString (retained), nil = no branch
g_ac_started:           .quad 0         // ac_set_branch has run once
g_ac_busy:              .quad 0
g_ac_again:             .quad 0
g_ac_last:              .double 0.0     // when the last poll finished
g_ac_boost:             .quad 0         // polls left at the fast rate after a push
g_ac_log_busy:          .quad 0
g_ac_reloading:         .quad 0
g_ac_shown:             .quad 0         // node shown on the right
g_ac_shown_mode:        .quad 0         // 0 summary, 1 log, 2 error, 3 loading
g_ac_view:              .space 24       // buf: summary text last shown
g_ac_para:              .quad 0
g_ac_attr_name:         .quad 0
g_ac_attr_dim:          .quad 0
g_ac_attr_sub:          .quad 0
g_ac_icons:             .space ST_COUNT * 8
g_ac_gen:               .quad 0         // bumped whenever the active tab changes

// Per tab (swapped by tabs.s). Not here, because they belong to whatever is
// in flight rather than to a tab: g_ac_busy, g_ac_again, g_ac_log_busy.
Lac_tab_vars:
        .quad   _g_right_actions, 8
        .quad   g_ac_outline, 8
        .quad   g_ac_header, 8
        .quad   g_ac_msg, 8
        .quad   g_ac_runs, 8
        .quad   g_ac_run_nodes, 8
        .quad   g_ac_job_nodes, 8
        .quad   g_ac_logs, 8
        .quad   g_ac_errs, 8
        .quad   g_ac_branch, 8
        .quad   g_ac_started, 8
        .quad   g_ac_last, 8
        .quad   g_ac_boost, 8
        .quad   g_ac_reloading, 8
        .quad   g_ac_shown, 8
        .quad   g_ac_shown_mode, 8
        .quad   g_ac_view, 24
Lac_tab_vars_end:

        .subsections_via_symbols
