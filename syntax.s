// syntax.s — syntax highlighter for Plumb (pure C ABI, no Objective-C).
//
// Exported:
//   const void *syn_lang_for_path(const u8 *path, u64 len)   language by file name
//   const void *syn_lang_for_name(const u8 *name, u64 len)   language by fence info word
//   void syn_line(const void *lang, const u8 *text, u64 start, u64 end,
//                 u64 *state, buf *spans)                     tokenize one line
//
// syn_line appends 16-byte spans {start, end, cls, 0} (absolute byte offsets
// into `text`) for colored tokens only. *state carries multi-line constructs:
// its low byte is a mode, the bits above it hold mode-specific data.
//
//   code      0 normal   1 block comment   2 in """   3 in '''   4 in `...`
//             (aux = CSS brace depth)
//   html/xml  0 text     1 <!-- comment -->   9 inside a tag (attributes)
//   markdown  0 normal   1 <!-- comment -->   5 fenced code (aux = char | count << 8)
//
// A language descriptor is 7 quads:
//   kind (0 code, 1 html/xml, 2 markdown), flags, keyword table,
//   line comment 1, line comment 2, block comment open, block comment close
// (C strings or 0). Keyword tables are length-prefixed words ending with 0.

        .include "macros.inc"

// descriptor fields
.equ L_KIND,  0
.equ L_FLAGS, 8
.equ L_KW,    16
.equ L_LC1,   24
.equ L_LC2,   32
.equ L_BO,    40
.equ L_BC,    48

// language flag bits
.equ B_DQ,        0             // "..." strings
.equ B_SQ,        1             // '...' strings
.equ B_BT,        2             // `...` single-line strings
.equ B_BTML,      3             // `...` multi-line strings (JS template, Go raw)
.equ B_BTNOESC,   4             // no backslash escapes in `...`
.equ B_TDQ,       5             // """ multi-line strings
.equ B_TSQ,       6             // ''' multi-line strings
.equ B_ESC,       7             // backslash escapes in strings
.equ B_SQNOESC,   8             // no escapes in '...', '' doubles (shell, SQL, YAML)
.equ B_SQSHORT,   9             // ' only for char literals (Rust lifetimes)
.equ B_CAPTYPE,   10            // Capitalized identifier -> type
.equ B_FUNC,      11            // identifier followed by ( -> function
.equ B_DOLLARID,  12            // $ is an identifier character (JS)
.equ B_DOLLARVAR, 13            // $VAR ${..} $(..) -> preproc (shell, make, PHP)
.equ B_CPP,       14            // # directives at line start
.equ B_AT,        15            // @Annotation
.equ B_RATTR,     16            // Rust #[attr]
.equ B_KEYSTR,    17            // "string": -> key (JSON)
.equ B_YAML,      18
.equ B_INI,       19
.equ B_CSS,       20
.equ B_CASEI,     21            // case-insensitive keywords
.equ B_DOCKER,    22            // keywords only as first word of a line
.equ B_MAKE,      23
.equ B_ASM,       24
.equ B_HASHWORD,  25            // '#' comment only at a word start

.equ F_DQ,        1 << B_DQ
.equ F_SQ,        1 << B_SQ
.equ F_BT,        1 << B_BT
.equ F_BTML,      1 << B_BTML
.equ F_BTNOESC,   1 << B_BTNOESC
.equ F_TDQ,       1 << B_TDQ
.equ F_TSQ,       1 << B_TSQ
.equ F_ESC,       1 << B_ESC
.equ F_SQNOESC,   1 << B_SQNOESC
.equ F_SQSHORT,   1 << B_SQSHORT
.equ F_CAPTYPE,   1 << B_CAPTYPE
.equ F_FUNC,      1 << B_FUNC
.equ F_DOLLARID,  1 << B_DOLLARID
.equ F_DOLLARVAR, 1 << B_DOLLARVAR
.equ F_CPP,       1 << B_CPP
.equ F_AT,        1 << B_AT
.equ F_RATTR,     1 << B_RATTR
.equ F_KEYSTR,    1 << B_KEYSTR
.equ F_YAML,      1 << B_YAML
.equ F_INI,       1 << B_INI
.equ F_CSS,       1 << B_CSS
.equ F_CASEI,     1 << B_CASEI
.equ F_DOCKER,    1 << B_DOCKER
.equ F_MAKE,      1 << B_MAKE
.equ F_ASM,       1 << B_ASM
.equ F_HASHWORD,  1 << B_HASHWORD

// character class bits (l_ctype)
.equ CB_DIG,   0                // 0-9
.equ CB_ALPHA, 1                // A-Z a-z
.equ CB_IDS,   2                // identifier start: A-Z a-z _ and UTF-8 lead bytes
.equ CB_IDC,   3                // identifier char: A-Z a-z 0-9 _ and bytes >= 0x80
.equ CB_HEX,   4                // 0-9 A-F a-f
.equ CB_SP,    5                // space, tab
.equ CB_UP,    6                // A-Z
.equ CB_WORD,  7                // A-Z a-z 0-9 _ .   (asm mnemonics / directives)

// emit a span [s, e) of class cls (immediate / register); skips empty spans
.macro EMIT s, e, cls
        mov     x0, x24
        mov     x1, \s
        mov     x2, \e
        mov     x3, #\cls
        bl      _syn_emit
.endm
.macro EMITR s, e, clsreg
        mov     x0, x24
        mov     x1, \s
        mov     x2, \e
        mov     x3, \clsreg
        bl      _syn_emit
.endm

        .text

// ====================================================================
// void syn_line(lang, text, start, end, state*, spans*)
        .globl  _syn_line
        .p2align 2
_syn_line:
        cbz     x0, 9f
        cmp     x3, x2
        b.lo    9f
        cbz     x4, 8f
        ldr     x9, [x0, #L_KIND]
        cbnz    x9, 1f
        b       _syn_code_line
1:      cmp     x9, #1
        b.ne    2f
        b       _syn_html_line
2:      b       _syn_md_line
8:      stp     x29, x30, [sp, #-32]!           // no state pointer: use a temp
        mov     x29, sp
        str     xzr, [sp, #16]
        add     x4, sp, #16
        bl      _syn_line
        ldp     x29, x30, [sp], #32
9:      ret

// ====================================================================
// leaf helpers (use only x0-x8, no calls)

// void syn_emit(buf *spans, u64 s, u64 e, u64 cls)  — skip empty spans
        .p2align 2
_syn_emit:
        cmp     x2, x1
        b.ls    1f
        b       _buf_put_span
1:      ret

// u64 syn_match_at(text, i, end, cstr) -> i + strlen(cstr) if it matches at i, else 0
        .p2align 2
_syn_match_at:
        cbz     x3, 3f
        mov     x4, x1
1:      ldrb    w5, [x3], #1
        cbz     w5, 2f
        cmp     x4, x2
        b.hs    3f
        ldrb    w6, [x0, x4]
        cmp     w5, w6
        b.ne    3f
        add     x4, x4, #1
        b       1b
2:      mov     x0, x4
        ret
3:      mov     x0, #0
        ret

// i64 syn_find_str(text, i, end, cstr) -> index just after the first match at >= i, or -1
        .p2align 2
_syn_find_str:
        ldrb    w7, [x3]
1:      cmp     x1, x2
        b.hs    4f
        ldrb    w6, [x0, x1]
        cmp     w6, w7
        b.ne    3f
        mov     x4, x1
        mov     x8, x3
2:      ldrb    w5, [x8], #1
        cbz     w5, 5f
        cmp     x4, x2
        b.hs    4f
        ldrb    w6, [x0, x4]
        cmp     w5, w6
        b.ne    3f
        add     x4, x4, #1
        b       2b
3:      add     x1, x1, #1
        b       1b
4:      mov     x0, #-1
        ret
5:      mov     x0, x4
        ret

// u64 syn_scan_str(text, i, end, quote, esc, dbl) -> index after the closing
// quote (or end if unterminated). i is at the opening quote.
        .p2align 2
_syn_scan_str:
        add     x1, x1, #1
1:      cmp     x1, x2
        b.hs    9f
        ldrb    w6, [x0, x1]
        add     x1, x1, #1
        cmp     w6, w3
        b.eq    2f
        cbz     x4, 1b
        cmp     w6, #'\\'
        b.ne    1b
        cmp     x1, x2
        b.hs    9f
        add     x1, x1, #1
        b       1b
2:      cbz     x5, 8f                          // doubled quote continues ('it''s')
        cmp     x1, x2
        b.hs    8f
        ldrb    w6, [x0, x1]
        cmp     w6, w3
        b.ne    8f
        add     x1, x1, #1
        b       1b
8:      mov     x0, x1
        ret
9:      mov     x0, x2
        ret

// i64 syn_find_close(text, i, end, quote, esc, triple) -> index after the
// closing quote (or closing triple quote), or -1 if not on this line
        .p2align 2
_syn_find_close:
1:      cmp     x1, x2
        b.hs    9f
        ldrb    w6, [x0, x1]
        add     x1, x1, #1
        cbz     x4, 2f
        cmp     w6, #'\\'
        b.ne    2f
        cmp     x1, x2
        b.hs    9f
        add     x1, x1, #1
        b       1b
2:      cmp     w6, w3
        b.ne    1b
        cbz     x5, 8f
        add     x7, x1, #1
        cmp     x7, x2
        b.hs    1b
        ldrb    w6, [x0, x1]
        cmp     w6, w3
        b.ne    1b
        ldrb    w6, [x0, x7]
        cmp     w6, w3
        b.ne    1b
        add     x1, x1, #2
8:      mov     x0, x1
        ret
9:      mov     x0, #-1
        ret

// u64 syn_scan_num(text, i, end, ctype, flags) -> index after the number at i
        .p2align 2
_syn_scan_num:
        ldrb    w6, [x0, x1]
        cmp     w6, #'.'
        b.eq    Lsn_fstart
        cmp     w6, #'0'
        b.ne    Lsn_dec
        add     x7, x1, #1
        cmp     x7, x2
        b.hs    Lsn_dec
        ldrb    w6, [x0, x7]
        orr     w6, w6, #0x20
        cmp     w6, #'x'
        b.eq    Lsn_radix
        cmp     w6, #'b'
        b.eq    Lsn_radix
        cmp     w6, #'o'
        b.ne    Lsn_dec
Lsn_radix:
        add     x1, x1, #2
        b       Lsn_suffix                      // hex digits, suffixes: all [A-Za-z0-9_]
Lsn_dec:
        cmp     x1, x2
        b.hs    Lsn_done
        ldrb    w6, [x0, x1]
        cmp     w6, #'_'
        b.eq    1f
        sub     w7, w6, #'0'
        cmp     w7, #9
        b.hi    Lsn_dot
1:      add     x1, x1, #1
        b       Lsn_dec
Lsn_dot:
        cmp     w6, #'.'
        b.ne    Lsn_exp
        add     x7, x1, #1
        cmp     x7, x2
        b.hs    Lsn_done
        ldrb    w8, [x0, x7]
        sub     w8, w8, #'0'
        cmp     w8, #9
        b.hi    Lsn_done                        // "1." then a member: stop at the dot
        mov     x1, x7
        b       Lsn_frac
Lsn_fstart:
        add     x1, x1, #1
Lsn_frac:
        cmp     x1, x2
        b.hs    Lsn_done
        ldrb    w6, [x0, x1]
        cmp     w6, #'_'
        b.eq    1f
        sub     w7, w6, #'0'
        cmp     w7, #9
        b.hi    Lsn_exp
1:      add     x1, x1, #1
        b       Lsn_frac
Lsn_exp:                                        // [eE][+-]?digits
        cmp     x1, x2
        b.hs    Lsn_done
        ldrb    w6, [x0, x1]
        orr     w6, w6, #0x20
        cmp     w6, #'e'
        b.ne    Lsn_suffix
        add     x7, x1, #1
        cmp     x7, x2
        b.hs    Lsn_suffix
        ldrb    w6, [x0, x7]
        cmp     w6, #'+'
        b.eq    1f
        cmp     w6, #'-'
        b.ne    2f
1:      add     x7, x7, #1
        cmp     x7, x2
        b.hs    Lsn_suffix
        ldrb    w6, [x0, x7]
2:      sub     w8, w6, #'0'
        cmp     w8, #9
        b.hi    Lsn_suffix
        mov     x1, x7
3:      add     x1, x1, #1
        cmp     x1, x2
        b.hs    Lsn_done
        ldrb    w6, [x0, x1]
        sub     w8, w6, #'0'
        cmp     w8, #9
        b.ls    3b
Lsn_suffix:                                     // u l f px em n u8 ... and CSS %
        cmp     x1, x2
        b.hs    Lsn_done
        ldrb    w6, [x0, x1]
        cmp     w6, #'%'
        b.ne    1f
        tbz     x4, #B_CSS, Lsn_done
        add     x1, x1, #1
        b       Lsn_done
1:      cmp     w6, #0x80
        b.hs    Lsn_done
        ldrb    w7, [x3, x6]
        tbz     w7, #CB_IDC, Lsn_done
        add     x1, x1, #1
        b       Lsn_suffix
Lsn_done:
        mov     x0, x1
        ret

// u64 syn_kw(table, ptr, len, casei) -> 1 if the word is in the table
        .p2align 2
_syn_kw:
        cbz     x0, 9f
1:      ldrb    w4, [x0]
        cbz     w4, 9f
        add     x5, x0, #1
        cmp     x4, x2
        b.ne    3f
        mov     x6, #0
2:      ldrb    w7, [x1, x6]
        cbz     x3, 21f
        sub     w8, w7, #'A'
        cmp     w8, #25
        b.hi    21f
        orr     w7, w7, #0x20
21:     ldrb    w8, [x5, x6]
        cmp     w7, w8
        b.ne    3f
        add     x6, x6, #1
        cmp     x6, x2
        b.lo    2b
        mov     x0, #1
        ret
3:      add     x0, x5, x4
        b       1b
9:      mov     x0, #0
        ret

// u64 syn_is_reg(ptr, len) -> 1 for an assembly register name
        .p2align 2
_syn_is_reg:
        cmp     x1, #2
        b.lo    8f
        cmp     x1, #3
        b.hi    8f
        ldrb    w2, [x0]
        orr     w2, w2, #0x20
        cmp     w2, #'x'
        b.eq    1f
        cmp     w2, #'w'
        b.eq    1f
        cmp     w2, #'d'
        b.eq    1f
        cmp     w2, #'s'
        b.eq    1f
        cmp     w2, #'q'
        b.eq    1f
        cmp     w2, #'v'
        b.eq    1f
        cmp     w2, #'h'
        b.eq    1f
        cmp     w2, #'b'
        b.ne    8f
1:      ldrb    w3, [x0, #1]
        sub     w3, w3, #'0'
        cmp     w3, #9
        b.hi    8f
        cmp     x1, #2
        b.eq    7f
        ldrb    w4, [x0, #2]
        sub     w4, w4, #'0'
        cmp     w4, #9
        b.hi    8f
        cbz     w3, 8f                          // no leading zero
        mov     w5, #10
        madd    w3, w3, w5, w4
        cmp     w3, #31
        b.hi    8f
7:      mov     x0, #1
        ret
8:      mov     x2, x1                          // named registers (sp, lr, rax, ...)
        mov     x1, x0
        ADDR    x0, l_regs
        mov     x3, #1
        b       _syn_kw

// ====================================================================
// Code tokenizer (all "kind 0" languages, configured by descriptor flags).
//
//   x19 lang   x20 text   x21 i   x22 end   x23 state*   x24 spans
//   x25 flags  x26 ctype  x27 mode   x28 aux (CSS brace depth)
//   [sp,#0] line start   [sp,#8] first non-blank   [sp,#16] last '{' (CSS)
//   [sp,#24] scratch

        .p2align 2
_syn_code_line:
        ENTER   48
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        str     x2, [sp, #0]
        mov     x22, x3
        mov     x23, x4
        mov     x24, x5
        ldr     x25, [x19, #L_FLAGS]
        ADDR    x26, l_ctype
        ldr     x8, [x23]
        and     x27, x8, #0xff
        lsr     x28, x8, #8

        mov     x9, x21                         // first non-blank
1:      cmp     x9, x22
        b.hs    2f
        ldrb    w10, [x20, x9]
        ldrb    w11, [x26, x10]
        tbz     w11, #CB_SP, 2f
        add     x9, x9, #1
        b       1b
2:      str     x9, [sp, #8]

        mov     x9, #-1                         // CSS: index of the last '{'
        tbz     x25, #B_CSS, 4f
        mov     x10, x22
3:      cmp     x10, x21
        b.ls    4f
        sub     x10, x10, #1
        ldrb    w11, [x20, x10]
        cmp     w11, #'{'
        b.ne    3b
        mov     x9, x10
4:      str     x9, [sp, #16]

        // ---- continue a construct left open by the previous line
        cbz     x27, Lcl_linestart
        mov     x12, x27                        // mode to keep if still open
        cmp     x27, #1
        b.eq    Lcl_cont_block
        mov     x0, x20
        mov     x1, x21
        mov     x2, x22
        ubfx    x4, x25, #B_ESC, #1
        cmp     x27, #2
        b.eq    Lcl_cont_tdq
        cmp     x27, #3
        b.eq    Lcl_cont_tsq
        cmp     x27, #4
        b.eq    Lcl_cont_bt
        mov     x27, #0
        b       Lcl_linestart
Lcl_cont_block:
        ldr     x3, [x19, #L_BC]
        cbnz    x3, 1f
        mov     x27, #0
        b       Lcl_linestart
1:      mov     x0, x20
        mov     x1, x21
        mov     x2, x22
        bl      _syn_find_str
        mov     x11, #SYN_COMMENT
        mov     x12, #1
        mov     x27, #0
        b       Lcl_ml_finish
Lcl_cont_tdq:
        mov     w3, #'"'
        mov     x5, #1
        b       Lcl_cont_find
Lcl_cont_tsq:
        mov     w3, #'\''
        mov     x5, #1
        b       Lcl_cont_find
Lcl_cont_bt:
        mov     w3, #'`'
        tst     x25, #F_BTNOESC
        csel    x4, xzr, x4, ne
        mov     x5, #0
Lcl_cont_find:
        bl      _syn_find_close
        mov     x11, #SYN_STRING
        mov     x12, x27
        mov     x27, #0
        // fall through

// x0 = index after the closing delimiter or -1, x11 = class,
// x12 = mode to enter when the construct stays open
Lcl_ml_finish:
        mov     x10, x21
        tbnz    x0, #63, 1f
        mov     x21, x0
        EMITR   x10, x21, x11
        b       Lcl_main
1:      mov     x27, x12
        mov     x21, x22
        EMITR   x10, x21, x11
        b       Lcl_save

// ---- line-start rules -------------------------------------------------
Lcl_linestart:
        tbz     x25, #B_CPP, Lcl_ls_yaml        // C preprocessor: #directive
        ldr     x9, [sp, #8]
        cmp     x9, x22
        b.hs    Lcl_ls_yaml
        ldrb    w10, [x20, x9]
        cmp     w10, #'#'
        b.ne    Lcl_ls_yaml
        add     x11, x9, #1
1:      cmp     x11, x22
        b.hs    2f
        ldrb    w10, [x20, x11]
        ldrb    w13, [x26, x10]
        tbz     w13, #CB_SP, 2f
        add     x11, x11, #1
        b       1b
2:      mov     x12, x11                        // directive word
3:      cmp     x11, x22
        b.hs    4f
        ldrb    w10, [x20, x11]
        ldrb    w13, [x26, x10]
        tbz     w13, #CB_IDC, 4f
        cmp     w10, #0x80
        b.hs    4f
        add     x11, x11, #1
        b       3b
4:      cmp     x11, x12
        b.eq    Lcl_ls_yaml
        str     x12, [sp, #24]
        mov     x10, x9
        mov     x21, x11
        EMIT    x10, x21, SYN_PREPROC
        ldr     x12, [sp, #24]                  // include / import <file> -> string
        sub     x13, x21, x12
        mov     x0, x20
        mov     x1, x12
        mov     x2, x22
        cmp     x13, #7
        b.ne    5f
        CSTR    x3, "include"
        b       6f
5:      cmp     x13, #6
        b.ne    Lcl_main
        CSTR    x3, "import"
6:      bl      _syn_match_at
        cbz     x0, Lcl_main
        mov     x9, x21
7:      cmp     x9, x22
        b.hs    Lcl_main
        ldrb    w10, [x20, x9]
        ldrb    w13, [x26, x10]
        tbz     w13, #CB_SP, 8f
        add     x9, x9, #1
        b       7b
8:      cmp     w10, #'<'
        b.ne    Lcl_main
        str     x9, [sp, #24]
        mov     x0, x20
        add     x1, x9, #1
        mov     x2, x22
        CSTR    x3, ">"
        bl      _syn_find_str
        tbnz    x0, #63, Lcl_main
        ldr     x10, [sp, #24]
        mov     x21, x0
        EMIT    x10, x21, SYN_STRING
        b       Lcl_main

Lcl_ls_yaml:                                    // YAML: --- markers, "key:"
        tbz     x25, #B_YAML, Lcl_ls_ini
        mov     x0, x20
        ldr     x1, [sp, #0]
        mov     x2, x22
        CSTR    x3, "---"
        bl      _syn_match_at
        cbnz    x0, 1f
        mov     x0, x20
        ldr     x1, [sp, #0]
        mov     x2, x22
        CSTR    x3, "..."
        bl      _syn_match_at
        cbz     x0, 3f
1:      cmp     x0, x22
        b.hs    2f
        ldrb    w9, [x20, x0]
        ldrb    w10, [x26, x9]
        tbz     w10, #CB_SP, 3f
2:      ldr     x10, [sp, #0]
        mov     x21, x0
        EMIT    x10, x21, SYN_PREPROC
        b       Lcl_main
3:      ldr     x9, [sp, #8]
        cmp     x9, x22
        b.hs    Lcl_main
        ldrb    w10, [x20, x9]
        cmp     w10, #'-'                       // "- " list item prefix
        b.ne    5f
        add     x11, x9, #1
        cmp     x11, x22
        b.eq    4f
        ldrb    w12, [x20, x11]
        ldrb    w13, [x26, x12]
        tbz     w13, #CB_SP, 5f
4:      mov     x9, x11
41:     cmp     x9, x22
        b.hs    5f
        ldrb    w12, [x20, x9]
        ldrb    w13, [x26, x12]
        tbz     w13, #CB_SP, 5f
        add     x9, x9, #1
        b       41b
5:      mov     x21, x9
        cmp     x9, x22
        b.hs    Lcl_main
        ldrb    w10, [x20, x9]
        cmp     w10, #'"'
        b.eq    Lcl_main
        cmp     w10, #'\''
        b.eq    Lcl_main
        cmp     w10, #'#'
        b.eq    Lcl_main
        cmp     w10, #'{'
        b.eq    Lcl_main
        cmp     w10, #'['
        b.eq    Lcl_main
        mov     x11, x9
6:      cmp     x11, x22
        b.hs    Lcl_main
        ldrb    w12, [x20, x11]
        cmp     w12, #':'
        b.ne    7f
        add     x13, x11, #1
        cmp     x13, x22
        b.eq    Lcl_yaml_key
        ldrb    w14, [x20, x13]
        ldrb    w15, [x26, x14]
        tbnz    w15, #CB_SP, Lcl_yaml_key
        b       8f
7:      cmp     w12, #'#'
        b.ne    8f
        sub     x13, x11, #1
        ldrb    w14, [x20, x13]
        ldrb    w15, [x26, x14]
        tbnz    w15, #CB_SP, Lcl_main
8:      add     x11, x11, #1
        b       6b
Lcl_yaml_key:
        mov     x15, #SYN_KEY
        // fall through

// key text is [x9, x11) (x11 = separator), x15 = class: trim blanks, emit,
// resume after the separator
Lcl_key_found:
        mov     x12, x11
1:      cmp     x12, x9
        b.ls    Lcl_main
        sub     x13, x12, #1
        ldrb    w14, [x20, x13]
        ldrb    w14, [x26, x14]
        tbz     w14, #CB_SP, 2f
        mov     x12, x13
        b       1b
2:      str     x11, [sp, #24]
        mov     x10, x9
        mov     x21, x12
        EMITR   x10, x21, x15                   // x15 = class (set by caller)
        ldr     x21, [sp, #24]
        add     x21, x21, #1
        b       Lcl_main

Lcl_ls_ini:                                     // INI / TOML: [section], key =
        tbz     x25, #B_INI, Lcl_ls_docker
        ldr     x9, [sp, #8]
        cmp     x9, x22
        b.hs    Lcl_main
        ldrb    w10, [x20, x9]
        cmp     w10, #'['
        b.ne    2f
        mov     x0, x20
        add     x1, x9, #1
        mov     x2, x22
        CSTR    x3, "]"
        bl      _syn_find_str
        tbnz    x0, #63, Lcl_main
        cmp     x0, x22
        b.hs    1f
        ldrb    w10, [x20, x0]
        cmp     w10, #']'                       // TOML [[array]]
        b.ne    1f
        add     x0, x0, #1
1:      ldr     x10, [sp, #8]
        mov     x21, x0
        EMIT    x10, x21, SYN_HEADING
        b       Lcl_main
2:      cmp     w10, #';'
        b.eq    Lcl_main
        cmp     w10, #'#'
        b.eq    Lcl_main
        mov     x11, x9
3:      cmp     x11, x22
        b.hs    Lcl_main
        ldrb    w12, [x20, x11]
        cmp     w12, #'='
        b.eq    4f
        add     x11, x11, #1
        b       3b
4:      mov     x15, #SYN_KEY
        b       Lcl_key_found

Lcl_ls_docker:                                  // Dockerfile: INSTRUCTION at line start
        tbz     x25, #B_DOCKER, Lcl_ls_make
        ldr     x9, [sp, #8]
        mov     x11, x9
1:      cmp     x11, x22
        b.hs    2f
        ldrb    w12, [x20, x11]
        ldrb    w13, [x26, x12]
        tbz     w13, #CB_ALPHA, 2f
        add     x11, x11, #1
        b       1b
2:      cmp     x11, x9
        b.eq    Lcl_main
        str     x11, [sp, #24]
        ldr     x0, [x19, #L_KW]
        add     x1, x20, x9
        sub     x2, x11, x9
        mov     x3, #1
        bl      _syn_kw
        cbz     x0, Lcl_main
        ldr     x10, [sp, #8]
        ldr     x21, [sp, #24]
        EMIT    x10, x21, SYN_KEYWORD
        b       Lcl_main

Lcl_ls_make:                                    // Makefile: target: at column 0
        tbz     x25, #B_MAKE, Lcl_ls_asm
        ldr     x9, [sp, #0]
        cmp     x9, x22
        b.hs    Lcl_main
        ldrb    w10, [x20, x9]
        cmp     w10, #'#'
        b.eq    Lcl_main
        ldrb    w11, [x26, x10]
        tbnz    w11, #CB_SP, Lcl_main           // recipe / indented line
        mov     x11, x9
1:      cmp     x11, x22
        b.hs    Lcl_main
        ldrb    w12, [x20, x11]
        cmp     w12, #'='
        b.eq    Lcl_main
        cmp     w12, #'#'
        b.eq    Lcl_main
        cmp     w12, #':'
        b.eq    2f
        add     x11, x11, #1
        b       1b
2:      add     x13, x11, #1
        cmp     x13, x22
        b.hs    3f
        ldrb    w14, [x20, x13]
        cmp     w14, #'='                       // := assignment
        b.eq    Lcl_main
3:      mov     x15, #SYN_FUNC
        b       Lcl_key_found

Lcl_ls_asm:                                     // assembly: label:  mnemonic / .directive
        tbz     x25, #B_ASM, Lcl_main
        ldr     x9, [sp, #8]
        mov     x11, x9
1:      cmp     x11, x22
        b.hs    3f
        ldrb    w12, [x20, x11]
        ldrb    w13, [x26, x12]
        tbnz    w13, #CB_IDC, 2f
        cmp     w12, #'.'
        b.eq    2f
        cmp     w12, #'$'
        b.eq    2f
        cmp     w12, #'\\'
        b.eq    2f
        cmp     w12, #'@'
        b.ne    3f
2:      add     x11, x11, #1
        b       1b
3:      cmp     x11, x9
        b.eq    Lcl_asm_word
        cmp     x11, x22
        b.hs    Lcl_asm_word
        ldrb    w12, [x20, x11]
        cmp     w12, #':'
        b.ne    Lcl_asm_word
        str     x11, [sp, #24]
        mov     x10, x9
        mov     x21, x11
        EMIT    x10, x21, SYN_FUNC
        ldr     x9, [sp, #24]
        add     x9, x9, #1
4:      cmp     x9, x22
        b.hs    Lcl_asm_word
        ldrb    w12, [x20, x9]
        ldrb    w13, [x26, x12]
        tbz     w13, #CB_SP, Lcl_asm_word
        add     x9, x9, #1
        b       4b
Lcl_asm_word:
        mov     x21, x9
        cmp     x9, x22
        b.hs    Lcl_main
        ldrb    w12, [x20, x9]
        mov     x14, #SYN_KEYWORD
        cmp     w12, #'.'
        b.ne    6f
        add     x13, x9, #1
        cmp     x13, x22
        b.hs    Lcl_main
        ldrb    w12, [x20, x13]
        ldrb    w13, [x26, x12]
        tbz     w13, #CB_ALPHA, Lcl_main
        mov     x14, #SYN_PREPROC
        b       7f
6:      cmp     w12, #0x80
        b.hs    Lcl_main
        ldrb    w13, [x26, x12]
        tbz     w13, #CB_IDS, Lcl_main
7:      mov     x11, x9
8:      add     x11, x11, #1
        cmp     x11, x22
        b.hs    9f
        ldrb    w12, [x20, x11]
        ldrb    w13, [x26, x12]
        tbnz    w13, #CB_WORD, 8b
9:      mov     x10, x21
        mov     x21, x11
        EMITR   x10, x21, x14
        b       Lcl_main

// ---- main token loop --------------------------------------------------
Lcl_main:
        cmp     x21, x22
        b.hs    Lcl_save
        ldrb    w9, [x20, x21]
        ldrb    w10, [x26, x9]
        tbnz    w10, #CB_SP, Lcl_adv1

        ldr     x3, [x19, #L_LC1]               // line comments
        cbz     x3, Lcl_lc2
        ldrb    w11, [x3]
        cmp     w11, w9
        b.ne    Lcl_lc2
        mov     x0, x20
        mov     x1, x21
        mov     x2, x22
        bl      _syn_match_at
        cbnz    x0, Lcl_lc_hit
Lcl_lc2:
        ldr     x3, [x19, #L_LC2]
        cbz     x3, Lcl_bo
        ldrb    w11, [x3]
        ldrb    w9, [x20, x21]
        cmp     w11, w9
        b.ne    Lcl_bo
        mov     x0, x20
        mov     x1, x21
        mov     x2, x22
        bl      _syn_match_at
        cbz     x0, Lcl_bo
Lcl_lc_hit:
        tbz     x25, #B_HASHWORD, 1f            // '#' needs a word start here
        ldrb    w9, [x20, x21]
        cmp     w9, #'#'
        b.ne    1f
        ldr     x10, [sp, #0]
        cmp     x21, x10
        b.eq    1f
        sub     x10, x21, #1
        ldrb    w11, [x20, x10]
        ldrb    w12, [x26, x11]
        tbz     w12, #CB_SP, Lcl_bo
1:      mov     x10, x21
        mov     x21, x22
        EMIT    x10, x21, SYN_COMMENT
        b       Lcl_save

Lcl_bo:                                         // block comment
        ldrb    w9, [x20, x21]
        ldr     x3, [x19, #L_BO]
        cbz     x3, Lcl_tok
        ldrb    w11, [x3]
        cmp     w11, w9
        b.ne    Lcl_tok
        mov     x0, x20
        mov     x1, x21
        mov     x2, x22
        bl      _syn_match_at
        cbz     x0, Lcl_tok
        mov     x1, x0
        mov     x0, x20
        mov     x2, x22
        ldr     x3, [x19, #L_BC]
        bl      _syn_find_str
        mov     x11, #SYN_COMMENT
        mov     x12, #1
        b       Lcl_ml_finish

Lcl_tok:
        ldrb    w9, [x20, x21]
        cmp     w9, #'"'
        b.eq    Lcl_dq
        cmp     w9, #'\''
        b.eq    Lcl_sq
        cmp     w9, #'`'
        b.eq    Lcl_bt
        cmp     w9, #'#'
        b.eq    Lcl_hash
        cmp     w9, #'$'
        b.eq    Lcl_dollar
        cmp     w9, #'@'
        b.eq    Lcl_at
        cmp     w9, #'&'
        b.eq    Lcl_anchor
        cmp     w9, #'*'
        b.eq    Lcl_anchor
        cmp     w9, #'\\'
        b.eq    Lcl_bslash
        cmp     w9, #'{'
        b.eq    Lcl_lbrace
        cmp     w9, #'}'
        b.eq    Lcl_rbrace
        cmp     w9, #'.'
        b.eq    Lcl_dot
        cmp     w9, #'-'
        b.eq    Lcl_dash
        ldrb    w10, [x26, x9]
        tbnz    w10, #CB_DIG, Lcl_num
        tbnz    w10, #CB_IDS, Lcl_ident
Lcl_adv1:
        add     x21, x21, #1
        b       Lcl_main

// ---- strings
Lcl_dq:
        tbz     x25, #B_DQ, Lcl_adv1
        ubfx    x4, x25, #B_ESC, #1
        mov     w3, #'"'
        mov     x5, #0
        tbz     x25, #B_TDQ, Lcl_str_scan
        mov     x12, #2
        b       Lcl_triple
Lcl_sq:
        tbz     x25, #B_SQ, Lcl_adv1
        tbnz    x25, #B_SQSHORT, Lcl_sq_short
        ubfx    x4, x25, #B_ESC, #1
        mov     w3, #'\''
        mov     x5, #0
        tbz     x25, #B_TSQ, Lcl_sq_single
        mov     x12, #3
        b       Lcl_triple
Lcl_sq_single:
        tbz     x25, #B_SQNOESC, Lcl_str_scan
        mov     x4, #0
        mov     x5, #1
        b       Lcl_str_scan
Lcl_sq_short:                                   // Rust: 'c' / '\n' literal, else a lifetime
        add     x10, x21, #1
        cmp     x10, x22
        b.hs    Lcl_adv1
        ldrb    w11, [x20, x10]
        mov     w3, #'\''
        mov     x4, #1
        mov     x5, #0
        cmp     w11, #'\\'
        b.eq    Lcl_str_scan
        add     x10, x10, #1
1:      cmp     x10, x22
        b.hs    Lcl_adv1
        ldrb    w11, [x20, x10]
        and     w12, w11, #0xC0
        cmp     w12, #0x80
        b.ne    2f
        add     x10, x10, #1
        b       1b
2:      cmp     w11, #'\''
        b.ne    Lcl_adv1
        mov     x11, x21
        add     x21, x10, #1
        EMIT    x11, x21, SYN_STRING
        b       Lcl_main
Lcl_bt:
        ubfx    x4, x25, #B_ESC, #1
        tst     x25, #F_BTNOESC
        csel    x4, xzr, x4, ne
        mov     w3, #'`'
        mov     x5, #0
        tbnz    x25, #B_BTML, 1f
        tbz     x25, #B_BT, Lcl_adv1
        b       Lcl_str_scan
1:      mov     x0, x20
        add     x1, x21, #1
        mov     x2, x22
        bl      _syn_find_close
        mov     x11, #SYN_STRING
        mov     x12, #4
        b       Lcl_ml_finish

// w3 = quote, x4 = escapes, x12 = mode for an unterminated triple quote
Lcl_triple:
        add     x10, x21, #2
        cmp     x10, x22
        b.hs    Lcl_str_scan
        ldrb    w11, [x20, x10]
        cmp     w11, w3
        b.ne    Lcl_str_scan
        sub     x10, x10, #1
        ldrb    w11, [x20, x10]
        cmp     w11, w3
        b.ne    Lcl_str_scan
        mov     x0, x20
        add     x1, x21, #3
        mov     x2, x22
        mov     x5, #1
        bl      _syn_find_close
        mov     x11, #SYN_STRING
        b       Lcl_ml_finish

// single-line string at i: w3 = quote, x4 = escapes, x5 = doubling
Lcl_str_scan:
        mov     x0, x20
        mov     x1, x21
        mov     x2, x22
        bl      _syn_scan_str
        mov     x10, x21
        mov     x21, x0
        mov     x11, #SYN_STRING
        tbz     x25, #B_KEYSTR, 2f              // "key": -> key
        mov     x12, x21
1:      cmp     x12, x22
        b.hs    2f
        ldrb    w13, [x20, x12]
        cmp     w13, #':'
        b.eq    3f
        ldrb    w14, [x26, x13]
        tbz     w14, #CB_SP, 2f
        add     x12, x12, #1
        b       1b
3:      mov     x11, #SYN_KEY
2:      EMITR   x10, x21, x11
        b       Lcl_main

// ---- '#': CSS colors, Rust attributes, asm immediates
Lcl_hash:
        add     x10, x21, #1
        tbz     x25, #B_CSS, Lcl_hash_rust
        cbz     x28, Lcl_adv1                   // outside a block it's an #id selector
        mov     x11, x10
1:      cmp     x11, x22
        b.hs    2f
        ldrb    w12, [x20, x11]
        ldrb    w13, [x26, x12]
        tbz     w13, #CB_HEX, 2f
        add     x11, x11, #1
        b       1b
2:      sub     x12, x11, x10
        cmp     x12, #3
        b.eq    3f
        cmp     x12, #4
        b.eq    3f
        cmp     x12, #6
        b.eq    3f
        cmp     x12, #8
        b.ne    Lcl_adv1
3:      cmp     x11, x22
        b.hs    4f
        ldrb    w12, [x20, x11]
        ldrb    w13, [x26, x12]
        tbnz    w13, #CB_IDC, Lcl_adv1
4:      mov     x10, x21
        mov     x21, x11
        EMIT    x10, x21, SYN_NUMBER
        b       Lcl_main
Lcl_hash_rust:
        tbz     x25, #B_RATTR, Lcl_hash_asm
        cmp     x10, x22
        b.hs    Lcl_adv1
        ldrb    w12, [x20, x10]
        cmp     w12, #'!'
        b.ne    1f
        add     x10, x10, #1
        cmp     x10, x22
        b.hs    Lcl_adv1
        ldrb    w12, [x20, x10]
1:      cmp     w12, #'['
        b.ne    Lcl_adv1
        mov     x0, x20
        mov     x1, x10
        mov     x2, x22
        CSTR    x3, "]"
        bl      _syn_find_str
        tbz     x0, #63, 2f
        mov     x0, x22
2:      mov     x10, x21
        mov     x21, x0
        EMIT    x10, x21, SYN_PREPROC
        b       Lcl_main
Lcl_hash_asm:
        tbz     x25, #B_ASM, Lcl_adv1
        cmp     x10, x22
        b.hs    Lcl_adv1
        ldrb    w12, [x20, x10]
        cmp     w12, #'-'
        b.ne    1f
        add     x10, x10, #1
        cmp     x10, x22
        b.hs    Lcl_adv1
        ldrb    w12, [x20, x10]
1:      sub     w13, w12, #'0'
        cmp     w13, #9
        b.hi    Lcl_adv1
        mov     x0, x20
        mov     x1, x10
        mov     x2, x22
        mov     x3, x26
        mov     x4, x25
        bl      _syn_scan_num
        mov     x10, x21
        mov     x21, x0
        EMIT    x10, x21, SYN_NUMBER
        b       Lcl_main

// ---- '$': shell / make / PHP variables, or part of a JS identifier
Lcl_dollar:
        tbnz    x25, #B_DOLLARVAR, 1f
        tbnz    x25, #B_DOLLARID, Lcl_ident
        b       Lcl_adv1
1:      add     x10, x21, #1
        cmp     x10, x22
        b.hs    Lcl_adv1
        ldrb    w12, [x20, x10]
        cmp     w12, #'{'
        b.eq    2f
        cmp     w12, #'('
        b.eq    3f
        ldrb    w13, [x26, x12]
        tbnz    w13, #CB_IDS, 5f
        tbnz    w13, #CB_DIG, 4f
        cmp     w12, #'#'
        b.eq    4f
        cmp     w12, #'?'
        b.eq    4f
        cmp     w12, #'@'
        b.eq    4f
        cmp     w12, #'*'
        b.eq    4f
        cmp     w12, #'!'
        b.eq    4f
        cmp     w12, #'$'
        b.eq    4f
        cmp     w12, #'-'
        b.ne    Lcl_adv1
4:      add     x11, x10, #1
        b       9f
2:      CSTR    x3, "}"
        b       6f
3:      CSTR    x3, ")"
6:      mov     x0, x20
        mov     x1, x10
        mov     x2, x22
        bl      _syn_find_str
        mov     x11, x0
        tbz     x11, #63, 9f
        mov     x11, x22
        b       9f
5:      mov     x11, x10
7:      add     x11, x11, #1
        cmp     x11, x22
        b.hs    9f
        ldrb    w12, [x20, x11]
        ldrb    w13, [x26, x12]
        tbnz    w13, #CB_IDC, 7b
9:      mov     x10, x21
        mov     x21, x11
        EMIT    x10, x21, SYN_PREPROC
        b       Lcl_main

// ---- '@Annotation' / '@media' / '@PAGE'
Lcl_at:
        tbz     x25, #B_AT, Lcl_adv1
        add     x10, x21, #1
        cmp     x10, x22
        b.hs    Lcl_adv1
        ldrb    w12, [x20, x10]
        ldrb    w13, [x26, x12]
        tbz     w13, #CB_IDS, Lcl_adv1
        mov     x11, x10
1:      add     x11, x11, #1
        cmp     x11, x22
        b.hs    2f
        ldrb    w12, [x20, x11]
        ldrb    w13, [x26, x12]
        tbnz    w13, #CB_IDC, 1b
        cmp     w12, #'.'
        b.ne    2f
        add     x12, x11, #1                    // a dot continues only before a letter
        cmp     x12, x22
        b.hs    2f
        ldrb    w12, [x20, x12]
        ldrb    w13, [x26, x12]
        tbnz    w13, #CB_IDS, 1b
2:      mov     x10, x21
        mov     x21, x11
        EMIT    x10, x21, SYN_PREPROC
        b       Lcl_main

// ---- YAML &anchor / *alias
Lcl_anchor:
        tbz     x25, #B_YAML, Lcl_adv1
        add     x11, x21, #1
1:      cmp     x11, x22
        b.hs    2f
        ldrb    w12, [x20, x11]
        cmp     w12, #'-'
        b.eq    3f
        cmp     w12, #0x80
        b.hs    2f
        ldrb    w13, [x26, x12]
        tbz     w13, #CB_IDC, 2f
3:      add     x11, x11, #1
        b       1b
2:      add     x12, x21, #1
        cmp     x11, x12
        b.eq    Lcl_adv1
        mov     x10, x21
        mov     x21, x11
        EMIT    x10, x21, SYN_PREPROC
        b       Lcl_main

// ---- backslash: asm macro argument, otherwise escapes the next char
Lcl_bslash:
        add     x10, x21, #1
        tbz     x25, #B_ASM, 5f
        cmp     x10, x22
        b.hs    Lcl_adv1
        ldrb    w12, [x20, x10]
        add     x11, x10, #1
        cmp     w12, #'@'
        b.eq    4f
        cmp     w12, #'('
        b.ne    1f
        cmp     x11, x22
        b.hs    4f
        ldrb    w12, [x20, x11]
        cmp     w12, #')'
        b.ne    4f
        add     x11, x11, #1
        b       4f
1:      ldrb    w13, [x26, x12]
        tbz     w13, #CB_IDS, 5f
2:      cmp     x11, x22
        b.hs    4f
        ldrb    w12, [x20, x11]
        ldrb    w13, [x26, x12]
        tbz     w13, #CB_IDC, 4f
        add     x11, x11, #1
        b       2b
4:      mov     x10, x21
        mov     x21, x11
        EMIT    x10, x21, SYN_PREPROC
        b       Lcl_main
5:      add     x21, x21, #2
        cmp     x21, x22
        csel    x21, x22, x21, hi
        b       Lcl_main

// ---- CSS brace depth
Lcl_lbrace:
        tbz     x25, #B_CSS, Lcl_adv1
        add     x28, x28, #1
        b       Lcl_adv1
Lcl_rbrace:
        tbz     x25, #B_CSS, Lcl_adv1
        cbz     x28, Lcl_adv1
        sub     x28, x28, #1
        b       Lcl_adv1

// ---- '.5' numbers
Lcl_dot:
        add     x10, x21, #1
        cmp     x10, x22
        b.hs    Lcl_adv1
        ldrb    w12, [x20, x10]
        sub     w13, w12, #'0'
        cmp     w13, #9
        b.hi    Lcl_adv1
        ldr     x11, [sp, #0]
        cmp     x21, x11
        b.eq    Lcl_num
        sub     x11, x21, #1
        ldrb    w12, [x20, x11]
        cmp     w12, #'.'
        b.eq    Lcl_adv1
        ldrb    w13, [x26, x12]
        tbnz    w13, #CB_IDC, Lcl_adv1
        b       Lcl_num

// ---- CSS identifiers may start with '-' (-webkit-x, --var)
Lcl_dash:
        tbz     x25, #B_CSS, Lcl_adv1
        add     x10, x21, #1
        cmp     x10, x22
        b.hs    Lcl_adv1
        ldrb    w12, [x20, x10]
        cmp     w12, #'-'
        b.eq    Lcl_ident
        ldrb    w13, [x26, x12]
        tbnz    w13, #CB_ALPHA, Lcl_ident
        b       Lcl_adv1

Lcl_num:
        mov     x0, x20
        mov     x1, x21
        mov     x2, x22
        mov     x3, x26
        mov     x4, x25
        bl      _syn_scan_num
        mov     x10, x21
        mov     x21, x0
        EMIT    x10, x21, SYN_NUMBER
        b       Lcl_main

// ---- identifiers: keyword / type / function / register / CSS key
Lcl_ident:
        mov     x11, x21
1:      add     x11, x11, #1
        cmp     x11, x22
        b.hs    2f
        ldrb    w12, [x20, x11]
        ldrb    w13, [x26, x12]
        tbnz    w13, #CB_IDC, 1b
        cmp     w12, #'$'
        b.ne    3f
        tbnz    x25, #B_DOLLARID, 1b
3:      cmp     w12, #'-'
        b.ne    2f
        tbnz    x25, #B_CSS, 1b
2:      str     x11, [sp, #24]                  // word = [x21, x11)
        tbnz    x25, #B_ASM, Lcl_id_asm
        tbnz    x25, #B_CSS, Lcl_id_css
        tbnz    x25, #B_DOCKER, Lcl_id_cap
Lcl_id_kw:
        ldr     x0, [x19, #L_KW]
        add     x1, x20, x21
        sub     x2, x11, x21
        ubfx    x3, x25, #B_CASEI, #1
        bl      _syn_kw
        cbz     x0, Lcl_id_cap
        mov     x11, #SYN_KEYWORD
        b       Lcl_id_emit
Lcl_id_cap:
        tbz     x25, #B_CAPTYPE, Lcl_id_func
        ldrb    w12, [x20, x21]
        ldrb    w13, [x26, x12]
        tbz     w13, #CB_UP, Lcl_id_func
        mov     x11, #SYN_TYPE
        b       Lcl_id_emit
Lcl_id_func:
        tbz     x25, #B_FUNC, Lcl_id_none
        ldr     x12, [sp, #24]
1:      cmp     x12, x22
        b.hs    Lcl_id_none
        ldrb    w13, [x20, x12]
        cmp     w13, #'('
        b.eq    2f
        ldrb    w14, [x26, x13]
        tbz     w14, #CB_SP, Lcl_id_none
        add     x12, x12, #1
        b       1b
2:      mov     x11, #SYN_FUNC
        b       Lcl_id_emit
Lcl_id_asm:
        add     x0, x20, x21
        sub     x1, x11, x21
        bl      _syn_is_reg
        cbz     x0, Lcl_id_none
        mov     x11, #SYN_TYPE
        b       Lcl_id_emit
Lcl_id_css:                                     // property: inside { }, followed by ':'
        ldr     x12, [sp, #24]
1:      cmp     x12, x22
        b.hs    Lcl_id_kw
        ldrb    w13, [x20, x12]
        cmp     w13, #':'
        b.eq    2f
        ldrb    w14, [x26, x13]
        tbz     w14, #CB_SP, Lcl_id_kw
        add     x12, x12, #1
        b       1b
2:      cbz     x28, Lcl_id_kw
        ldr     x13, [sp, #16]                  // a '{' later on the line: a selector
        cmp     x13, x21
        b.ge    Lcl_id_kw
        mov     x11, #SYN_KEY
        b       Lcl_id_emit
Lcl_id_none:
        ldr     x21, [sp, #24]
        b       Lcl_main
Lcl_id_emit:
        mov     x10, x21
        ldr     x21, [sp, #24]
        EMITR   x10, x21, x11
        b       Lcl_main

Lcl_save:
        and     x27, x27, #0xff
        orr     x8, x27, x28, lsl #8
        str     x8, [x23]
        LEAVE

// ====================================================================
// HTML / XML tokenizer (kind 1)
//   x20 text  x21 i  x22 end  x23 state*  x24 spans  x26 ctype  x27 mode

        .p2align 2
_syn_html_line:
        ENTER   16
        mov     x20, x1
        mov     x21, x2
        mov     x22, x3
        mov     x23, x4
        mov     x24, x5
        ADDR    x26, l_ctype
        ldr     x8, [x23]
        and     x27, x8, #0xff
        cmp     x27, #1
        b.eq    Lhl_cont
        cmp     x27, #9
        b.eq    Lhl_attr
        mov     x27, #0
        b       Lhl_text
Lhl_cont:                                       // inside <!-- -->
        mov     x0, x20
        mov     x1, x21
        mov     x2, x22
        CSTR    x3, "-->"
        bl      _syn_find_str
        mov     x10, x21
        tbnz    x0, #63, 1f
        mov     x21, x0
        mov     x27, #0
        EMIT    x10, x21, SYN_COMMENT
        b       Lhl_text
1:      mov     x21, x22
        EMIT    x10, x21, SYN_COMMENT
        b       Lhl_save

Lhl_text:
        cmp     x21, x22
        b.hs    Lhl_save
        ldrb    w9, [x20, x21]
        cmp     w9, #'<'
        b.eq    Lhl_lt
        cmp     w9, #'&'
        b.eq    Lhl_amp
Lhl_adv:
        add     x21, x21, #1
        b       Lhl_text
Lhl_lt:
        mov     x0, x20
        mov     x1, x21
        mov     x2, x22
        CSTR    x3, "<!--"
        bl      _syn_match_at
        cbz     x0, 1f
        mov     x1, x0
        mov     x0, x20
        mov     x2, x22
        CSTR    x3, "-->"
        bl      _syn_find_str
        mov     x10, x21
        tbnz    x0, #63, 2f
        mov     x21, x0
        EMIT    x10, x21, SYN_COMMENT
        b       Lhl_text
2:      mov     x27, #1
        mov     x21, x22
        EMIT    x10, x21, SYN_COMMENT
        b       Lhl_save
1:      add     x10, x21, #1
        cmp     x10, x22
        b.hs    Lhl_adv
        ldrb    w12, [x20, x10]
        cmp     w12, #'!'
        b.eq    3f
        cmp     w12, #'?'
        b.eq    3f
        cmp     w12, #'/'
        b.ne    4f
        add     x10, x10, #1
        cmp     x10, x22
        b.hs    Lhl_adv
        ldrb    w12, [x20, x10]
4:      ldrb    w13, [x26, x12]
        tbz     w13, #CB_ALPHA, Lhl_adv
        mov     x11, x10
5:      add     x11, x11, #1
        cmp     x11, x22
        b.hs    6f
        ldrb    w12, [x20, x11]
        ldrb    w13, [x26, x12]
        tbnz    w13, #CB_IDC, 5b
        cmp     w12, #':'
        b.eq    5b
        cmp     w12, #'-'
        b.eq    5b
        cmp     w12, #'.'
        b.eq    5b
6:      mov     x21, x11
        EMIT    x10, x21, SYN_KEYWORD           // tag name
        mov     x27, #9
        b       Lhl_attr
3:      mov     x0, x20                         // <!DOCTYPE ...> <?xml ...?>
        mov     x1, x10
        mov     x2, x22
        CSTR    x3, ">"
        bl      _syn_find_str
        tbz     x0, #63, 7f
        mov     x0, x22
7:      mov     x10, x21
        mov     x21, x0
        EMIT    x10, x21, SYN_PREPROC
        b       Lhl_text
Lhl_amp:                                        // &name; &#123; &#x1F;
        add     x11, x21, #1
        cmp     x11, x22
        b.hs    Lhl_adv
        ldrb    w12, [x20, x11]
        cmp     w12, #'#'
        b.ne    1f
        add     x11, x11, #1
1:      mov     x10, x11
2:      cmp     x11, x22
        b.hs    Lhl_adv
        ldrb    w12, [x20, x11]
        cmp     w12, #';'
        b.eq    3f
        cmp     w12, #0x80
        b.hs    Lhl_adv
        ldrb    w13, [x26, x12]
        tbz     w13, #CB_IDC, Lhl_adv
        add     x11, x11, #1
        sub     x13, x11, x21
        cmp     x13, #32
        b.hi    Lhl_adv
        b       2b
3:      cmp     x11, x10
        b.eq    Lhl_adv
        mov     x10, x21
        add     x21, x11, #1
        EMIT    x10, x21, SYN_PREPROC
        b       Lhl_text

Lhl_attr:                                       // inside <tag ...>
        cmp     x21, x22
        b.hs    Lhl_save
        ldrb    w9, [x20, x21]
        cmp     w9, #'>'
        b.eq    1f
        cmp     w9, #'"'
        b.eq    2f
        cmp     w9, #'\''
        b.eq    2f
        ldrb    w10, [x26, x9]
        tbnz    w10, #CB_IDS, 3f
        cmp     w9, #':'
        b.eq    3f
        cmp     w9, #'@'
        b.eq    3f
        add     x21, x21, #1
        b       Lhl_attr
1:      add     x21, x21, #1
        mov     x27, #0
        b       Lhl_text
2:      mov     x0, x20
        mov     x1, x21
        mov     x2, x22
        mov     w3, w9
        mov     x4, #0
        mov     x5, #0
        bl      _syn_scan_str
        mov     x10, x21
        mov     x21, x0
        EMIT    x10, x21, SYN_STRING
        b       Lhl_attr
3:      mov     x11, x21
4:      add     x11, x11, #1
        cmp     x11, x22
        b.hs    5f
        ldrb    w12, [x20, x11]
        ldrb    w13, [x26, x12]
        tbnz    w13, #CB_IDC, 4b
        cmp     w12, #'-'
        b.eq    4b
        cmp     w12, #':'
        b.eq    4b
        cmp     w12, #'.'
        b.eq    4b
5:      mov     x10, x21
        mov     x21, x11
        EMIT    x10, x21, SYN_KEY               // attribute name
        b       Lhl_attr
Lhl_save:
        str     x27, [x23]
        LEAVE

// ====================================================================
// Markdown source tokenizer (kind 2)
//   x19 flags: bit0 = no ']' left on the line, bit1 = no ')' left
//   x20 text  x21 i  x22 end  x23 state*  x24 spans  x25 line start
//   x26 ctype  x27 mode  x28 aux   [sp,#0] link start

        .p2align 2
_syn_md_line:
        ENTER   16
        mov     x20, x1
        mov     x21, x2
        mov     x25, x2
        mov     x22, x3
        mov     x23, x4
        mov     x24, x5
        ADDR    x26, l_ctype
        mov     x19, #0
        ldr     x8, [x23]
        and     x27, x8, #0xff
        lsr     x28, x8, #8
        cmp     x27, #5
        b.eq    Lml_fence
        cmp     x27, #1
        b.eq    Lml_cont
        mov     x27, #0
        mov     x28, #0
        b       Lml_start

Lml_fence:                                      // inside ``` / ~~~ : all code
        and     w11, w28, #0xff                 // fence char
        lsr     x12, x28, #8                    // fence length
        mov     x9, x21
        mov     x13, #0
1:      cmp     x9, x22
        b.hs    Lml_fbody
        ldrb    w10, [x20, x9]
        cmp     w10, #' '
        b.ne    2f
        add     x9, x9, #1
        add     x13, x13, #1
        cmp     x13, #3
        b.hi    Lml_fbody
        b       1b
2:      mov     x14, x9
3:      cmp     x14, x22
        b.hs    4f
        ldrb    w10, [x20, x14]
        cmp     w10, w11
        b.ne    4f
        add     x14, x14, #1
        b       3b
4:      sub     x15, x14, x9
        cmp     x15, x12
        b.lo    Lml_fbody
5:      cmp     x14, x22                        // closing fence: only blanks after
        b.hs    6f
        ldrb    w10, [x20, x14]
        ldrb    w13, [x26, x10]
        tbz     w13, #CB_SP, Lml_fbody
        add     x14, x14, #1
        b       5b
6:      mov     x27, #0
        mov     x28, #0
Lml_fbody:
        mov     x10, x21
        mov     x21, x22
        EMIT    x10, x21, SYN_STRING
        b       Lml_save

Lml_cont:                                       // inside <!-- -->
        mov     x0, x20
        mov     x1, x21
        mov     x2, x22
        CSTR    x3, "-->"
        bl      _syn_find_str
        mov     x10, x21
        tbnz    x0, #63, 1f
        mov     x21, x0
        mov     x27, #0
        EMIT    x10, x21, SYN_COMMENT
        b       Lml_inline
1:      mov     x21, x22
        EMIT    x10, x21, SYN_COMMENT
        b       Lml_save

Lml_start:
        mov     x9, x21                         // first non-blank
1:      cmp     x9, x22
        b.hs    Lml_save
        ldrb    w10, [x20, x9]
        ldrb    w11, [x26, x10]
        tbz     w11, #CB_SP, 2f
        add     x9, x9, #1
        b       1b
2:      sub     x13, x9, x25                    // indentation
        cmp     x13, #3
        b.hi    Lml_quote
        cmp     w10, #'`'
        b.eq    Lml_tfence
        cmp     w10, #'~'
        b.eq    Lml_tfence
        cmp     w10, #'#'
        b.eq    Lml_thead
        b       Lml_quote

Lml_tfence:                                     // ``` or ~~~ (3+) opens a fence
        mov     x14, x9
1:      add     x14, x14, #1
        cmp     x14, x22
        b.hs    2f
        ldrb    w11, [x20, x14]
        cmp     w11, w10
        b.eq    1b
2:      sub     x15, x14, x9
        cmp     x15, #3
        b.lo    Lml_quote
        cmp     w10, #'`'                       // a backtick in the info string: inline code
        b.ne    4f
        mov     x11, x14
3:      cmp     x11, x22
        b.hs    4f
        ldrb    w12, [x20, x11]
        cmp     w12, #'`'
        b.eq    Lml_quote
        add     x11, x11, #1
        b       3b
4:      mov     x27, #5
        orr     x28, x10, x15, lsl #8
        mov     x10, x9
        mov     x21, x22
        EMIT    x10, x21, SYN_STRING
        b       Lml_save

Lml_thead:                                      // # .. ###### heading
        mov     x14, x9
1:      add     x14, x14, #1
        cmp     x14, x22
        b.hs    2f
        ldrb    w11, [x20, x14]
        cmp     w11, #'#'
        b.eq    1b
        ldrb    w12, [x26, x11]
        tbz     w12, #CB_SP, Lml_quote
2:      sub     x15, x14, x9
        cmp     x15, #6
        b.hi    Lml_quote
        mov     x10, x9
        mov     x21, x22
        EMIT    x10, x21, SYN_HEADING
        b       Lml_save

Lml_quote:                                      // '>' blockquote markers
        mov     x21, x9
1:      cmp     x21, x22
        b.hs    Lml_save
        ldrb    w10, [x20, x21]
        cmp     w10, #'>'
        b.ne    Lml_list
        mov     x10, x21
        add     x21, x21, #1
        EMIT    x10, x21, SYN_PREPROC
2:      cmp     x21, x22
        b.hs    Lml_save
        ldrb    w10, [x20, x21]
        ldrb    w11, [x26, x10]
        tbz     w11, #CB_SP, 1b
        add     x21, x21, #1
        b       2b

Lml_list:                                       // w10 = text[i]
        cmp     w10, #'-'
        b.eq    Lml_hr
        cmp     w10, #'*'
        b.eq    Lml_hr
        cmp     w10, #'_'
        b.eq    Lml_hr
        cmp     w10, #'+'
        b.eq    Lml_bullet
        sub     w11, w10, #'0'
        cmp     w11, #9
        b.ls    Lml_ordered
        b       Lml_inline
Lml_hr:                                         // --- *** ___ (spaces allowed)
        mov     x11, x21
        mov     x12, #0
1:      cmp     x11, x22
        b.hs    3f
        ldrb    w13, [x20, x11]
        cmp     w13, w10
        b.ne    2f
        add     x12, x12, #1
        b       21f
2:      ldrb    w14, [x26, x13]
        tbz     w14, #CB_SP, Lml_nothr
21:     add     x11, x11, #1
        b       1b
3:      cmp     x12, #3
        b.lo    Lml_nothr
        mov     x10, x21
        mov     x21, x22
        EMIT    x10, x21, SYN_PREPROC
        b       Lml_save
Lml_nothr:
        ldrb    w10, [x20, x21]
        cmp     w10, #'_'
        b.eq    Lml_inline
Lml_bullet:                                     // - * + followed by a blank
        add     x11, x21, #1
        cmp     x11, x22
        b.eq    1f
        ldrb    w12, [x20, x11]
        ldrb    w13, [x26, x12]
        tbz     w13, #CB_SP, Lml_inline
1:      mov     x10, x21
        mov     x21, x11
        EMIT    x10, x21, SYN_PREPROC
        b       Lml_inline
Lml_ordered:                                    // 12. or 12)
        mov     x11, x21
1:      add     x11, x11, #1
        cmp     x11, x22
        b.hs    Lml_inline
        ldrb    w12, [x20, x11]
        sub     w13, w12, #'0'
        cmp     w13, #9
        b.ls    1b
        cmp     w12, #'.'
        b.eq    2f
        cmp     w12, #')'
        b.ne    Lml_inline
2:      add     x11, x11, #1
        cmp     x11, x22
        b.eq    3f
        ldrb    w12, [x20, x11]
        ldrb    w13, [x26, x12]
        tbz     w13, #CB_SP, Lml_inline
3:      mov     x10, x21
        mov     x21, x11
        EMIT    x10, x21, SYN_PREPROC
        // fall through

Lml_inline:
        cmp     x21, x22
        b.hs    Lml_save
        ldrb    w9, [x20, x21]
        cmp     w9, #'`'
        b.eq    Lml_code
        cmp     w9, #'['
        b.eq    Lml_link
        cmp     w9, #'!'
        b.eq    Lml_img
        cmp     w9, #'<'
        b.eq    Lml_lt
        cmp     w9, #'\\'
        b.eq    Lml_esc
Lml_adv:
        add     x21, x21, #1
        b       Lml_inline
Lml_esc:
        add     x21, x21, #1
        cmp     x21, x22
        b.hs    Lml_save
        ldrb    w9, [x20, x21]
        cmp     w9, #0x80
        b.hs    Lml_inline
        add     x21, x21, #1
        b       Lml_inline

Lml_code:                                       // `code` with a matching backtick run
        mov     x11, x21
1:      add     x11, x11, #1
        cmp     x11, x22
        b.hs    2f
        ldrb    w12, [x20, x11]
        cmp     w12, #'`'
        b.eq    1b
2:      sub     x13, x11, x21                   // opening run length
        mov     x14, x11
3:      cmp     x14, x22
        b.hs    6f
        ldrb    w12, [x20, x14]
        cmp     w12, #'`'
        b.eq    4f
        add     x14, x14, #1
        b       3b
4:      mov     x15, x14
5:      add     x15, x15, #1
        cmp     x15, x22
        b.hs    51f
        ldrb    w12, [x20, x15]
        cmp     w12, #'`'
        b.eq    5b
51:     sub     x12, x15, x14
        cmp     x12, x13
        b.eq    7f
        mov     x14, x15
        b       3b
6:      mov     x21, x11                        // no match: literal backticks
        b       Lml_inline
7:      mov     x10, x21
        mov     x21, x15
        EMIT    x10, x21, SYN_STRING
        b       Lml_inline

Lml_img:                                        // ![alt](src)
        add     x11, x21, #1
        cmp     x11, x22
        b.hs    Lml_adv
        ldrb    w12, [x20, x11]
        cmp     w12, #'['
        b.ne    Lml_adv
        str     x21, [sp, #0]
        b       Lml_link2
Lml_link:                                       // [text](url) or [text][ref]
        str     x21, [sp, #0]
        mov     x11, x21
Lml_link2:                                      // x11 = '['
        tbnz    x19, #0, Lml_adv
        mov     x0, x20
        add     x1, x11, #1
        mov     x2, x22
        CSTR    x3, "]"
        bl      _syn_find_str
        tbz     x0, #63, 1f
        orr     x19, x19, #1
        b       Lml_adv
1:      cmp     x0, x22
        b.hs    Lml_adv
        ldrb    w12, [x20, x0]
        cmp     w12, #'('
        b.eq    2f
        cmp     w12, #'['
        b.ne    Lml_adv
        add     x1, x0, #1
        mov     x0, x20
        mov     x2, x22
        CSTR    x3, "]"
        bl      _syn_find_str
        tbnz    x0, #63, Lml_adv
        b       3f
2:      tbnz    x19, #1, Lml_adv
        add     x1, x0, #1
        mov     x0, x20
        mov     x2, x22
        CSTR    x3, ")"
        bl      _syn_find_str
        tbz     x0, #63, 3f
        orr     x19, x19, #2
        b       Lml_adv
3:      ldr     x10, [sp, #0]
        mov     x21, x0
        EMIT    x10, x21, SYN_LINK
        b       Lml_inline

Lml_lt:                                         // <!-- comment --> or <https://...>
        mov     x0, x20
        mov     x1, x21
        mov     x2, x22
        CSTR    x3, "<!--"
        bl      _syn_match_at
        cbz     x0, 1f
        mov     x1, x0
        mov     x0, x20
        mov     x2, x22
        CSTR    x3, "-->"
        bl      _syn_find_str
        mov     x10, x21
        tbnz    x0, #63, 2f
        mov     x21, x0
        EMIT    x10, x21, SYN_COMMENT
        b       Lml_inline
2:      mov     x27, #1
        mov     x21, x22
        EMIT    x10, x21, SYN_COMMENT
        b       Lml_save
1:      mov     x0, x20
        add     x1, x21, #1
        mov     x2, x22
        CSTR    x3, "http://"
        bl      _syn_match_at
        cbnz    x0, 3f
        mov     x0, x20
        add     x1, x21, #1
        mov     x2, x22
        CSTR    x3, "https://"
        bl      _syn_match_at
        cbnz    x0, 3f
        mov     x0, x20
        add     x1, x21, #1
        mov     x2, x22
        CSTR    x3, "mailto:"
        bl      _syn_match_at
        cbz     x0, Lml_adv
3:      mov     x1, x0
        mov     x0, x20
        mov     x2, x22
        CSTR    x3, ">"
        bl      _syn_find_str
        tbnz    x0, #63, Lml_adv
        mov     x10, x21
        mov     x21, x0
        EMIT    x10, x21, SYN_LINK
        b       Lml_inline

Lml_save:
        and     x27, x27, #0xff
        orr     x8, x27, x28, lsl #8
        str     x8, [x23]
        LEAVE

// ====================================================================
// Language lookup

// u64 syn_map_find(table, ptr, len) -> language id (case-insensitive), 0 if none
// Table entries: u8 len, u8 id, name bytes (lowercase) ... terminated by 0.
        .p2align 2
_syn_map_find:
1:      ldrb    w3, [x0]
        cbz     w3, 9f
        ldrb    w4, [x0, #1]
        add     x5, x0, #2
        cmp     x3, x2
        b.ne    3f
        mov     x6, #0
2:      ldrb    w7, [x1, x6]
        sub     w8, w7, #'A'
        cmp     w8, #25
        b.hi    21f
        orr     w7, w7, #0x20
21:     ldrb    w8, [x5, x6]
        cmp     w7, w8
        b.ne    3f
        add     x6, x6, #1
        cmp     x6, x2
        b.lo    2b
        mov     x0, x4
        ret
3:      add     x0, x5, x3
        b       1b
9:      mov     x0, #0
        ret

// const void *syn_lang_for_path(const u8 *path, u64 len)
        .globl  _syn_lang_for_path
        .p2align 2
_syn_lang_for_path:
        ENTER
        mov     x19, x0
        mov     x20, x1
        mov     x21, x20                        // basename start
1:      cbz     x21, 2f
        sub     x9, x21, #1
        ldrb    w10, [x19, x9]
        cmp     w10, #'/'
        b.eq    2f
        mov     x21, x9
        b       1b
2:      add     x22, x19, x21                   // base
        sub     x23, x20, x21                   // base length
        cbz     x23, Llp_none
        ADDR    x0, l_map_base
        mov     x1, x22
        mov     x2, x23
        bl      _syn_map_find
        cbnz    x0, Llp_found
        cmp     x23, #11                        // Dockerfile.<variant>
        b.ls    3f
        ADDR    x0, l_map_prefix
        mov     x1, x22
        mov     x2, #11
        bl      _syn_map_find
        cbnz    x0, Llp_found
3:      mov     x24, x23                        // extension after the last '.'
4:      cbz     x24, Llp_none
        sub     x9, x24, #1
        ldrb    w10, [x22, x9]
        cmp     w10, #'.'
        b.eq    5f
        mov     x24, x9
        b       4b
5:      cmp     x24, #1                         // ".hidden" has no extension
        b.ls    Llp_none
        sub     x2, x23, x24
        cbz     x2, Llp_none
        ADDR    x0, l_map_ext
        add     x1, x22, x24
        bl      _syn_map_find
        cbz     x0, Llp_none
Llp_found:
        ADDR    x9, l_langs
        ldr     x0, [x9, x0, lsl #3]
        LEAVE
Llp_none:
        mov     x0, #0
        LEAVE

// const void *syn_lang_for_name(const u8 *name, u64 len)
        .globl  _syn_lang_for_name
        .p2align 2
_syn_lang_for_name:
        stp     x29, x30, [sp, #-16]!
        mov     x29, sp
        mov     x2, x1
        mov     x1, x0
        ADDR    x0, l_map_name
        bl      _syn_map_find
        cbz     x0, 1f
        ADDR    x9, l_langs
        ldr     x0, [x9, x0, lsl #3]
1:      ldp     x29, x30, [sp], #16
        ret

// ====================================================================
// Data

.macro KW w                                     // length-prefixed keyword
        .byte   L_ke\@ - L_ks\@
L_ks\@: .ascii  "\w"
L_ke\@:
.endm
.macro KWS words:vararg                         // KWS a, b, c
        .irp    w, \words
        KW      \w
        .endr
.endm
.macro MAP name, id                             // name -> language id
        .byte   L_me\@ - L_ms\@
        .byte   \id
L_ms\@: .ascii  "\name"
L_me\@:
.endm

.equ LG_C, 1
.equ LG_JS, 2
.equ LG_JAVA, 3
.equ LG_KOTLIN, 4
.equ LG_CS, 5
.equ LG_SWIFT, 6
.equ LG_GO, 7
.equ LG_RUST, 8
.equ LG_PY, 9
.equ LG_RUBY, 10
.equ LG_PHP, 11
.equ LG_SH, 12
.equ LG_MAKE, 13
.equ LG_DOCKER, 14
.equ LG_YAML, 15
.equ LG_TOML, 16
.equ LG_INI, 17
.equ LG_JSON, 18
.equ LG_CSS, 19
.equ LG_SCSS, 20
.equ LG_HTML, 21
.equ LG_SQL, 22
.equ LG_ASM, 23
.equ LG_MD, 24
.equ LG_CONF, 25

        .section __TEXT,__cstring,cstring_literals
l_s_slash2:     .asciz "//"
l_s_hash:       .asciz "#"
l_s_dash2:      .asciz "--"
l_s_semi:       .asciz ";"
l_s_cbo:        .asciz "/*"
l_s_cbc:        .asciz "*/"

        .section __DATA,__const
        .p2align 3
l_langs:
        .quad   0, l_lang_c, l_lang_js, l_lang_java, l_lang_kotlin, l_lang_cs
        .quad   l_lang_swift, l_lang_go, l_lang_rust, l_lang_py, l_lang_ruby
        .quad   l_lang_php, l_lang_sh, l_lang_make, l_lang_docker, l_lang_yaml
        .quad   l_lang_toml, l_lang_ini, l_lang_json, l_lang_css, l_lang_scss
        .quad   l_lang_html, l_lang_sql, l_lang_asm, l_lang_md, l_lang_conf

//      kind, flags, keywords, line comment 1, line comment 2, block open, block close
l_lang_c:
        .quad 0, F_DQ|F_SQ|F_ESC|F_CAPTYPE|F_FUNC|F_CPP|F_AT, l_kw_c, l_s_slash2, 0, l_s_cbo, l_s_cbc
l_lang_js:
        .quad 0, F_DQ|F_SQ|F_BTML|F_ESC|F_CAPTYPE|F_FUNC|F_DOLLARID|F_AT, l_kw_js, l_s_slash2, 0, l_s_cbo, l_s_cbc
l_lang_java:
        .quad 0, F_DQ|F_SQ|F_TDQ|F_ESC|F_CAPTYPE|F_FUNC|F_AT, l_kw_java, l_s_slash2, 0, l_s_cbo, l_s_cbc
l_lang_kotlin:
        .quad 0, F_DQ|F_SQ|F_TDQ|F_BT|F_ESC|F_CAPTYPE|F_FUNC|F_AT, l_kw_kotlin, l_s_slash2, 0, l_s_cbo, l_s_cbc
l_lang_cs:
        .quad 0, F_DQ|F_SQ|F_TDQ|F_ESC|F_CAPTYPE|F_FUNC|F_CPP, l_kw_cs, l_s_slash2, 0, l_s_cbo, l_s_cbc
l_lang_swift:
        .quad 0, F_DQ|F_TDQ|F_ESC|F_CAPTYPE|F_FUNC|F_AT|F_CPP, l_kw_swift, l_s_slash2, 0, l_s_cbo, l_s_cbc
l_lang_go:
        .quad 0, F_DQ|F_SQ|F_BTML|F_BTNOESC|F_ESC|F_CAPTYPE|F_FUNC, l_kw_go, l_s_slash2, 0, l_s_cbo, l_s_cbc
l_lang_rust:
        .quad 0, F_DQ|F_SQ|F_SQSHORT|F_ESC|F_CAPTYPE|F_FUNC|F_RATTR, l_kw_rust, l_s_slash2, 0, l_s_cbo, l_s_cbc
l_lang_py:
        .quad 0, F_DQ|F_SQ|F_TDQ|F_TSQ|F_ESC|F_CAPTYPE|F_FUNC|F_AT, l_kw_py, l_s_hash, 0, 0, 0
l_lang_ruby:
        .quad 0, F_DQ|F_SQ|F_BT|F_ESC|F_CAPTYPE|F_FUNC|F_AT, l_kw_ruby, l_s_hash, 0, 0, 0
l_lang_php:
        .quad 0, F_DQ|F_SQ|F_ESC|F_CAPTYPE|F_FUNC|F_DOLLARVAR|F_CASEI, l_kw_php, l_s_slash2, l_s_hash, l_s_cbo, l_s_cbc
l_lang_sh:
        .quad 0, F_DQ|F_SQ|F_SQNOESC|F_BT|F_ESC|F_FUNC|F_DOLLARVAR|F_HASHWORD, l_kw_sh, l_s_hash, 0, 0, 0
l_lang_make:
        .quad 0, F_DQ|F_SQ|F_DOLLARVAR|F_MAKE, l_kw_make, l_s_hash, 0, 0, 0
l_lang_docker:
        .quad 0, F_DQ|F_SQ|F_ESC|F_DOLLARVAR|F_DOCKER|F_HASHWORD, l_kw_docker, l_s_hash, 0, 0, 0
l_lang_yaml:
        .quad 0, F_DQ|F_SQ|F_SQNOESC|F_ESC|F_KEYSTR|F_YAML|F_CASEI|F_HASHWORD, l_kw_yaml, l_s_hash, 0, 0, 0
l_lang_toml:
        .quad 0, F_DQ|F_SQ|F_SQNOESC|F_TDQ|F_TSQ|F_ESC|F_INI, l_kw_toml, l_s_hash, 0, 0, 0
l_lang_ini:
        .quad 0, F_DQ|F_ESC|F_INI|F_CASEI, l_kw_ini, l_s_semi, l_s_hash, 0, 0
l_lang_json:
        .quad 0, F_DQ|F_ESC|F_KEYSTR, l_kw_json, l_s_slash2, 0, l_s_cbo, l_s_cbc
l_lang_css:
        .quad 0, F_DQ|F_SQ|F_ESC|F_CSS|F_AT|F_FUNC, l_kw_css, 0, 0, l_s_cbo, l_s_cbc
l_lang_scss:
        .quad 0, F_DQ|F_SQ|F_ESC|F_CSS|F_AT|F_FUNC, l_kw_css, l_s_slash2, 0, l_s_cbo, l_s_cbc
l_lang_html:
        .quad 1, 0, 0, 0, 0, 0, 0
l_lang_sql:
        .quad 0, F_DQ|F_SQ|F_SQNOESC|F_BT|F_CASEI|F_FUNC, l_kw_sql, l_s_dash2, 0, l_s_cbo, l_s_cbc
l_lang_asm:
        .quad 0, F_DQ|F_SQ|F_ESC|F_ASM|F_CPP|F_AT, 0, l_s_slash2, l_s_semi, l_s_cbo, l_s_cbc
l_lang_md:
        .quad 2, 0, 0, 0, 0, 0, 0
l_lang_conf:
        .quad 0, F_HASHWORD, 0, l_s_hash, 0, 0, 0

        .section __TEXT,__const

// ---- character classes, generated by the assembler
l_ctype:
        .set    q_ch, 0
        .rept   256
        .set    q_dg, (((q_ch >= 48) && (q_ch <= 57)) & 1)
        .set    q_up, (((q_ch >= 65) && (q_ch <= 90)) & 1)
        .set    q_lo, (((q_ch >= 97) && (q_ch <= 122)) & 1)
        .set    q_al, (q_up | q_lo)
        .set    q_us, ((q_ch == 95) & 1)
        .set    q_hi, ((q_ch >= 128) & 1)
        .set    q_ld, ((q_ch >= 192) & 1)
        .set    q_hx, (q_dg | ((((q_ch >= 97) && (q_ch <= 102)) || ((q_ch >= 65) && (q_ch <= 70))) & 1))
        .set    q_bl, (((q_ch == 32) || (q_ch == 9)) & 1)
        .set    q_dt, ((q_ch == 46) & 1)
        .byte   (q_dg) | (q_al << 1) | ((q_al | q_us | q_ld) << 2) | ((q_al | q_dg | q_us | q_hi) << 3) | (q_hx << 4) | (q_bl << 5) | (q_up << 6) | ((q_al | q_dg | q_us | q_dt) << 7)
        .set    q_ch, q_ch + 1
        .endr

// ---- keyword tables
l_kw_c:
        KWS auto, break, case, char, const, continue, default, do, double, else, enum, extern
        KWS float, for, goto, if, inline, int, long, register, restrict, return, short, signed
        KWS sizeof, static, struct, switch, typedef, union, unsigned, void, volatile, while
        KWS _Bool, _Complex, _Atomic, _Noreturn, _Static_assert, _Thread_local, _Generic, _Alignas
        KWS bool, true, false, NULL, nullptr, alignas, alignof, and, asm, catch, class, constexpr
        KWS consteval, constinit, const_cast, decltype, delete, dynamic_cast, explicit, export
        KWS friend, mutable, namespace, new, noexcept, not, operator, or, private, protected
        KWS public, reinterpret_cast, static_assert, static_cast, template, this, thread_local
        KWS throw, try, typeid, typename, using, virtual, co_await, co_return, co_yield, concept
        KWS requires, override, final, int8_t, int16_t, int32_t, int64_t, uint8_t, uint16_t
        KWS uint32_t, uint64_t, size_t, ssize_t, uintptr_t, intptr_t, ptrdiff_t, wchar_t
        KWS char8_t, char16_t, char32_t, self, super, nil, Nil, YES, NO, id, instancetype
        KWS SEL, IMP, BOOL, Class, nonatomic, atomic, strong, weak, assign, copy, readonly
        KWS readwrite, nullable, nonnull, __block, __weak, __strong, __attribute__, __inline
        .byte 0
l_kw_js:
        KWS break, case, catch, class, const, continue, debugger, default, delete, do, else
        KWS export, extends, finally, for, function, if, import, in, instanceof, let, new
        KWS return, super, switch, this, throw, try, typeof, var, void, while, with, yield
        KWS async, await, of, static, get, set, null, undefined, true, false, NaN, Infinity
        KWS interface, type, enum, implements, private, public, protected, readonly, abstract
        KWS declare, namespace, module, as, from, any, number, string, boolean, bigint, symbol
        KWS never, unknown, object, keyof, infer, is, asserts, satisfies, override, accessor
        .byte 0
l_kw_java:
        KWS abstract, assert, boolean, break, byte, case, catch, char, class, const, continue
        KWS default, do, double, else, enum, extends, final, finally, float, for, goto, if
        KWS implements, import, instanceof, int, interface, long, native, new, package, private
        KWS protected, public, return, short, static, strictfp, super, switch, synchronized
        KWS this, throw, throws, transient, try, void, volatile, while, true, false, null, var
        KWS record, yield, sealed, permits, def, trait, val, lazy, match, implicit, object
        .byte 0
l_kw_kotlin:
        KWS as, break, class, continue, do, else, false, for, fun, if, in, interface, is, null
        KWS object, package, return, super, this, throw, true, try, typealias, typeof, val
        KWS var, when, while, by, catch, constructor, delegate, dynamic, field, file, finally
        KWS get, import, init, param, property, receiver, set, setparam, where, actual
        KWS abstract, annotation, companion, const, crossinline, data, enum, expect, external
        KWS final, infix, inline, inner, internal, lateinit, noinline, open, operator, out
        KWS override, private, protected, public, reified, sealed, suspend, tailrec, vararg, it
        .byte 0
l_kw_cs:
        KWS abstract, as, base, bool, break, byte, case, catch, char, checked, class, const
        KWS continue, decimal, default, delegate, do, double, else, enum, event, explicit
        KWS extern, false, finally, fixed, float, for, foreach, goto, if, implicit, in, int
        KWS interface, internal, is, lock, long, namespace, new, null, object, operator, out
        KWS override, params, private, protected, public, readonly, ref, return, sbyte, sealed
        KWS short, sizeof, stackalloc, static, string, struct, switch, this, throw, true, try
        KWS typeof, uint, ulong, unchecked, unsafe, ushort, using, virtual, void, volatile
        KWS while, add, and, alias, ascending, async, await, by, descending, dynamic, equals
        KWS from, get, global, group, init, into, join, let, managed, nameof, not, notnull, on
        KWS or, orderby, partial, record, remove, required, select, set, unmanaged, value, var
        KWS when, where, with, yield
        .byte 0
l_kw_swift:
        KWS associatedtype, class, deinit, enum, extension, fileprivate, func, import, init
        KWS inout, internal, let, open, operator, private, precedencegroup, protocol, public
        KWS rethrows, static, struct, subscript, typealias, var, break, case, catch, continue
        KWS default, defer, do, else, fallthrough, for, guard, if, in, repeat, return, throw
        KWS switch, where, while, as, false, is, nil, self, Self, super, throws, true, try
        KWS async, await, actor, some, any, weak, unowned, lazy, mutating, nonmutating
        KWS override, final, convenience, required, optional, dynamic, indirect, get, set
        KWS willSet, didSet, consuming, borrowing, macro
        .byte 0
l_kw_go:
        KWS break, case, chan, const, continue, default, defer, else, fallthrough, for, func
        KWS go, goto, if, import, interface, map, package, range, return, select, struct
        KWS switch, type, var, true, false, nil, iota, any, bool, byte, complex64, complex128
        KWS error, float32, float64, int, int8, int16, int32, int64, rune, string, uint, uint8
        KWS uint16, uint32, uint64, uintptr
        .byte 0
l_kw_rust:
        KWS as, async, await, break, const, continue, crate, dyn, else, enum, extern, false
        KWS fn, for, if, impl, in, let, loop, match, mod, move, mut, pub, ref, return, self
        KWS Self, static, struct, super, trait, true, type, unsafe, use, where, while, yield
        KWS union, macro_rules, i8, i16, i32, i64, i128, isize, u8, u16, u32, u64, u128
        KWS usize, f32, f64, bool, char, str
        .byte 0
l_kw_py:
        KWS False, None, True, and, as, assert, async, await, break, class, continue, def, del
        KWS elif, else, except, finally, for, from, global, if, import, in, is, lambda
        KWS nonlocal, not, or, pass, raise, return, try, while, with, yield, match, case, self
        KWS cls
        .byte 0
l_kw_ruby:
        KWS BEGIN, END, alias, and, begin, break, case, class, def, defined, do, else, elsif
        KWS end, ensure, false, for, if, in, module, next, nil, not, or, redo, rescue, retry
        KWS return, self, super, then, true, undef, unless, until, when, while, yield
        KWS require, require_relative, include, extend, attr_accessor, attr_reader
        KWS attr_writer, private, protected, public, lambda, proc, raise, loop
        .byte 0
l_kw_php:
        KWS abstract, and, array, as, break, callable, case, catch, class, clone, const
        KWS continue, declare, default, do, echo, else, elseif, empty, enddeclare, endfor
        KWS endforeach, endif, endswitch, endwhile, enum, extends, final, finally, fn, for
        KWS foreach, function, global, goto, if, implements, include, include_once
        KWS instanceof, insteadof, interface, isset, list, match, namespace, new, or, print
        KWS private, protected, public, readonly, require, require_once, return, static
        KWS switch, throw, trait, try, unset, use, var, while, xor, yield, true, false, null
        KWS self, parent, php
        .byte 0
l_kw_sh:
        KWS if, then, else, elif, fi, case, esac, for, select, while, until, do, done, in
        KWS function, time, coproc, return, local, export, readonly, declare, typeset, unset
        KWS shift, source, alias, unalias, exit, break, continue, eval, exec, trap, set
        KWS echo, printf, read, test, cd, pwd, true, false, let, shopt, getopts, wait, kill
        .byte 0
l_kw_make:
        KWS ifeq, ifneq, ifdef, ifndef, else, endif, include, sinclude, define, endef
        KWS export, unexport, override, vpath, private
        .byte 0
l_kw_docker:
        KWS from, run, cmd, label, maintainer, expose, env, add, copy, entrypoint, volume
        KWS user, workdir, arg, onbuild, stopsignal, healthcheck, shell
        .byte 0
l_kw_yaml:
        KWS true, false, yes, no, on, off, null
        .byte 0
l_kw_toml:
        KWS true, false, inf, nan
        .byte 0
l_kw_ini:
        KWS true, false, yes, no, on, off, null
        .byte 0
l_kw_json:
        KWS true, false, null
        .byte 0
l_kw_css:
        KWS important, inherit, initial, unset, revert, auto, none
        .byte 0
l_kw_sql:
        KWS select, from, where, insert, into, values, update, set, delete, create, table
        KWS drop, alter, add, column, index, primary, key, foreign, references, constraint
        KWS not, null, and, or, join, left, right, inner, outer, full, cross, on, using
        KWS group, by, order, having, limit, offset, as, distinct, union, all, exists, in, is
        KWS like, ilike, between, case, when, then, else, end, begin, commit, rollback
        KWS transaction, default, unique, view, trigger, procedure, function, returns, return
        KWS declare, if, while, for, loop, asc, desc, with, recursive, grant, revoke
        KWS database, schema, replace, truncate, cascade, check, true, false, int, integer
        KWS bigint, smallint, varchar, char, text, boolean, date, time, timestamp, decimal
        KWS numeric, float, real, serial
        .byte 0
l_regs:                                         // named registers (ARM64 aliases, x86-64)
        KWS sp, fp, lr, xzr, wzr, pc, ip0, ip1
        KWS rax, rbx, rcx, rdx, rsi, rdi, rbp, rsp, rip, eax, ebx, ecx, edx, esi, edi, ebp
        KWS esp, eip, ax, bx, cx, dx, al, bl, cl, dl, ah, bh, ch, dh, r8, r9, r10, r11, r12
        KWS r13, r14, r15, r8d, r9d, r10d, r11d, r12d, r13d, r14d, r15d
        .byte 0

// ---- file names -> language
l_map_base:
        MAP "makefile", LG_MAKE
        MAP "gnumakefile", LG_MAKE
        MAP "dockerfile", LG_DOCKER
        MAP "containerfile", LG_DOCKER
        MAP "gemfile", LG_RUBY
        MAP "rakefile", LG_RUBY
        MAP "podfile", LG_RUBY
        MAP "vagrantfile", LG_RUBY
        MAP "brewfile", LG_RUBY
        MAP "fastfile", LG_RUBY
        MAP ".bashrc", LG_SH
        MAP ".bash_profile", LG_SH
        MAP ".zshrc", LG_SH
        MAP ".zprofile", LG_SH
        MAP ".zshenv", LG_SH
        MAP ".profile", LG_SH
        MAP ".envrc", LG_SH
        MAP "cmakelists.txt", LG_SH
        MAP ".gitignore", LG_CONF
        MAP ".dockerignore", LG_CONF
        MAP ".npmignore", LG_CONF
        MAP ".gitattributes", LG_CONF
        MAP ".prettierignore", LG_CONF
        MAP ".eslintignore", LG_CONF
        MAP ".gitconfig", LG_INI
        MAP ".gitmodules", LG_INI
        MAP ".editorconfig", LG_INI
        MAP ".npmrc", LG_INI
        MAP ".env", LG_INI
        MAP ".env.example", LG_INI
        MAP ".env.sample", LG_INI
        MAP ".env.local", LG_INI
        MAP ".env.development", LG_INI
        MAP ".env.production", LG_INI
        MAP ".env.test", LG_INI
        MAP ".babelrc", LG_JSON
        MAP ".eslintrc", LG_JSON
        MAP ".prettierrc", LG_JSON
        MAP "jenkinsfile", LG_JAVA
        .byte 0
l_map_prefix:
        MAP "dockerfile.", LG_DOCKER
        .byte 0
l_map_ext:
        MAP "c", LG_C
        MAP "h", LG_C
        MAP "cc", LG_C
        MAP "cpp", LG_C
        MAP "cxx", LG_C
        MAP "c++", LG_C
        MAP "hpp", LG_C
        MAP "hh", LG_C
        MAP "hxx", LG_C
        MAP "ipp", LG_C
        MAP "inl", LG_C
        MAP "m", LG_C
        MAP "mm", LG_C
        MAP "js", LG_JS
        MAP "jsx", LG_JS
        MAP "mjs", LG_JS
        MAP "cjs", LG_JS
        MAP "ts", LG_JS
        MAP "tsx", LG_JS
        MAP "mts", LG_JS
        MAP "cts", LG_JS
        MAP "java", LG_JAVA
        MAP "groovy", LG_JAVA
        MAP "gradle", LG_JAVA
        MAP "scala", LG_JAVA
        MAP "kt", LG_KOTLIN
        MAP "kts", LG_KOTLIN
        MAP "cs", LG_CS
        MAP "swift", LG_SWIFT
        MAP "go", LG_GO
        MAP "rs", LG_RUST
        MAP "py", LG_PY
        MAP "pyw", LG_PY
        MAP "pyi", LG_PY
        MAP "rb", LG_RUBY
        MAP "rake", LG_RUBY
        MAP "gemspec", LG_RUBY
        MAP "php", LG_PHP
        MAP "sh", LG_SH
        MAP "bash", LG_SH
        MAP "zsh", LG_SH
        MAP "ksh", LG_SH
        MAP "fish", LG_SH
        MAP "command", LG_SH
        MAP "cmake", LG_SH
        MAP "mk", LG_MAKE
        MAP "mak", LG_MAKE
        MAP "dockerfile", LG_DOCKER
        MAP "yml", LG_YAML
        MAP "yaml", LG_YAML
        MAP "toml", LG_TOML
        MAP "ini", LG_INI
        MAP "cfg", LG_INI
        MAP "conf", LG_INI
        MAP "properties", LG_INI
        MAP "env", LG_INI
        MAP "json", LG_JSON
        MAP "jsonc", LG_JSON
        MAP "json5", LG_JSON
        MAP "geojson", LG_JSON
        MAP "webmanifest", LG_JSON
        MAP "css", LG_CSS
        MAP "scss", LG_SCSS
        MAP "sass", LG_SCSS
        MAP "less", LG_SCSS
        MAP "html", LG_HTML
        MAP "htm", LG_HTML
        MAP "xhtml", LG_HTML
        MAP "xml", LG_HTML
        MAP "svg", LG_HTML
        MAP "plist", LG_HTML
        MAP "xib", LG_HTML
        MAP "storyboard", LG_HTML
        MAP "vue", LG_HTML
        MAP "svelte", LG_HTML
        MAP "xsl", LG_HTML
        MAP "csproj", LG_HTML
        MAP "sql", LG_SQL
        MAP "s", LG_ASM
        MAP "asm", LG_ASM
        MAP "inc", LG_ASM
        MAP "md", LG_MD
        MAP "markdown", LG_MD
        MAP "mdown", LG_MD
        MAP "mkd", LG_MD
        .byte 0

// ---- Markdown code-fence info strings -> language
l_map_name:
        MAP "c", LG_C
        MAP "h", LG_C
        MAP "cpp", LG_C
        MAP "c++", LG_C
        MAP "cxx", LG_C
        MAP "cc", LG_C
        MAP "hpp", LG_C
        MAP "objc", LG_C
        MAP "objective-c", LG_C
        MAP "objectivec", LG_C
        MAP "objc++", LG_C
        MAP "js", LG_JS
        MAP "javascript", LG_JS
        MAP "jsx", LG_JS
        MAP "mjs", LG_JS
        MAP "cjs", LG_JS
        MAP "node", LG_JS
        MAP "ts", LG_JS
        MAP "typescript", LG_JS
        MAP "tsx", LG_JS
        MAP "java", LG_JAVA
        MAP "groovy", LG_JAVA
        MAP "scala", LG_JAVA
        MAP "kotlin", LG_KOTLIN
        MAP "kt", LG_KOTLIN
        MAP "csharp", LG_CS
        MAP "cs", LG_CS
        MAP "c#", LG_CS
        MAP "swift", LG_SWIFT
        MAP "go", LG_GO
        MAP "golang", LG_GO
        MAP "rust", LG_RUST
        MAP "rs", LG_RUST
        MAP "python", LG_PY
        MAP "py", LG_PY
        MAP "python3", LG_PY
        MAP "ruby", LG_RUBY
        MAP "rb", LG_RUBY
        MAP "php", LG_PHP
        MAP "sh", LG_SH
        MAP "bash", LG_SH
        MAP "zsh", LG_SH
        MAP "shell", LG_SH
        MAP "console", LG_SH
        MAP "shellsession", LG_SH
        MAP "fish", LG_SH
        MAP "cmake", LG_SH
        MAP "makefile", LG_MAKE
        MAP "make", LG_MAKE
        MAP "mk", LG_MAKE
        MAP "dockerfile", LG_DOCKER
        MAP "docker", LG_DOCKER
        MAP "yaml", LG_YAML
        MAP "yml", LG_YAML
        MAP "toml", LG_TOML
        MAP "ini", LG_INI
        MAP "cfg", LG_INI
        MAP "conf", LG_INI
        MAP "properties", LG_INI
        MAP "dosini", LG_INI
        MAP "env", LG_INI
        MAP "json", LG_JSON
        MAP "jsonc", LG_JSON
        MAP "json5", LG_JSON
        MAP "css", LG_CSS
        MAP "scss", LG_SCSS
        MAP "sass", LG_SCSS
        MAP "less", LG_SCSS
        MAP "html", LG_HTML
        MAP "htm", LG_HTML
        MAP "xml", LG_HTML
        MAP "svg", LG_HTML
        MAP "xhtml", LG_HTML
        MAP "vue", LG_HTML
        MAP "plist", LG_HTML
        MAP "sql", LG_SQL
        MAP "mysql", LG_SQL
        MAP "postgresql", LG_SQL
        MAP "psql", LG_SQL
        MAP "sqlite", LG_SQL
        MAP "plsql", LG_SQL
        MAP "asm", LG_ASM
        MAP "s", LG_ASM
        MAP "arm64", LG_ASM
        MAP "aarch64", LG_ASM
        MAP "armasm", LG_ASM
        MAP "nasm", LG_ASM
        MAP "x86asm", LG_ASM
        MAP "gas", LG_ASM
        MAP "assembly", LG_ASM
        MAP "md", LG_MD
        MAP "markdown", LG_MD
        MAP "gitignore", LG_CONF
        .byte 0

        .subsections_via_symbols
