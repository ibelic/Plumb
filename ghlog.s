// ghlog.s — GitHub Actions logs -> the text / spans / lines tables the diff
// view uses, so _diff_attributed (diff.s) can render them. Pure byte work.
//
// `gh run view --log` prints one line per log line:
//      <job> \t <step> \t [BOM] 2026-11-24T23:23:31.5909207Z <content>
// We drop the timestamps, put a header line before every job and step,
// turn workflow commands into readable lines (##[error]x -> "Error: x" on a
// red background, ##[endgroup] disappears ...) and convert ANSI SGR colors
// into spans. gh sanitizes control characters, so ESC usually arrives as
// the two characters "^[" ("^[[31m"); a real ESC byte works too.
//
// A step record (one per step header, used to jump to a step) is 32 bytes:
//      struct step { u64 text_off; const u8 *name; u32 name_len;
//                    u32 job_len; const u8 *job; };
// name / job point into the raw log.

        .include "macros.inc"
        .include "theme.inc"

.macro TAGIS word, label                // tag at [sp+120] == word ?  -> label
        ldp     x0, x1, [sp, #120]
        CSTR    x2, "\word"
        bl      _lb_is
        cbnz    x0, \label
.endm

        .text

// --------------------------------------------------------------------
// u64 log_build(const u8 *raw, u64 n, buf *text, buf *spans, buf *lines, buf *steps)
// Returns the number of lines in text. lines: {start, end, kind} with kind 2
// for errors (red block), 0 otherwise.
        .globl  _log_build
        .p2align 2
_log_build:
        ENTER   176
        // locals:
        //  [0]   line end            [8]   job ptr      [16]  job len
        //  [24]  step ptr            [32]  step len     [40]  content / segment ptr
        //  [48]  content end         [56]  line kind    [64]  whole-line color
        //  [72]  line start in text  [80]  ANSI fg      [88]  ANSI bg
        //  [96]  ANSI dim            [104] span start   [112] current color
        //  [120] tag ptr             [128] tag len      [136] job header just written
        //  [144] prefix (C string)   [152] text after the tag
        //  [160] 38/48 extended-color arguments still to skip (-1: next one decides)
        mov     x19, x0                         // p
        add     x20, x0, x1                     // end
        mov     x21, x2                         // text
        mov     x22, x3                         // spans
        mov     x23, x4                         // lines
        mov     x24, x5                         // steps
        mov     x25, #0                         // previous job   (len -1: none yet)
        mov     x26, #-1
        mov     x27, #0                         // previous step
        mov     x28, #-1

Llb_line:
        cmp     x19, x20
        b.hs    Llb_done
        mov     x0, x19
        mov     w1, #10
        sub     x2, x20, x19
        bl      _memchr
        cbnz    x0, 1f
        mov     x0, x20
1:      str     x0, [sp]
        stp     xzr, xzr, [sp, #8]              // job  = none
        stp     xzr, xzr, [sp, #24]             // step = none
        stp     x19, x0, [sp, #40]              // content = the whole line
        mov     x0, x19                         // job \t step \t content
        mov     w1, #9
        ldr     x2, [sp]
        sub     x2, x2, x19
        bl      _memchr
        cbz     x0, Llb_fields
        sub     x9, x0, x19
        stp     x19, x9, [sp, #8]
        add     x10, x0, #1
        str     x10, [sp, #40]
        mov     x0, x10
        mov     w1, #9
        ldr     x2, [sp]
        sub     x2, x2, x10
        bl      _memchr
        cbz     x0, Llb_fields
        ldr     x10, [sp, #40]
        sub     x9, x0, x10
        stp     x10, x9, [sp, #24]
        add     x10, x0, #1
        str     x10, [sp, #40]
Llb_fields:
        ldp     x9, x10, [sp, #40]              // drop a BOM
        sub     x11, x10, x9
        cmp     x11, #3
        b.lo    1f
        ldrb    w12, [x9]
        cmp     w12, #0xEF
        b.ne    1f
        ldrb    w12, [x9, #1]
        cmp     w12, #0xBB
        b.ne    1f
        ldrb    w12, [x9, #2]
        cmp     w12, #0xBF
        b.ne    1f
        add     x9, x9, #3
1:      sub     x11, x10, x9                    // drop "2026-11-24T23:23:31.5909207Z "
        cmp     x11, #20
        b.lo    3f
        ldrb    w12, [x9, #4]
        cmp     w12, #'-'
        b.ne    3f
        ldrb    w12, [x9, #7]
        cmp     w12, #'-'
        b.ne    3f
        ldrb    w12, [x9, #10]
        cmp     w12, #'T'
        b.ne    3f
        mov     x14, #40
        cmp     x11, x14
        csel    x14, x11, x14, lo
        mov     x13, #19
2:      cmp     x13, x14
        b.hs    3f
        ldrb    w12, [x9, x13]
        add     x13, x13, #1
        cmp     w12, #'Z'
        b.ne    2b
        add     x9, x9, x13
        cmp     x9, x10
        b.hs    3f
        ldrb    w12, [x9]
        cmp     w12, #' '
        b.ne    3f
        add     x9, x9, #1
3:      str     x9, [sp, #40]

        // ---- a header line for every new job and step
        str     xzr, [sp, #136]
        ldp     x0, x1, [sp, #8]
        cbz     x1, Llb_step
        cmp     x1, x26
        b.ne    1f
        mov     x2, x1
        mov     x1, x25
        bl      _memcmp
        cbz     w0, Llb_step
1:      ldp     x25, x26, [sp, #8]
        mov     x28, #-1                        // a new job always starts a new step
        ldr     x9, [x21, #8]
        cbz     x9, 2f
        mov     x0, x21
        mov     x1, x23
        bl      _lb_blank
2:      mov     x0, x21
        mov     x1, x22
        mov     x2, x23
        mov     x3, x25
        mov     x4, x26
        mov     x5, #SYN_HEADING
        mov     x6, #0
        bl      _lb_header
        mov     x9, #1
        str     x9, [sp, #136]
Llb_step:
        ldp     x0, x1, [sp, #24]
        cbz     x1, Llb_content
        cmp     x1, x28
        b.ne    1f
        mov     x2, x1
        mov     x1, x27
        bl      _memcmp
        cbz     w0, Llb_content
1:      ldp     x27, x28, [sp, #24]
        ldr     x9, [sp, #136]
        cbnz    x9, 2f
        ldr     x9, [x21, #8]
        cbz     x9, 2f
        mov     x0, x21
        mov     x1, x23
        bl      _lb_blank
2:      mov     x0, x24                         // step record
        mov     x1, #32
        bl      _buf_reserve
        ldr     x9, [x21, #8]
        str     x9, [x0]
        str     x27, [x0, #8]
        cmn     x26, #1
        csel    x10, xzr, x26, eq
        stp     w28, w10, [x0, #16]
        str     x25, [x0, #24]
        ldr     x9, [x24, #8]
        add     x9, x9, #32
        str     x9, [x24, #8]
        mov     x0, x21
        mov     x1, x22
        mov     x2, x23
        mov     x3, x27
        mov     x4, x28
        mov     x5, #COL_HUNK
        CSTR    x6, "▸ "
        bl      _lb_header

        // ---- workflow commands: ##[error] ##[warning] ##[group] ...
Llb_content:
        str     xzr, [sp, #56]                  // line kind
        str     xzr, [sp, #64]                  // whole-line color
        str     xzr, [sp, #144]                 // prefix
        ldp     x9, x10, [sp, #40]
        sub     x11, x10, x9
        cmp     x11, #4
        b.lo    Llb_copy
        ldrb    w12, [x9]
        cmp     w12, #'#'
        b.ne    Llb_copy
        ldrb    w12, [x9, #1]
        cmp     w12, #'#'
        b.ne    Llb_copy
        ldrb    w12, [x9, #2]
        cmp     w12, #'['
        b.ne    Llb_copy
        add     x0, x9, #3
        mov     w1, #']'
        sub     x2, x10, x0
        bl      _memchr
        cbz     x0, Llb_copy
        ldr     x9, [sp, #40]
        add     x9, x9, #3
        sub     x10, x0, x9
        stp     x9, x10, [sp, #120]             // tag
        add     x11, x0, #1
        str     x11, [sp, #152]
        TAGIS   "endgroup", Llb_next
        TAGIS   "group", Llb_t_text
        TAGIS   "error", Llb_t_error
        TAGIS   "warning", Llb_t_warning
        TAGIS   "notice", Llb_t_notice
        TAGIS   "command", Llb_t_command
        TAGIS   "debug", Llb_t_debug
        b       Llb_copy                        // unknown: keep the line as it is
Llb_t_error:
        mov     x9, #2
        str     x9, [sp, #56]
        mov     x9, #COL_ERR
        str     x9, [sp, #64]
        CSTR    x9, "Error: "
        str     x9, [sp, #144]
        b       Llb_t_text
Llb_t_warning:
        mov     x9, #COL_RUNNING
        str     x9, [sp, #64]
        CSTR    x9, "Warning: "
        str     x9, [sp, #144]
        b       Llb_t_text
Llb_t_notice:
        CSTR    x9, "Notice: "
        str     x9, [sp, #144]
Llb_t_command:
        mov     x9, #COL_HUNK
        str     x9, [sp, #64]
        b       Llb_t_text
Llb_t_debug:
        mov     x9, #COL_DIM
        str     x9, [sp, #64]
Llb_t_text:
        ldr     x9, [sp, #152]
        str     x9, [sp, #40]

        // ---- the content, with ANSI color codes turned into spans
Llb_copy:
        ldr     x9, [x21, #8]
        str     x9, [sp, #72]
        ldr     x1, [sp, #144]
        cbz     x1, 1f
        mov     x0, x21
        bl      _buf_puts
1:      stp     xzr, xzr, [sp, #80]             // fg, bg
        str     xzr, [sp, #96]                  // dim
        str     xzr, [sp, #112]                 // current color
        ldr     x9, [x21, #8]
        str     x9, [sp, #104]
        ldr     x19, [sp, #40]                  // x19 = scan cursor (line end is at [sp])
Llb_scan:
        ldr     x10, [sp, #48]
        cmp     x19, x10
        b.hs    Llb_eol
        ldrb    w9, [x19]
        cmp     w9, #0x1B
        b.eq    Llb_esc
        cmp     w9, #'^'                        // gh prints ESC as "^[": "^[[" is a CSI
        b.eq    Llb_caret
1:      add     x19, x19, #1
        b       Llb_scan
Llb_caret:
        add     x11, x19, #2
        cmp     x11, x10
        b.hs    1b
        ldrb    w12, [x19, #1]
        cmp     w12, #'['
        b.ne    1b
        ldrb    w12, [x19, #2]
        cmp     w12, #'['
        b.ne    1b
        mov     x0, x21
        ldr     x1, [sp, #40]
        sub     x2, x19, x1
        bl      _buf_put_clean
        add     x19, x19, #2
        b       Llb_esc_body
Llb_esc:
        mov     x0, x21                         // text before the escape
        ldr     x1, [sp, #40]
        sub     x2, x19, x1
        bl      _buf_put_clean
        add     x19, x19, #1
Llb_esc_body:
        ldr     x10, [sp, #48]
        cmp     x19, x10
        b.hs    Llb_esc_done
        ldrb    w9, [x19]
        cmp     w9, #'['
        b.ne    Llb_esc_done                    // a lone ESC is just dropped
        add     x19, x19, #1
        mov     x11, #0                         // parameter value
        str     xzr, [sp, #160]
Llb_csi:
        cmp     x19, x10
        b.hs    Llb_esc_done
        ldrb    w9, [x19], #1
        sub     w12, w9, #'0'
        cmp     w12, #9
        b.hi    1f
        mov     x13, #10
        madd    x11, x11, x13, x12
        b       Llb_csi
1:      cmp     w9, #';'
        b.ne    2f
        bl      Llb_sgr
        mov     x11, #0
        b       Llb_csi
2:      cmp     w9, #0x40                       // parameter / intermediate bytes
        b.lo    Llb_csi
        cmp     w9, #'m'                        // final byte: only colors matter
        b.ne    Llb_esc_done
        bl      Llb_sgr
Llb_esc_done:
        str     x19, [sp, #40]                  // next segment
        ldp     x9, x10, [sp, #80]              // color = fg ?: bg ?: (dim ? gutter : none)
        cbnz    x9, 3f
        mov     x9, x10
        cbnz    x9, 3f
        ldr     x10, [sp, #96]
        cmp     x10, #0
        mov     x11, #COL_GUTTER
        csel    x9, x11, xzr, ne
3:      ldr     x10, [sp, #112]
        cmp     x9, x10
        b.eq    Llb_scan
        str     x9, [sp, #112]
        cbz     x10, 4f                         // close the previous color's span
        ldr     x1, [sp, #104]
        ldr     x2, [x21, #8]
        cmp     x1, x2
        b.hs    4f
        mov     x0, x22
        mov     x3, x10
        bl      _buf_put_span
4:      ldr     x9, [x21, #8]
        str     x9, [sp, #104]
        b       Llb_scan
Llb_eol:
        mov     x0, x21
        ldr     x1, [sp, #40]
        sub     x2, x19, x1
        bl      _buf_put_clean
        ldr     x3, [sp, #112]                  // last color span
        cbz     x3, 1f
        mov     x0, x22
        ldr     x1, [sp, #104]
        ldr     x2, [x21, #8]
        bl      _buf_put_span
1:      ldr     x3, [sp, #64]                   // whole-line color wins (added last)
        cbz     x3, 2f
        mov     x0, x22
        ldr     x1, [sp, #72]
        ldr     x2, [x21, #8]
        bl      _buf_put_span
2:      mov     x0, x21
        mov     w1, #10
        bl      _buf_putc
        mov     x0, x23
        ldr     x1, [sp, #72]
        ldr     x2, [x21, #8]
        ldr     x3, [sp, #56]
        bl      _buf_put_span
Llb_next:
        ldr     x19, [sp]
        add     x19, x19, #1
        b       Llb_line
Llb_done:
        ldr     x0, [x23, #8]
        lsr     x0, x0, #4
        LEAVE

// internal: apply SGR parameter x11 to fg / bg / dim in the frame above.
// Clobbers x9, x12 only (x10, x11, x19 stay intact for the CSI loop).
Llb_sgr:
        ldr     x9, [sp, #160]                  // arguments of 38;5;n / 38;2;r;g;b
        cbz     x9, 3f
        cmn     x9, #1
        b.ne    2f
        mov     x9, #0
        cmp     x11, #5
        mov     x12, #1
        csel    x9, x12, x9, eq
        cmp     x11, #2
        mov     x12, #3
        csel    x9, x12, x9, eq
        str     x9, [sp, #160]
        ret
2:      sub     x9, x9, #1
        str     x9, [sp, #160]
        ret
3:      cbnz    x11, 4f                         // 0: reset
        stp     xzr, xzr, [sp, #80]
        str     xzr, [sp, #96]
        ret
4:      cmp     x11, #2                         // 2: dim
        b.ne    5f
        mov     x9, #1
        str     x9, [sp, #96]
        ret
5:      cmp     x11, #22                        // 22: normal intensity
        b.ne    6f
        str     xzr, [sp, #96]
        ret
6:      cmp     x11, #38                        // 38 / 48: extended color, skip it
        b.eq    7f
        cmp     x11, #48
        b.ne    8f
7:      mov     x9, #-1
        str     x9, [sp, #160]
        ret
8:      cmp     x11, #39                        // default foreground
        b.ne    9f
        str     xzr, [sp, #80]
        ret
9:      cmp     x11, #49                        // default background
        b.ne    10f
        str     xzr, [sp, #88]
        ret
10:     sub     x9, x11, #30                    // 30-37, 90-97: foreground
        cmp     x9, #8
        b.lo    11f
        sub     x9, x11, #90
        cmp     x9, #8
        b.lo    11f
        sub     x9, x11, #40                    // 40-47, 100-107: background
        cmp     x9, #8
        b.lo    12f
        sub     x9, x11, #100
        cmp     x9, #8
        b.lo    12f
        ret
11:     ADDR    x12, l_ansi_fg
        ldrb    w9, [x12, x9]
        str     x9, [sp, #80]
        ret
12:     ADDR    x12, l_ansi_bg
        ldrb    w9, [x12, x9]
        str     x9, [sp, #88]
        ret

// --------------------------------------------------------------------
// lb_header(buf *text, buf *spans, buf *lines, const u8 *s, u64 n, u64 color, const char *prefix)
// One colored header line: [prefix] s
        .p2align 2
_lb_header:
        ENTER
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        mov     x23, x4
        mov     x24, x5
        mov     x25, x6
        ldr     x26, [x19, #8]
        cbz     x25, 1f
        mov     x0, x19
        mov     x1, x25
        bl      _buf_puts
1:      mov     x0, x19
        mov     x1, x22
        mov     x2, x23
        bl      _buf_put_clean
        mov     x0, x20
        mov     x1, x26
        ldr     x2, [x19, #8]
        mov     x3, x24
        bl      _buf_put_span
        mov     x0, x19
        mov     w1, #10
        bl      _buf_putc
        mov     x0, x21
        mov     x1, x26
        ldr     x2, [x19, #8]
        mov     x3, #0
        bl      _buf_put_span
        LEAVE

// lb_blank(buf *text, buf *lines)          an empty line
        .p2align 2
_lb_blank:
        ENTER
        mov     x19, x0
        mov     x20, x1
        ldr     x21, [x19, #8]
        mov     x0, x19
        mov     w1, #10
        bl      _buf_putc
        mov     x0, x20
        mov     x1, x21
        ldr     x2, [x19, #8]
        mov     x3, #0
        bl      _buf_put_span
        LEAVE

// u64 lb_is(const u8 *s, u64 n, const char *word)     s[0..n) == word ?
        .p2align 2
_lb_is:
        ENTER
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x0, x21
        bl      _strlen
        cmp     x0, x20
        b.ne    1f
        mov     x0, x19
        mov     x1, x21
        mov     x2, x20
        bl      _memcmp
        cmp     w0, #0
        cset    x0, eq
        LEAVE
1:      mov     x0, #0
        LEAVE

// ==================================================================== data
        .section __TEXT,__const
l_ansi_fg:      // 30..37 / 90..97: black red green yellow blue magenta cyan white
        .byte   COL_GUTTER, COL_ERR, COL_OK, COL_RUNNING, COL_HUNK, COL_ST_C, SYN_KEY, 0
l_ansi_bg:      // 40..47 / 100..107: only red / green / yellow badges get a color
        .byte   0, COL_ERR, COL_OK, COL_RUNNING, 0, 0, 0, 0

        .subsections_via_symbols
