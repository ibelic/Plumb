// git.s — running git (and gh) and understanding git's output.
//
// Commands are started with posix_spawnp (no shell, so paths and commit
// messages never need quoting): stdin is /dev/null, stdout (and optionally
// stderr) goes into a pipe that we read into a buf. Every command runs with
// the repository root as its working directory. POSIX_SPAWN_CLOEXEC_DEFAULT
// keeps one command's pipe out of another that starts at the same time on
// another thread (gh runs in the background while the UI runs git status).
//
// A status entry (built by _git_parse_status) is 16 bytes:
//      struct entry { const char *path; u32 len; u32 code; };
// path points into the raw `git status -z` buffer (NUL-terminated there).
// code: 'M' modified, 'A' added, 'D' deleted, 'U' untracked, 'C' conflict.

        .include "macros.inc"

// argv-building helpers: the argv array lives at [sp] of the caller's frame
.macro ARG idx, text
        CSTR    x9, "\text"
        str     x9, [sp, #(\idx * 8)]
.endm
.macro ARGR idx, reg
        str     \reg, [sp, #(\idx * 8)]
.endm
.macro ARGEND idx
        str     xzr, [sp, #(\idx * 8)]
.endm

        .text

// --------------------------------------------------------------------
// void git_set_root(const char *root)       (copied)
        .globl  _git_set_root
        .p2align 2
_git_set_root:
        stp     x29, x30, [sp, #-16]!
        mov     x29, sp
        bl      _strdup
        STORE   x0, _g_git_root
        ldp     x29, x30, [sp], #16
        ret

// const char *git_root(void)
        .globl  _git_root
        .p2align 2
_git_root:
        LOAD    x0, _g_git_root
        ret

// --------------------------------------------------------------------
// i64 git_run_in(const char *cwd, const char **argv, buf *out, u64 flags
//                [, const char *input])
//   argv[0] is the program ("git", "gh"), looked up in PATH.
//   flags bit 0: capture stderr as well (otherwise it goes to /dev/null)
//   flags bit 1: input = a file for its standard input (else /dev/null)
//   Appends output to `out` (NUL-terminated). Returns the exit status,
//   or -1 if the program could not be started or died from a signal.
//   A cwd "ssh://host/path" runs it on that host, in that folder (ssh_run).
        .globl  _git_run_in
        .p2align 2
_git_run_in:
        ENTER   32
        // locals: [sp+0] int fds[2]   [sp+8] file actions   [sp+16] pid   [sp+20] status
        //         [sp+24] spawn attributes
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        mov     x24, x4
        mov     x0, x19                         // on another machine?
        bl      _is_remote_root
        cbz     x0, 0f
        mov     x0, x19
        mov     x1, x20
        mov     x2, x21
        mov     x3, x22
        mov     x4, x24
        bl      _ssh_run
        LEAVE
0:      mov     x0, sp
        bl      _pipe
        cbnz    w0, Lgr_fail
        add     x0, sp, #8
        bl      _posix_spawn_file_actions_init
        add     x0, sp, #8                      // stdin  <- /dev/null (or the input)
        mov     w1, #0
        CSTR    x2, "/dev/null"
        tbz     x22, #1, Lgr_in
        mov     x2, x24
Lgr_in: mov     w3, #0                          // O_RDONLY
        mov     w4, #0
        bl      _posix_spawn_file_actions_addopen
        add     x0, sp, #8                      // stdout -> pipe
        ldr     w1, [sp, #4]
        mov     w2, #1
        bl      _posix_spawn_file_actions_adddup2
        tbz     x22, #0, 1f
        add     x0, sp, #8                      // stderr -> pipe
        ldr     w1, [sp, #4]
        mov     w2, #2
        bl      _posix_spawn_file_actions_adddup2
        b       2f
1:      add     x0, sp, #8                      // stderr -> /dev/null
        mov     w1, #2
        CSTR    x2, "/dev/null"
        mov     w3, #1                          // O_WRONLY
        mov     w4, #0
        bl      _posix_spawn_file_actions_addopen
2:      add     x0, sp, #8                      // child closes both pipe ends
        ldr     w1, [sp, #0]
        bl      _posix_spawn_file_actions_addclose
        add     x0, sp, #8
        ldr     w1, [sp, #4]
        bl      _posix_spawn_file_actions_addclose
        cbz     x19, 3f
        add     x0, sp, #8                      // child: chdir(cwd)
        mov     x1, x19
        bl      _posix_spawn_file_actions_addchdir_np
3:      add     x0, sp, #24
        bl      _posix_spawnattr_init
        add     x0, sp, #24                     // the child gets fds 0-2 and nothing else
        mov     w1, #0x4000                     // POSIX_SPAWN_CLOEXEC_DEFAULT
        bl      _posix_spawnattr_setflags
        bl      __NSGetEnviron
        ldr     x5, [x0]                        // envp
        add     x0, sp, #16                     // &pid
        ldr     x1, [x20]                       // argv[0]
        add     x2, sp, #8
        add     x3, sp, #24
        mov     x4, x20                         // argv
        bl      _posix_spawnp
        mov     w23, w0
        add     x0, sp, #24
        bl      _posix_spawnattr_destroy
        add     x0, sp, #8
        bl      _posix_spawn_file_actions_destroy
        ldr     w0, [sp, #4]
        bl      _close                          // parent never writes
        cbz     w23, Lgr_read
        ldr     w0, [sp, #0]
        bl      _close
        b       Lgr_fail
Lgr_read:
        mov     x0, x21
        mov     x1, #65536
        bl      _buf_reserve
        mov     x1, x0
        ldr     w0, [sp, #0]
        mov     x2, #65536
        bl      _read
        cmp     x0, #0
        b.gt    1f
        b.eq    Lgr_eof
        bl      ___error
        ldr     w0, [x0]
        cmp     w0, #4                          // EINTR: try again
        b.eq    Lgr_read
        b       Lgr_eof
1:      ldr     x1, [x21, #8]
        add     x1, x1, x0
        str     x1, [x21, #8]
        b       Lgr_read
Lgr_eof:
        ldr     w0, [sp, #0]
        bl      _close
        mov     x0, x21
        bl      _buf_terminate
Lgr_wait:
        ldr     w0, [sp, #16]
        add     x1, sp, #20
        mov     w2, #0
        bl      _waitpid
        cmn     w0, #1
        b.ne    1f
        bl      ___error
        ldr     w0, [x0]
        cmp     w0, #4
        b.eq    Lgr_wait
        b       Lgr_fail
1:      ldr     w0, [sp, #20]
        tst     w0, #0x7f                       // WIFEXITED
        b.ne    Lgr_fail
        ubfx    x0, x0, #8, #8                  // WEXITSTATUS
        LEAVE
Lgr_fail:
        mov     x0, #-1
        LEAVE

// i64 git_run(const char **argv, buf *out, u64 flags)   — in the repo root
        .globl  _git_run
        .p2align 2
_git_run:
        mov     x3, x2
        mov     x2, x1
        mov     x1, x0
        LOAD    x0, _g_git_root
        b       _git_run_in

// --------------------------------------------------------------------
// Remote folders: a root "ssh://[user@]host[:port]/path" ("/~/path": in the
// home folder) is on that host. Commands run there through ssh, in one
// shared connection (ControlMaster, kept a minute after the last command,
// closed when Plumb quits; its socket is /tmp/plumb-<pid>-<hash>) that never
// prompts (BatchMode: keys from the agent or ~/.ssh/config) and
// gives up quickly on a dead network. gh runs here instead, for the GitHub
// repository of the remote's origin (gh -R OWNER/NAME).

// u64 is_remote_root(const char *root)       "ssh://…"?
        .globl  _is_remote_root
        .p2align 2
_is_remote_root:
        cbz     x0, 1f
        stp     x29, x30, [sp, #-16]!
        mov     x29, sp
        CSTR    x1, "ssh://"
        mov     x2, #6
        bl      _strncmp
        cmp     w0, #0
        cset    x0, eq
        ldp     x29, x30, [sp], #16
        ret
1:      mov     x0, #0
        ret

// sh_quote(buf *b, const char *s)      'single quoted' for a POSIX shell
        .globl  _sh_quote
        .p2align 2
_sh_quote:
        ENTER
        mov     x19, x0
        mov     x20, x1
        mov     x0, x19
        mov     w1, #0x27                       // '
        bl      _buf_putc
1:      ldrb    w21, [x20], #1
        cbz     w21, 3f
        cmp     w21, #0x27                      // a ' inside: '\''
        b.ne    2f
        mov     x0, x19
        mov     w1, #0x27
        bl      _buf_putc
        mov     x0, x19
        mov     w1, #0x5c                       // backslash
        bl      _buf_putc
        mov     x0, x19
        mov     w1, #0x27
        bl      _buf_putc
2:      mov     x0, x19
        mov     w1, w21
        bl      _buf_putc
        b       1b
3:      mov     x0, x19
        mov     w1, #0x27
        bl      _buf_putc
        LEAVE

// i64 ssh_run(const char *root, const char **argv, buf *out, u64 flags, const char *input)
// git_run_in for a remote root: ssh HOST -- "cd 'PATH' && ENV exec 'ARG'..."
        .p2align 2
_ssh_run:
        ENTER   224                             // ssh's argv [sp]   the command [sp + 192]
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        mov     x23, x4
        add     x0, x19, #6                     // "ssh://HOST" | "/path"
        mov     w1, #'/'
        bl      _strchr
        mov     x24, x0
        cbnz    x24, 1f
        mov     x0, x19
        bl      _strlen
        add     x24, x19, x0                    // (no path: "")
1:      mov     x0, x19
        sub     x1, x24, x19
        bl      _strndup
        mov     x25, x0                         // ssh's destination
        ldr     x0, [x20]
        CSTR    x1, "gh"
        bl      _strcmp
        cbz     w0, Lsr_gh
        stp     xzr, xzr, [sp, #192]
        str     xzr, [sp, #208]
        ldrb    w9, [x24]
        cbz     w9, 3f                          // no folder: the home folder
        add     x0, sp, #192
        CSTR    x1, "cd "
        bl      _buf_puts
        ldrb    w9, [x24, #1]                   // "/~/x": ~/'x' (the shell expands ~)
        cmp     w9, #'~'
        b.ne    2f
        add     x0, sp, #192
        mov     w1, #'~'
        bl      _buf_putc
        ldrb    w9, [x24, #2]
        cbz     w9, 21f
        add     x0, sp, #192
        mov     w1, #'/'
        bl      _buf_putc
        add     x0, sp, #192
        add     x1, x24, #3
        bl      _sh_quote
        b       21f
2:      add     x0, sp, #192
        mov     x1, x24
        bl      _sh_quote
21:     add     x0, sp, #192
        CSTR    x1, " && "
        bl      _buf_puts
3:      add     x0, sp, #192                    // our git environment, there too
        CSTR    x1, "GIT_OPTIONAL_LOCKS=0 GIT_TERMINAL_PROMPT=0 GIT_LITERAL_PATHSPECS=1 exec"
        bl      _buf_puts
        mov     x26, x20
4:      ldr     x27, [x26], #8
        cbz     x27, 5f
        add     x0, sp, #192
        mov     w1, #' '
        bl      _buf_putc
        add     x0, sp, #192
        mov     x1, x27
        bl      _sh_quote
        b       4b
5:      add     x0, sp, #192
        bl      _buf_terminate
        ARG     0, "ssh"
        ARG     1, "-T"
        ARG     2, "-o"
        ARG     3, "BatchMode=yes"
        ARG     4, "-o"
        bl      _ssh_master
        ARGR    5, x0
        ARG     6, "-o"
        bl      _ssh_ctlpath
        ARGR    7, x0
        ARG     8, "-o"
        ARG     9, "ControlPersist=60"
        ARG     10, "-o"
        ARG     11, "ConnectTimeout=8"
        ARG     12, "-o"
        ARG     13, "ServerAliveInterval=10"
        ARG     14, "-o"
        ARG     15, "ServerAliveCountMax=2"
        ARGR    16, x25
        ARG     17, "--"
        ldr     x9, [sp, #192]
        ARGR    18, x9
        ARGEND  19
        mov     x0, #0
        mov     x1, sp
        mov     x2, x21
        mov     x3, x22
        mov     x4, x23
        bl      _git_run_in
        mov     x26, x0
        add     x0, sp, #192
        bl      _buf_free
        b       Lsr_done
Lsr_gh:                                         // gh: here, -R the origin's repository
        stp     xzr, xzr, [sp, #192]
        str     xzr, [sp, #208]
        ARG     0, "git"
        ARG     1, "remote"
        ARG     2, "get-url"
        ARG     3, "origin"
        ARGEND  4
        mov     x0, x19
        mov     x1, sp
        add     x2, sp, #192
        mov     x3, #0
        mov     x4, #0
        bl      _ssh_run
        mov     x27, x0
        mov     x26, #0                         // gh's argv, + -R OWNER/NAME
6:      ldr     x9, [x20, x26, lsl #3]
        cbz     x9, 7f
        str     x9, [sp, x26, lsl #3]
        add     x26, x26, #1
        cmp     x26, #16
        b.lo    6b
7:      cbnz    x27, 8f
        ldr     x0, [sp, #192]
        cbz     x0, 8f
        bl      _gh_repo_of_url
        cbz     x0, 8f
        CSTR    x10, "-R"
        str     x10, [sp, x26, lsl #3]
        add     x26, x26, #1
        str     x0, [sp, x26, lsl #3]
        add     x26, x26, #1
8:      str     xzr, [sp, x26, lsl #3]
        mov     x0, #0
        mov     x1, sp
        mov     x2, x21
        mov     x3, x22
        mov     x4, x23
        bl      _git_run_in
        mov     x26, x0
        add     x0, sp, #192
        bl      _buf_free
Lsr_done:
        mov     x0, x25
        bl      _free
        mov     x0, x26
        LEAVE

// ssh_init()      (at launch) this Plumb's ssh sockets: /tmp/plumb-<pid>-<hash>,
// so it closes its own at quit and never another Plumb's
        .globl  _ssh_init
        .p2align 2
_ssh_init:
        ENTER   32
        stp     xzr, xzr, [sp]
        str     xzr, [sp, #16]
        mov     x0, sp
        CSTR    x1, "plumb-"
        bl      _buf_puts
        bl      _getpid
        mov     x1, x0
        mov     x0, sp
        bl      _buf_put_dec
        mov     x0, sp
        mov     w1, #'-'
        bl      _buf_putc
        mov     x0, sp
        bl      _buf_terminate
        bl      _strdup
        STORE   x0, g_ssh_prefix                // "plumb-<pid>-"
        mov     x0, sp
        bl      _buf_clear
        mov     x0, sp
        CSTR    x1, "ControlPath=/tmp/"
        bl      _buf_puts
        mov     x0, sp
        LOAD    x1, g_ssh_prefix
        bl      _buf_puts
        mov     x0, sp
        CSTR    x1, "%C"
        bl      _buf_puts
        mov     x0, sp
        bl      _buf_terminate
        bl      _strdup
        STORE   x0, g_ssh_ctlpath
        mov     x0, sp
        bl      _buf_free
        adrp    x0, _ssh_close_all@PAGE         // however Plumb ends (Quit too:
        add     x0, x0, _ssh_close_all@PAGEOFF  // terminate: calls exit)
        bl      _atexit
        LEAVE

// const char *ssh_ctlpath()      "ControlPath=/tmp/plumb-<pid>-%C"
        .p2align 2
_ssh_ctlpath:
        LOAD    x0, g_ssh_ctlpath
        ret

// const char *ssh_master()      "ControlMaster=auto"; "=no" once Plumb is
// quitting, so a command still running then doesn't start a new connection
        .p2align 2
_ssh_master:
        LOAD    x9, g_ssh_closing
        cbnz    x9, 1f
        CSTR    x0, "ControlMaster=auto"
        ret
1:      CSTR    x0, "ControlMaster=no"
        ret

// ssh_close_all()      at exit (atexit): end the shared ssh connections,
// which would otherwise stay a minute (ControlPersist): ssh -O exit on each
// of this Plumb's sockets (any host: the open tabs', closed ones', the Open
// Remote window's), and no new ones from now on
        .p2align 2
_ssh_close_all:
        ENTER   96                              // argv [sp]   output [sp + 72]
        mov     x9, #1
        STORE   x9, g_ssh_closing
        LOAD    x9, g_ssh_prefix
        cbz     x9, 9f
        bl      _objc_autoreleasePoolPush
        mov     x24, x0
        CLS     x0, NSFileManager
        MSG     "defaultManager"
        NSSTR   x2, "/tmp"
        mov     x3, #0
        MSG     "contentsOfDirectoryAtPath:error:"
        mov     x19, x0
        MSG     "count"
        mov     x20, x0
        mov     x21, #0
1:      cmp     x21, x20
        b.hs    8f
        mov     x0, x19
        mov     x2, x21
        MSG     "objectAtIndex:"
        add     x21, x21, #1
        mov     x22, x0                         // "plumb-<our pid>-<hash>"
        LOAD    x0, g_ssh_prefix
        bl      _nsstr_utf8
        mov     x2, x0
        mov     x0, x22
        MSG     "hasPrefix:"
        tst     w0, #0xff
        b.eq    1b
        NSSTR   x0, "ControlPath=/tmp/"
        mov     x2, x22
        MSG     "stringByAppendingString:"
        MSG     "UTF8String"
        mov     x23, x0
        ARG     0, "ssh"
        ARG     1, "-o"
        ARG     2, "BatchMode=yes"
        ARG     3, "-o"
        ARGR    4, x23
        ARG     5, "-O"
        ARG     6, "exit"
        ARG     7, "plumb"                      // (any name: the socket is given)
        ARGEND  8
        stp     xzr, xzr, [sp, #72]
        str     xzr, [sp, #88]
        mov     x0, #0
        mov     x1, sp
        add     x2, sp, #72
        mov     x3, #0
        bl      _git_run_in
        add     x0, sp, #72
        bl      _buf_free
        b       1b
8:      mov     x0, x24
        bl      _objc_autoreleasePoolPop
9:      LEAVE

// char *gh_repo_of_url(char *url)      "OWNER/NAME" of a GitHub remote URL
// (git@github.com:o/n.git, https://github.com/o/n, ssh://git@github.com/o/n.git),
// cut out of url in place; 0 if it isn't GitHub
        .globl  _gh_repo_of_url
        .p2align 2
_gh_repo_of_url:
        ENTER
        CSTR    x1, "github.com"
        bl      _strstr
        cbz     x0, 8f
        add     x19, x0, #10
        ldrb    w9, [x19]
        cmp     w9, #':'
        b.eq    1f
        cmp     w9, #'/'
        b.ne    8f
1:      add     x19, x19, #1
        mov     x20, x19
2:      ldrb    w9, [x20]                       // up to a space / newline / the end
        cmp     w9, #' '
        b.ls    3f
        add     x20, x20, #1
        b       2b
3:      strb    wzr, [x20]
        sub     x9, x20, x19
        cbz     x9, 8f
        ldrb    w10, [x20, #-1]                 // without a trailing "/"
        cmp     w10, #'/'
        b.ne    4f
        sub     x20, x20, #1
        strb    wzr, [x20]
4:      sub     x9, x20, x19                    // and ".git"
        cmp     x9, #4
        b.ls    5f
        ldr     w10, [x20, #-4]
        mov     w11, #0x672e                    // ".git"
        movk    w11, #0x7469, lsl #16
        cmp     w10, w11
        b.ne    5f
        sub     x20, x20, #4
        strb    wzr, [x20]
5:      mov     x0, x19
        LEAVE
8:      mov     x0, #0
        LEAVE

// --------------------------------------------------------------------
// void buf_trim(buf *b)       drop trailing whitespace / newlines
        .globl  _buf_trim
        .p2align 2
_buf_trim:
        ldp     x1, x2, [x0]
1:      cbz     x2, 2f
        sub     x3, x2, #1
        ldrb    w4, [x1, x3]
        cmp     w4, #' '
        b.hi    2f
        mov     x2, x3
        b       1b
2:      str     x2, [x0, #8]
        b       _buf_terminate

// --------------------------------------------------------------------
// i64 git_toplevel(const char *dir, buf *out)   out = absolute repo root
        .globl  _git_toplevel
        .p2align 2
_git_toplevel:
        ENTER   48
        mov     x19, x0
        mov     x20, x1
        ARG     0, "git"
        ARG     1, "rev-parse"
        ARG     2, "--show-toplevel"
        ARGEND  3
        mov     x0, x19
        mov     x1, sp
        mov     x2, x20
        mov     x3, #0
        bl      _git_run_in
        mov     x21, x0
        mov     x0, x20
        bl      _buf_trim
        mov     x0, x21
        LEAVE

// i64 git_status(buf *out)       raw `git status --porcelain -z` output
// i64 git_status_in(const char *root, buf *out)     the same, in another repository
        .globl  _git_status
        .globl  _git_status_in
        .p2align 2
_git_status:
        mov     x1, x0
        LOAD    x0, _g_git_root
        b       _git_status_in
        .p2align 2
_git_status_in:
        ENTER   64
        mov     x19, x1
        mov     x20, x0
        ARG     0, "git"
        ARG     1, "status"
        ARG     2, "--porcelain=v1"
        ARG     3, "-z"
        ARG     4, "-uall"
        ARG     5, "--no-renames"
        ARGEND  6
        mov     x0, x20
        mov     x1, sp
        mov     x2, x19
        mov     x3, #0
        bl      _git_run_in
        LEAVE

// u64 git_parse_status(const buf *raw, buf *entries)  -> number of entries
        .globl  _git_parse_status
        .p2align 2
_git_parse_status:
        ENTER
        ldp     x19, x20, [x0]                  // p, len
        add     x20, x19, x20                   // end
        mov     x21, x1
        mov     x22, #0                         // count
Lps_loop:
        add     x0, x19, #3
        cmp     x0, x20
        b.hi    Lps_done
        ldrb    w23, [x19]                      // X (index)
        ldrb    w24, [x19, #1]                  // Y (work tree)
        add     x25, x19, #3                    // path
        mov     x0, x25
        mov     w1, #0
        sub     x2, x20, x25
        bl      _memchr
        cbnz    x0, 1f
        mov     x0, x20
1:      sub     x26, x0, x25                    // path length
        add     x19, x0, #1                     // next record
        // classify -> w27
        mov     w27, #'U'
        cmp     w23, #'?'
        b.eq    Lps_add
        cmp     w23, #'!'
        b.eq    Lps_loop                        // ignored file: skip
        mov     w27, #'C'
        cmp     w23, #'U'
        b.eq    Lps_add
        cmp     w24, #'U'
        b.eq    Lps_add
        cmp     w23, w24
        b.ne    2f
        cmp     w23, #'A'                       // AA / DD = conflict
        b.eq    Lps_add
        cmp     w23, #'D'
        b.eq    Lps_add
2:      mov     w27, #'D'
        cmp     w23, #'D'
        b.eq    Lps_add
        cmp     w24, #'D'
        b.eq    Lps_add
        mov     w27, #'A'
        cmp     w23, #'A'
        b.eq    Lps_add
        mov     w27, #'M'
Lps_add:
        mov     x0, x21
        mov     x1, #16
        bl      _buf_reserve
        str     x25, [x0]
        stp     w26, w27, [x0, #8]
        ldr     x1, [x21, #8]
        add     x1, x1, #16
        str     x1, [x21, #8]
        add     x22, x22, #1
        b       Lps_loop
Lps_done:
        mov     x0, x22
        LEAVE

// --------------------------------------------------------------------
// void git_branch(buf *out)       current branch, or "detached at <hash>"
        .globl  _git_branch
        .p2align 2
_git_branch:
        ENTER   48
        mov     x19, x0
        ARG     0, "git"
        ARG     1, "branch"
        ARG     2, "--show-current"
        ARGEND  3
        mov     x0, sp
        mov     x1, x19
        mov     x2, #0
        bl      _git_run
        mov     x0, x19
        bl      _buf_trim
        ldr     x0, [x19, #8]
        cbnz    x0, 1f
        mov     x0, x19
        CSTR    x1, "detached at "
        bl      _buf_puts
        ARG     0, "git"
        ARG     1, "rev-parse"
        ARG     2, "--short"
        ARG     3, "HEAD"
        ARGEND  4
        mov     x0, sp
        mov     x1, x19
        mov     x2, #0
        bl      _git_run
        mov     x0, x19
        bl      _buf_trim
1:      LEAVE

// u64 git_has_head(void)          1 if HEAD points at a commit
        .globl  _git_has_head
        .p2align 2
_git_has_head:
        ENTER   64
        stp     xzr, xzr, [sp, #40]             // temp buf at [sp+40]
        str     xzr, [sp, #56]
        ARG     0, "git"
        ARG     1, "rev-parse"
        ARG     2, "--verify"
        ARG     3, "-q"
        ARG     4, "HEAD^{commit}"
        ARGEND  5
        mov     x0, sp
        add     x1, sp, #40
        mov     x2, #0
        bl      _git_run
        mov     x19, x0
        add     x0, sp, #40
        bl      _buf_free
        cmp     x19, #0
        cset    x0, eq
        LEAVE

// void git_empty_tree(buf *out)   hash of the empty tree (diff base before 1st commit)
        .globl  _git_empty_tree
        .p2align 2
_git_empty_tree:
        ENTER   48
        mov     x19, x0
        ARG     0, "git"
        ARG     1, "hash-object"
        ARG     2, "-t"
        ARG     3, "tree"
        ARG     4, "--stdin"
        ARGEND  5
        mov     x0, sp
        mov     x1, x19
        mov     x2, #0
        bl      _git_run
        mov     x0, x19
        bl      _buf_trim
        LEAVE

// i64 git_diff_file(const char *path, u64 code, const char *base, buf *out)
// Whole-file unified diff of the working copy against `base` (HEAD).
// Untracked files are diffed against /dev/null.
        .globl  _git_diff_file
        .p2align 2
_git_diff_file:
        ENTER   96
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        ARG     0, "git"
        ARG     1, "diff"
        ARG     2, "--no-color"
        ARG     3, "--no-ext-diff"
        ARG     4, "-U100000"
        cmp     x20, #'U'
        b.ne    1f
        ARG     5, "--no-index"
        ARG     6, "--"
        ARG     7, "/dev/null"
        ARGR    8, x19
        ARGEND  9
        b       2f
1:      ARGR    5, x21
        ARG     6, "--"
        ARGR    7, x19
        ARGEND  8
2:      mov     x0, sp
        mov     x1, x22
        mov     x2, #0
        bl      _git_run
        LEAVE

// i64 git_commit_all(const char *message, buf *out)   git add -A && git commit
        .globl  _git_commit_all
        .p2align 2
_git_commit_all:
        ENTER   48
        mov     x19, x0
        mov     x20, x1
        ARG     0, "git"
        ARG     1, "add"
        ARG     2, "-A"
        ARGEND  3
        mov     x0, sp
        mov     x1, x20
        mov     x2, #1
        bl      _git_run
        cbnz    x0, 1f
        ARG     0, "git"
        ARG     1, "commit"
        ARG     2, "-m"
        ARGR    3, x19
        ARGEND  4
        mov     x0, sp
        mov     x1, x20
        mov     x2, #1
        bl      _git_run
1:      LEAVE

// i64 git_push(buf *out)    git push  (or push -u origin HEAD if no upstream)
        .globl  _git_push
        .p2align 2
_git_push:
        ENTER   64
        mov     x19, x0
        ARG     0, "git"
        ARG     1, "rev-parse"
        ARG     2, "--abbrev-ref"
        ARG     3, "--symbolic-full-name"
        ARG     4, "@{u}"
        ARGEND  5
        mov     x0, sp
        mov     x1, x19
        mov     x2, #0
        bl      _git_run
        mov     x20, x0
        mov     x0, x19
        bl      _buf_clear
        ARG     0, "git"
        ARG     1, "push"
        cbz     x20, 1f
        ARG     2, "-u"                         // no upstream yet
        ARG     3, "origin"
        ARG     4, "HEAD"
        ARGEND  5
        b       2f
1:      ARGEND  2
2:      mov     x0, sp
        mov     x1, x19
        mov     x2, #1
        bl      _git_run
        LEAVE

// u64 git_can_push(u64 counts[3])    what the Push button can do:
//   1  sync with the upstream: counts = {ahead, behind, 1} (one may be 0)
//   2  publish the branch to origin (no upstream yet: push -u origin HEAD)
//   3  publish it to a new GitHub repository (no upstream, no origin)
//   0  nothing: up to date (counts[2] = 1), detached HEAD or no commit yet
// counts: commits only HEAD has, commits only the upstream has (as of the
// last fetch), and whether there is an upstream.
        .globl  _git_can_push
        .p2align 2
_git_can_push:
        ENTER   96
        stp     xzr, xzr, [sp, #64]             // temp buf at [sp+64]
        str     xzr, [sp, #80]
        mov     x19, #0
        mov     x20, x0
        stp     xzr, xzr, [x20]
        str     xzr, [x20, #16]
        ARG     0, "git"
        ARG     1, "rev-list"
        ARG     2, "--left-right"
        ARG     3, "--count"
        ARG     4, "@{u}...HEAD"                // "behind<TAB>ahead"
        ARGEND  5
        mov     x0, sp
        add     x1, sp, #64
        mov     x2, #0
        bl      _git_run
        cbnz    x0, 1f
        mov     x9, #1
        str     x9, [x20, #16]                  // there is an upstream
        ldr     x0, [sp, #64]
        cbz     x0, 9f
        mov     x1, #0
        mov     w2, #10
        bl      _strtoul
        str     x0, [x20, #8]                   // behind
        mov     x21, x0
        ldr     x0, [sp, #64]
        mov     w1, #9
        bl      _strchr
        cbz     x0, 2f
        add     x0, x0, #1
        mov     x1, #0
        mov     w2, #10
        bl      _strtoul
        str     x0, [x20]                       // ahead
        orr     x21, x21, x0
2:      cmp     x21, #0
        cset    x19, ne
        b       9f
1:      add     x0, sp, #64                     // no upstream: on a branch, with a commit?
        bl      _buf_clear
        ARG     0, "git"
        ARG     1, "rev-parse"
        ARG     2, "-q"
        ARG     3, "--verify"
        ARG     4, "--symbolic-full-name"
        ARG     5, "HEAD"
        ARGEND  6
        mov     x0, sp
        add     x1, sp, #64
        mov     x2, #0
        bl      _git_run
        cbnz    x0, 9f                          // no commit yet
        ldr     x9, [sp, #72]
        cbz     x9, 9f
        ldr     x9, [sp, #64]                   // "refs/heads/…" (detached: "HEAD")
        ldrb    w9, [x9]
        cmp     w9, #'r'
        b.ne    9f
        add     x0, sp, #64                     // publish it: to origin, or (none
        bl      _buf_clear                      // yet) to a new GitHub repository
        ARG     0, "git"
        ARG     1, "remote"
        ARG     2, "get-url"
        ARG     3, "origin"
        ARGEND  4
        mov     x0, sp
        add     x1, sp, #64
        mov     x2, #0
        bl      _git_run
        cmp     x0, #0
        mov     x19, #2
        mov     x9, #3
        csel    x19, x19, x9, eq
9:      add     x0, sp, #64
        bl      _buf_free
        mov     x0, x19
        LEAVE

// i64 git_init(buf *out)     git init in the root: on branch main, unless
// init.defaultBranch says otherwise
        .globl  _git_init
        .p2align 2
_git_init:
        ENTER   48
        mov     x19, x0
        ARG     0, "git"
        ARG     1, "config"
        ARG     2, "--get"
        ARG     3, "init.defaultBranch"
        ARGEND  4
        mov     x0, sp
        mov     x1, x19
        mov     x2, #0
        bl      _git_run
        mov     x20, x0
        mov     x0, x19
        bl      _buf_clear
        ARG     0, "git"
        ARG     1, "init"
        ARGEND  2
        cbz     x20, 1f
        ARG     2, "-b"
        ARG     3, "main"
        ARGEND  4
1:      mov     x0, sp
        mov     x1, x19
        mov     x2, #1
        bl      _git_run
        LEAVE

// i64 git_ignored(const char *root, buf *out)    the files and folders ("dir/")
// git ignores, NUL-separated (a folder's contents aren't listed)
        .globl  _git_ignored
        .p2align 2
_git_ignored:
        ENTER   80
        mov     x19, x0
        mov     x20, x1
        ARG     0, "git"
        ARG     1, "ls-files"
        ARG     2, "-z"
        ARG     3, "--others"
        ARG     4, "--ignored"
        ARG     5, "--exclude-standard"
        ARG     6, "--directory"
        ARGEND  7
        mov     x0, x19
        mov     x1, sp
        mov     x2, x20
        mov     x3, #0
        bl      _git_run_in
        LEAVE

// i64 git_pull(buf *out)     git pull --autostash: uncommitted changes are put
// aside and back. It merges, unless the user's pull.rebase says to rebase.
        .globl  _git_pull
        .p2align 2
_git_pull:
        ENTER   48
        mov     x19, x0
        ARG     0, "git"
        ARG     1, "config"
        ARG     2, "--get"
        ARG     3, "pull.rebase"
        ARGEND  4
        mov     x0, sp
        mov     x1, x19
        mov     x2, #0
        bl      _git_run
        mov     x20, x0
        mov     x0, x19
        bl      _buf_clear
        ARG     0, "git"
        ARG     1, "pull"
        ARG     2, "--autostash"
        ARGEND  3
        cbz     x20, 1f                         // pull.rebase is set: as it says
        ARG     3, "--no-rebase"
        ARGEND  4
1:      mov     x0, sp
        mov     x1, x19
        mov     x2, #1
        bl      _git_run
        LEAVE

// i64 git_fetch(const char *root, buf *out)     git fetch --prune, in root
        .globl  _git_fetch
        .p2align 2
_git_fetch:
        ENTER   48
        mov     x19, x0
        mov     x20, x1
        ARG     0, "git"
        ARG     1, "fetch"
        ARG     2, "--prune"
        ARG     3, "--quiet"
        ARGEND  4
        mov     x0, x19
        mov     x1, sp
        mov     x2, x20
        mov     x3, #1
        bl      _git_run_in
        LEAVE

// i64 git_switch(const char *branch, u64 remote, buf *out)
//   git switch BRANCH; a remote one (origin/x): git switch --track origin/x
        .globl  _git_switch
        .p2align 2
_git_switch:
        ENTER   48
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        ARG     0, "git"
        ARG     1, "switch"
        cbz     x20, 1f
        ARG     2, "--track"
        ARGR    3, x19
        ARGEND  4
        b       2f
1:      ARGR    2, x19
        ARGEND  3
2:      mov     x0, sp
        mov     x1, x21
        mov     x2, #1
        bl      _git_run
        LEAVE

// i64 git_new_branch(const char *name, buf *out)     git switch -c NAME
        .globl  _git_new_branch
        .p2align 2
_git_new_branch:
        ENTER   48
        mov     x19, x0
        mov     x20, x1
        ARG     0, "git"
        ARG     1, "switch"
        ARG     2, "-c"
        ARGR    3, x19
        ARGEND  4
        mov     x0, sp
        mov     x1, x20
        mov     x2, #1
        bl      _git_run
        LEAVE

// i64 git_discard(const char *path, u64 code, buf *out)     a file's changes:
//   'A' (new in the index): git rm --cached (the caller trashes the file)
//   'M', 'D': git restore --source=HEAD --staged --worktree
        .globl  _git_discard
        .p2align 2
_git_discard:
        ENTER   80
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        ARG     0, "git"
        cmp     x20, #'A'
        b.ne    1f
        ARG     1, "rm"
        ARG     2, "--cached"
        ARG     3, "--quiet"
        ARG     4, "--"
        ARGR    5, x19
        ARGEND  6
        b       2f
1:      ARG     1, "restore"
        ARG     2, "--source=HEAD"
        ARG     3, "--staged"
        ARG     4, "--worktree"
        ARG     5, "--"
        ARGR    6, x19
        ARGEND  7
2:      mov     x0, sp
        mov     x1, x21
        mov     x2, #1
        bl      _git_run
        LEAVE

// i64 git_branches(u64 remote, buf *out)    the newest 40 local (0) or remote
// (1: "origin/x") branches, one per line
        .globl  _git_branches
        .p2align 2
_git_branches:
        ENTER   64
        mov     x19, x0
        mov     x20, x1
        ARG     0, "git"
        ARG     1, "for-each-ref"
        ARG     2, "--sort=-committerdate"
        ARG     3, "--count=40"
        ARG     4, "--format=%(refname:lstrip=2)"
        ARG     5, "refs/heads"
        cbz     x19, 1f
        ARG     5, "refs/remotes"
1:      ARGEND  6
        mov     x0, sp
        mov     x1, x20
        mov     x2, #0
        bl      _git_run
        LEAVE

// i64 git_commit_paths(const char *message, const char **paths, u64 n, buf *out)
// Commits just these paths: git add -A -- PATHS, git commit -m MESSAGE -- PATHS
// (other changes, staged or not, stay as they are)
        .globl  _git_commit_paths
        .p2align 2
_git_commit_paths:
        ENTER
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        add     x0, x21, #6
        lsl     x0, x0, #3
        bl      _malloc
        mov     x23, x0                         // argv
        CSTR    x9, "git"
        str     x9, [x23]
        CSTR    x9, "add"
        str     x9, [x23, #8]
        CSTR    x9, "-A"
        str     x9, [x23, #16]
        CSTR    x9, "--"
        str     x9, [x23, #24]
        add     x0, x23, #32
        mov     x1, #4
        bl      Lcp_paths
        mov     x0, x23
        mov     x1, x22
        mov     x2, #1
        bl      _git_run
        cbnz    x0, 9f
        CSTR    x9, "commit"
        str     x9, [x23, #8]
        CSTR    x9, "-m"
        str     x9, [x23, #16]
        str     x19, [x23, #24]
        CSTR    x9, "--"
        str     x9, [x23, #32]
        add     x0, x23, #40
        bl      Lcp_paths
        mov     x0, x23
        mov     x1, x22
        mov     x2, #1
        bl      _git_run
9:      mov     x24, x0
        mov     x0, x23
        bl      _free
        mov     x0, x24
        LEAVE
// internal: copy the n paths (x20, x21) to x0.., then a NULL
Lcp_paths:
        mov     x9, #0
1:      cmp     x9, x21
        b.hs    2f
        ldr     x10, [x20, x9, lsl #3]
        str     x10, [x0, x9, lsl #3]
        add     x9, x9, #1
        b       1b
2:      str     xzr, [x0, x9, lsl #3]
        ret

// void gh_user(buf *out)      who the GitHub CLI is signed in as ("" if unknown)
        .globl  _gh_user
        .p2align 2
_gh_user:
        ENTER   64
        mov     x19, x0
        ARG     0, "gh"
        ARG     1, "config"
        ARG     2, "get"
        ARG     3, "-h"
        ARG     4, "github.com"
        ARG     5, "user"
        ARGEND  6
        mov     x0, sp
        mov     x1, x19
        mov     x2, #0
        bl      _git_run
        cbz     x0, 1f
        mov     x0, x19
        bl      _buf_clear
1:      mov     x0, x19
        bl      _buf_trim
        LEAVE

// i64 gh_publish(const char *name, u64 public, buf *out)
//   gh repo create NAME --private|--public --source . --remote origin --push
// then makes sure the branch tracks origin, and ends the output with a
// "Published to <url>" line (the status line shows the last line).
        .globl  _gh_publish
        .p2align 2
_gh_publish:
        ENTER   128                             // argv [sp]   temp buf [sp + 96]
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        LOAD    x0, _g_git_root                 // on another machine: see Lgp_remote
        bl      _is_remote_root
        cbnz    x0, Lgp_remote
        ARG     0, "gh"
        ARG     1, "repo"
        ARG     2, "create"
        ARGR    3, x19
        ARG     4, "--private"
        cbz     x20, 1f
        ARG     4, "--public"
1:      ARG     5, "--source"
        ARG     6, "."
        ARG     7, "--remote"
        ARG     8, "origin"
        ARG     9, "--push"
        ARGEND  10
        mov     x0, sp
        mov     x1, x21
        mov     x2, #1
        bl      _git_run
        mov     x22, x0
        cbz     x22, Lgp_ok
Lgp_fail:                                       // (x22 = the status)
        mov     x0, x21
        mov     w1, #10
        bl      _buf_putc
        cmn     x22, #1
        b.ne    2f
        mov     x0, x21
        CSTR    x1, "The GitHub CLI (gh) was not found. Install it (brew install gh), then run gh auth login."
        bl      _buf_puts
        b       8f
2:      ldr     x0, [x21]
        cbz     x0, 8f
        CSTR    x1, "gh auth login"
        bl      _strstr
        cbz     x0, 8f
        mov     x0, x21
        CSTR    x1, "Sign in to GitHub first: run gh auth login in Terminal."
        bl      _buf_puts
8:      mov     x0, x21
        bl      _buf_terminate
        mov     x0, x22
        LEAVE
Lgp_ok:
        stp     xzr, xzr, [sp, #96]             // tracking origin's branch already?
        str     xzr, [sp, #112]
        ARG     0, "git"
        ARG     1, "rev-parse"
        ARG     2, "--abbrev-ref"
        ARG     3, "--symbolic-full-name"
        ARG     4, "@{u}"
        ARGEND  5
        mov     x0, sp
        add     x1, sp, #96
        mov     x2, #0
        bl      _git_run
        cbz     x0, 3f
        add     x0, sp, #96                     // no: --set-upstream-to=origin/<branch>
        bl      _buf_clear
        add     x0, sp, #96
        CSTR    x1, "--set-upstream-to=origin/"
        bl      _buf_puts
        ARG     0, "git"
        ARG     1, "branch"
        ARG     2, "--show-current"
        ARGEND  3
        mov     x0, sp
        add     x1, sp, #96
        mov     x2, #0
        bl      _git_run
        add     x0, sp, #96
        bl      _buf_trim
        ARG     0, "git"
        ARG     1, "branch"
        ldr     x9, [sp, #96]
        ARGR    2, x9
        ARGEND  3
        mov     x0, sp
        mov     x1, x21
        mov     x2, #1
        bl      _git_run
3:      add     x0, sp, #96                     // the repository's URL, from gh's output
        bl      _buf_clear
        ldr     x0, [x21]
        cbz     x0, 6f
        CSTR    x1, "https://github.com/"
        bl      _strstr
        cbz     x0, 6f
        mov     x22, x0
        mov     x23, x0
4:      ldrb    w9, [x23]
        cmp     w9, #' '
        b.ls    5f
        add     x23, x23, #1
        b       4b
5:      sub     x2, x23, x22
        cmp     x2, #4                          // without a ".git"
        b.ls    51f
        sub     x9, x23, #4
        ldr     w9, [x9]
        mov     w10, #0x672e                    // ".git"
        movk    w10, #0x7469, lsl #16
        cmp     w9, w10
        b.ne    51f
        sub     x2, x2, #4
51:     add     x0, sp, #96
        mov     x1, x22
        bl      _buf_put
6:      mov     x0, x21
        CSTR    x1, "\nPublished to "
        bl      _buf_puts
        ldr     x9, [sp, #104]
        cbz     x9, 7f
        mov     x0, x21
        ldp     x1, x2, [sp, #96]
        bl      _buf_put
        b       71f
7:      mov     x0, x21
        CSTR    x1, "GitHub"
        bl      _buf_puts
71:     mov     x0, x21
        bl      _buf_terminate
        add     x0, sp, #96
        bl      _buf_free
        mov     x0, #0
        LEAVE
// A remote repository: gh creates the GitHub repository here; the remote
// host adds it as origin (git@github.com:OWNER/NAME.git: it pushes with its
// own SSH key) and pushes the branch.
Lgp_remote:
        ARG     0, "gh"
        ARG     1, "repo"
        ARG     2, "create"
        ARGR    3, x19
        ARG     4, "--private"
        cbz     x20, 1f
        ARG     4, "--public"
1:      ARGEND  5
        mov     x0, #0
        mov     x1, sp
        mov     x2, x21
        mov     x3, #1
        bl      _git_run_in
        mov     x22, x0
        cbnz    x22, Lgp_fail
        stp     xzr, xzr, [sp, #96]             // its URL -> OWNER/NAME
        str     xzr, [sp, #112]
        ldr     x0, [x21]
        cbz     x0, Lgp_noremote
        CSTR    x1, "https://github.com/"
        bl      _strstr
        cbz     x0, Lgp_noremote
        bl      _strdup
        mov     x23, x0
        bl      _gh_repo_of_url
        cbz     x0, Lgp_noremote
        mov     x24, x0
        add     x0, sp, #96
        CSTR    x1, "git@github.com:"
        bl      _buf_puts
        add     x0, sp, #96
        mov     x1, x24
        bl      _buf_puts
        add     x0, sp, #96
        CSTR    x1, ".git"
        bl      _buf_puts
        add     x0, sp, #96
        bl      _buf_terminate
        mov     x0, x23
        bl      _free
        ARG     0, "git"
        ARG     1, "remote"
        ARG     2, "add"
        ARG     3, "origin"
        ldr     x9, [sp, #96]
        ARGR    4, x9
        ARGEND  5
        mov     x0, sp
        mov     x1, x21
        mov     x2, #1
        bl      _git_run
        mov     x22, x0
        add     x0, sp, #96
        bl      _buf_free
        cbnz    x22, Lgp_fail
        ARG     0, "git"
        ARG     1, "push"
        ARG     2, "-u"
        ARG     3, "origin"
        ARG     4, "HEAD"
        ARGEND  5
        mov     x0, sp
        mov     x1, x21
        mov     x2, #1
        bl      _git_run
        mov     x22, x0
        cbnz    x22, Lgp_fail
        b       Lgp_ok
Lgp_noremote:
        mov     x22, #1
        b       Lgp_fail

// --------------------------------------------------------------------
// (const u8 *line, u64 len) git_summary(const buf *out, i64 status, u64 want_last)
// Picks the line worth showing from a command's output:
//   failure -> first line starting with "fatal:" or "error:", else last line
//   success -> first (want_last=0) or last (want_last=1) non-empty line
// Leading whitespace is skipped. Returns (0, 0) if there is nothing.
        .globl  _git_summary
        .p2align 2
_git_summary:
        ENTER
        ldp     x19, x20, [x0]
        add     x20, x19, x20                   // end
        mov     x21, x1                         // status
        mov     x22, x2                         // want_last
        mov     x23, #0                         // first line ptr
        mov     x24, #0                         //   len
        mov     x25, #0                         // last line ptr
        mov     x26, #0                         //   len
Lsm_line:
        cmp     x19, x20
        b.hs    Lsm_end
1:      cmp     x19, x20                        // skip leading blanks / CR / LF
        b.hs    Lsm_end
        ldrb    w0, [x19]
        cmp     w0, #' '
        b.hi    2f
        add     x19, x19, #1
        b       1b
2:      mov     x27, x19                        // line start
3:      cmp     x19, x20                        // find line end
        b.hs    4f
        ldrb    w0, [x19]
        cmp     w0, #10
        b.eq    4f
        cmp     w0, #13
        b.eq    4f
        add     x19, x19, #1
        b       3b
4:      sub     x28, x19, x27                   // len
        cbnz    x23, 5f
        mov     x23, x27
        mov     x24, x28
5:      mov     x25, x27
        mov     x26, x28
        cbz     x21, Lsm_line                   // success: keep scanning
        cmp     x28, #6
        b.lo    Lsm_line
        ldr     w0, [x27]                       // first 4 bytes
        mov     w1, #0x6166                     // "fata"
        movk    w1, #0x6174, lsl #16
        cmp     w0, w1
        b.eq    Lsm_err
        mov     w1, #0x7265                     // "erro"
        movk    w1, #0x6f72, lsl #16
        cmp     w0, w1
        b.ne    Lsm_line
Lsm_err:
        mov     x0, x27
        mov     x1, x28
        LEAVE
Lsm_end:
        mov     x0, x25                         // last line (failure, or want_last)
        mov     x1, x26
        cbnz    x21, 6f
        cbnz    x22, 6f
        mov     x0, x23
        mov     x1, x24
6:      LEAVE

// ==================================================================== data
        .data
        .p2align 3
        .globl  _g_git_root
_g_git_root:    .quad 0
g_ssh_prefix:   .quad 0                 // "plumb-<pid>-" (ssh_init)
g_ssh_ctlpath:  .quad 0                 // "ControlPath=/tmp/plumb-<pid>-%C"
g_ssh_closing:  .quad 0                 // quitting: no new shared connections

        .subsections_via_symbols
