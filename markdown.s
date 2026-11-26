// markdown.s — Markdown → HTML for Plumb's preview pane (ARM64 assembly).
//
//   void md_to_html(const u8 *src, u64 len, buf *out, u64 dark);
//
// Appends a complete HTML document (GitHub-like stylesheet, light or dark
// palette) to `out`. Images are never emitted as <img> — only a placeholder —
// so rendering never touches the network or the disk.
//
// Structure: a line-by-line block parser (containers: blockquotes, lists;
// leaves: paragraphs, headings, fenced/indented code, tables, rules) that
// feeds an inline renderer (emphasis, code spans, links, entities and
// whitelisted raw HTML). All parser state lives in one struct on
// md_to_html's stack; every internal routine reaches it through x28, which
// nothing else in this file ever writes. No globals, so it is re-entrant.

        .include "macros.inc"

// ---- parser state, addressed as [x28, #ST_...] ----
.equ ST_OUT,      0             // buf *out
.equ ST_SRC,      8             // source base (span offsets are relative to it)
.equ ST_PARA,    16             // paragraph open
.equ ST_PLINES,  24             // lines in the open paragraph
.equ ST_BQ,      32             // open blockquote depth
.equ ST_NLIST,   40             // open list depth (0..MAXLIST)
.equ ST_LBLANK,  48             // blank line seen inside a list
.equ ST_FENCE,   56             // fenced code block open
.equ ST_FCH,     64             // fence character ('`' or '~')
.equ ST_FLEN,    72             // fence run length
.equ ST_FIND,    80             // fence indentation (columns)
.equ ST_FLANG,   88             // syntax language of the fence (or 0)
.equ ST_FSTATE,  96             // syntax tokenizer state for the fence
.equ ST_ICODE,  104             // indented code block open
.equ ST_IBLANK, 112             // blank lines pending inside indented code
.equ ST_TABLE,  120             // table open
.equ ST_TCOLS,  128             // table column count
.equ ST_COMMENT,136             // inside a multi-line <!-- comment -->
.equ ST_FBASE,  144             // list content column when the fence opened
.equ ST_PBUF,   152             // buf: text of the open paragraph (24 bytes)
.equ ST_SPANS,  176             // buf: syntax spans scratch (24 bytes)
.equ ST_ALIGN,  200             // u8[64]: column alignment 0 none 1 left 2 center 3 right
.equ ST_LISTS,  264             // MAXLIST entries of 32 bytes (below)
.equ ST_CLINES, 520             // lines emitted in the open code block
.equ ST_CTABLE, 528             // open code block is wrapped in a shaded table cell
.equ ST_BUDGET, 536             // look-ahead steps left (caps pathological input)
.equ ST_HTMLB,  544             // inside a raw HTML block (until a blank line)
.equ ST_SIZE,   560             // multiple of 16

.equ LI_TYPE,     0             // 1 = <ul>, 2 = <ol>
.equ LI_MCOL,     8             // column of the marker
.equ LI_CCOL,    16             // column where item content starts
.equ LI_BLK,     24             // blocks emitted inside the current <li>

.equ MAXLIST,     8
.equ MAXCOLS,    64
.equ MAXDEPTH,    8             // inline nesting cap (emphasis/links)
.equ SCANMAX,  8192             // max look-ahead when searching for a closer

// ---- output helpers (clobber x0-x18) ----
.macro OUTS text                // out += "text"
        ldr     x0, [x28, #ST_OUT]
        CSTR    x1, "\text"
        bl      _buf_puts
.endm

.macro OUTC ch                  // out += ch
        ldr     x0, [x28, #ST_OUT]
        mov     w1, #\ch
        bl      _buf_putc
.endm

.macro OUTH from, to            // out += html_escape(from..to)  (use x19-x27)
        ldr     x0, [x28, #ST_OUT]
        mov     x1, \from
        sub     x2, \to, \from
        bl      _buf_put_html
.endm

.macro OUTR from, to            // out += raw bytes from..to     (use x19-x27)
        ldr     x0, [x28, #ST_OUT]
        mov     x1, \from
        sub     x2, \to, \from
        bl      _buf_put
.endm

// Spend one look-ahead step; when the document's budget is used up the
// construct being searched for is treated as literal text. Keeps inputs like
// 5 MB of "[[[[" or "*a *a *a" linear instead of quadratic. (clobbers x16)
.macro STEP fail
        ldr     x16, [x28, #ST_BUDGET]
        subs    x16, x16, #1
        b.lo    \fail
        str     x16, [x28, #ST_BUDGET]
.endm

        .text

// ====================================================================
// void md_to_html(const u8 *src, u64 len, buf *out, u64 dark)
        .globl  _md_to_html
        .p2align 2
_md_to_html:
        ENTER   ST_SIZE
        mov     x28, sp
        mov     x19, x0                         // src
        mov     x20, x1                         // len
        mov     x21, x2                         // out
        mov     x22, x3                         // dark
        mov     x0, x28
        mov     w1, #0
        mov     x2, #ST_SIZE
        bl      _memset
        str     x21, [x28, #ST_OUT]
        str     x19, [x28, #ST_SRC]
        lsl     x0, x20, #4                     // budget = 8M + 16 * len
        mov     x1, #0x800000
        add     x0, x0, x1
        str     x0, [x28, #ST_BUDGET]

        mov     x0, x21
        ADDR    x1, l_css_head
        bl      _buf_puts
        mov     x0, x21
        ADDR    x1, l_css_light
        cbz     x22, 1f
        ADDR    x1, l_css_dark
1:      bl      _buf_puts
        mov     x0, x21
        ADDR    x1, l_css_tail
        bl      _buf_puts

        add     x23, x19, x20                   // end of source
        mov     x24, x19                        // current line start
Lmd_line:
        cmp     x24, x23
        b.hs    Lmd_eof
        mov     x0, x24
        mov     w1, #10
        sub     x2, x23, x24
        bl      _memchr
        cbnz    x0, 1f
        mov     x0, x23
1:      mov     x25, x0                         // line end ('\n' or end of source)
        add     x26, x0, #1                     // next line start
        cmp     x25, x24                        // drop a trailing '\r' (CRLF)
        b.ls    2f
        ldrb    w1, [x25, #-1]
        cmp     w1, #13
        b.ne    2f
        sub     x25, x25, #1
2:      mov     x0, x24
        mov     x1, x25
        bl      _md_line
        mov     x24, x26
        b       Lmd_line
Lmd_eof:
        ldr     x0, [x28, #ST_FENCE]            // unterminated fence: close it
        cbz     x0, 3f
        bl      _md_code_close
        str     xzr, [x28, #ST_FENCE]
3:      bl      _md_close_lists
        mov     x0, #0
        bl      _md_set_bq
        OUTS    "</body></html>\n"
        add     x0, x28, #ST_PBUF
        bl      _buf_free
        add     x0, x28, #ST_SPANS
        bl      _buf_free
        LEAVE

// ====================================================================
// md_line(p, e): one source line (without '\n' / '\r').
        .p2align 2
_md_line:
        ENTER
        mov     x19, x0
        mov     x20, x1
        ldr     x0, [x28, #ST_COMMENT]          // inside <!-- ... --> ?
        cbz     x0, Lml_go
        mov     x0, x19
        mov     x1, x20
        bl      _md_comment_end
        cbz     x0, Lml_ret                     // still inside: drop the line
        str     xzr, [x28, #ST_COMMENT]
        mov     x19, x0
        mov     x1, x20
        bl      _md_skip_ws
        cmp     x0, x20
        b.eq    Lml_ret                         // nothing after "-->"
Lml_go:
        mov     x0, x19
        mov     x1, x20
        bl      _md_bq_strip                    // x0 = content, x1 = '>' depth
        mov     x21, x0
        mov     x22, x1
        ldr     x0, [x28, #ST_FENCE]
        cbz     x0, 1f
        mov     x0, x21                         // inside fenced code
        mov     x1, x20
        bl      _md_fence_line
        b       Lml_ret
1:      mov     x0, x21
        mov     x1, x20
        bl      _md_skip_ws
        cmp     x0, x20
        cset    x23, eq                         // x23 = blank line
        ldr     x24, [x28, #ST_BQ]
        cmp     x22, x24
        b.hs    3f
        cbnz    x23, 2f                         // fewer '>' than open quotes:
        ldr     x0, [x28, #ST_PARA]             //   lazy paragraph continuation?
        cbz     x0, 2f
        mov     x0, x21
        mov     x1, x20
        bl      _md_is_block_start
        cbnz    x0, 2f
        mov     x0, x21
        mov     x1, x20
        bl      _md_para_add
        b       Lml_ret
2:      bl      _md_close_lists
        mov     x0, x22
        bl      _md_set_bq
        b       4f
3:      b.eq    4f
        bl      _md_close_lists                 // deeper quote opens
        mov     x0, x22
        bl      _md_set_bq
4:      mov     x0, x21
        mov     x1, x20
        bl      _md_content
Lml_ret:
        LEAVE

// md_bq_strip(p, e) -> x0 = p after '>' markers, x1 = marker count
        .p2align 2
_md_bq_strip:
        mov     x2, #0
Lbq_next:
        cmp     x2, #MAXLIST
        b.hs    Lbq_done
        mov     x3, x0
        mov     x4, #0
1:      cmp     x3, x1
        b.hs    Lbq_done
        ldrb    w5, [x3]
        cmp     w5, #' '
        b.ne    2f
        add     x4, x4, #1
        cmp     x4, #3
        b.hi    Lbq_done                        // 4 spaces: code, not a quote
        add     x3, x3, #1
        b       1b
2:      cmp     w5, #'>'
        b.ne    Lbq_done
        add     x3, x3, #1
        add     x2, x2, #1
        cmp     x3, x1
        b.hs    3f
        ldrb    w5, [x3]
        cmp     w5, #' '
        b.eq    21f
        cmp     w5, #9
        b.ne    3f
21:     add     x3, x3, #1                      // one optional space after '>'
3:      mov     x0, x3
        b       Lbq_next
Lbq_done:
        mov     x1, x2
        ret

// md_set_bq(depth): open / close <blockquote> elements to reach depth
        .p2align 2
_md_set_bq:
        ENTER
        mov     x19, x0
1:      ldr     x20, [x28, #ST_BQ]
        cmp     x20, x19
        b.eq    9f
        b.hi    2f
        OUTS    "<table class='bq'><tr><td class='bq'>\n"
        add     x20, x20, #1
        str     x20, [x28, #ST_BQ]
        b       1b
2:      bl      _md_close_leaf
        OUTS    "</td></tr></table>\n"
        sub     x20, x20, #1
        str     x20, [x28, #ST_BQ]
        b       1b
9:      LEAVE

// ====================================================================
// small leaf helpers (no calls, scratch registers only)

// md_skip_ws(p, e) -> first byte that is not ' ' or '\t' (or e)
        .p2align 2
_md_skip_ws:
1:      cmp     x0, x1
        b.hs    2f
        ldrb    w2, [x0]
        cmp     w2, #' '
        b.eq    3f
        cmp     w2, #9
        b.ne    2f
3:      add     x0, x0, #1
        b       1b
2:      ret

// md_indent(p, e) -> x0 = first non-blank, x1 = its column (tab stops of 4)
        .p2align 2
_md_indent:
        mov     x2, #0
1:      cmp     x0, x1
        b.hs    2f
        ldrb    w3, [x0]
        cmp     w3, #' '
        b.ne    3f
        add     x2, x2, #1
        add     x0, x0, #1
        b       1b
3:      cmp     w3, #9
        b.ne    2f
        add     x2, x2, #4
        and     x2, x2, #~3
        add     x0, x0, #1
        b       1b
2:      mov     x1, x2
        ret

// md_strip_cols(p, e, n) -> p advanced over up to n columns of blanks
        .p2align 2
_md_strip_cols:
        mov     x3, #0
1:      cmp     x3, x2
        b.hs    2f
        cmp     x0, x1
        b.hs    2f
        ldrb    w4, [x0]
        cmp     w4, #' '
        b.ne    3f
        add     x3, x3, #1
        add     x0, x0, #1
        b       1b
3:      cmp     w4, #9
        b.ne    2f
        add     x3, x3, #4
        and     x3, x3, #~3
        add     x0, x0, #1
        b       1b
2:      ret

// md_top() -> x0 = &lists[nlist-1]   (only valid when nlist > 0)
        .p2align 2
_md_top:
        ldr     x0, [x28, #ST_NLIST]
        sub     x0, x0, #1
        lsl     x0, x0, #5
        add     x0, x0, #ST_LISTS
        add     x0, x28, x0
        ret

// md_count_block(): note that a block was emitted inside the current <li>
        .p2align 2
_md_count_block:
        ldr     x0, [x28, #ST_NLIST]
        cbz     x0, 1f
        sub     x0, x0, #1
        lsl     x0, x0, #5
        add     x0, x0, #ST_LISTS
        add     x0, x28, x0
        ldr     x1, [x0, #LI_BLK]
        add     x1, x1, #1
        str     x1, [x0, #LI_BLK]
1:      ret

// md_comment_end(p, e) -> pointer just after "-->", or 0
        .p2align 2
_md_comment_end:
        sub     x1, x1, #2
1:      cmp     x0, x1
        b.hs    2f
        STEP    2f
        ldrb    w2, [x0]
        cmp     w2, #'-'
        b.ne    3f
        ldrb    w2, [x0, #1]
        cmp     w2, #'-'
        b.ne    3f
        ldrb    w2, [x0, #2]
        cmp     w2, #'>'
        b.ne    3f
        add     x0, x0, #3
        ret
3:      add     x0, x0, #1
        b       1b
2:      mov     x0, #0
        ret

// ====================================================================
// md_content(p, e): a line with blockquote markers already removed.
// Handles blank lines and list structure, then hands leaves to md_leaf.
        .p2align 2
_md_content:
        ENTER
        mov     x19, x0
        mov     x20, x1
        bl      _md_indent
        mov     x21, x0                         // q = first non-blank
        mov     x22, x1                         // its column
        cmp     x21, x20
        b.ne    Lmc_text
        // ---- blank line
        ldr     x0, [x28, #ST_ICODE]
        cbz     x0, 1f
        ldr     x0, [x28, #ST_IBLANK]           // maybe more indented code follows
        add     x0, x0, #1
        str     x0, [x28, #ST_IBLANK]
        b       2f
1:      bl      _md_close_leaf
2:      ldr     x0, [x28, #ST_NLIST]
        cbz     x0, Lmc_ret
        mov     x0, #1
        str     x0, [x28, #ST_LBLANK]
        b       Lmc_ret
Lmc_text:
        mov     x0, x21
        mov     x1, x20
        bl      _md_is_hr
        mov     x23, x0                         // x23 = thematic break
        cbnz    x23, Lmc_nomark
        ldr     x0, [x28, #ST_NLIST]
        cbnz    x0, 1f
        cmp     x22, #4                         // outside lists 4+ columns = code
        b.hs    Lmc_nomark
1:      mov     x0, x21
        mov     x1, x20
        bl      _md_list_marker
        cbz     x0, Lmc_nomark
        mov     x3, x21
        mov     x4, x22
        mov     x5, x20
        mov     x6, x19
        bl      _md_list_item
        b       Lmc_ret
Lmc_nomark:
        ldr     x0, [x28, #ST_NLIST]
        cbz     x0, Lmc_leaf
        bl      _md_top
        mov     x24, x0
        ldr     x1, [x24, #LI_CCOL]
        cmp     x22, x1
        b.lo    Lmc_out
        str     xzr, [x28, #ST_LBLANK]          // continuation of the current item
        mov     x0, x19
        mov     x1, x20
        ldr     x2, [x24, #LI_CCOL]
        bl      _md_strip_cols
        mov     x1, x20
        bl      _md_leaf
        b       Lmc_ret
Lmc_out:
        ldr     x0, [x28, #ST_LBLANK]           // less indented than the item
        cbnz    x0, 3f
        ldr     x0, [x28, #ST_PARA]
        cbz     x0, 3f
        cbnz    x23, 3f
        mov     x0, x21
        mov     x1, x20
        bl      _md_is_block_start
        cbnz    x0, 3f
        mov     x0, x21                         // lazy continuation line
        mov     x1, x20
        bl      _md_para_add
        b       Lmc_ret
3:      bl      _md_close_lists
Lmc_leaf:
        mov     x0, x19
        mov     x1, x20
        bl      _md_leaf
Lmc_ret:
        LEAVE

// md_list_marker(q, e) -> x0 = 0 none / 1 bullet / 2 ordered,
//                         x1 = marker length, x2 = start number
        .p2align 2
_md_list_marker:
        cmp     x0, x1
        b.hs    Llm_no
        ldrb    w3, [x0]
        cmp     w3, #'-'
        b.eq    Llm_bullet
        cmp     w3, #'*'
        b.eq    Llm_bullet
        cmp     w3, #'+'
        b.eq    Llm_bullet
        mov     x4, x0                          // ordered: 1-9 digits
        mov     x2, #0
        mov     x6, #10
1:      cmp     x4, x1
        b.hs    Llm_no
        ldrb    w3, [x4]
        sub     w5, w3, #'0'
        cmp     w5, #9
        b.hi    2f
        madd    x2, x2, x6, x5
        add     x4, x4, #1
        sub     x7, x4, x0
        cmp     x7, #9
        b.hi    Llm_no
        b       1b
2:      cmp     x4, x0
        b.eq    Llm_no
        cmp     w3, #'.'
        b.eq    3f
        cmp     w3, #')'
        b.ne    Llm_no
3:      add     x4, x4, #1
        cmp     x4, x1
        b.hs    4f
        ldrb    w3, [x4]
        cmp     w3, #' '
        b.eq    4f
        cmp     w3, #9
        b.ne    Llm_no
4:      sub     x1, x4, x0
        mov     x0, #2
        ret
Llm_bullet:
        add     x4, x0, #1
        cmp     x4, x1
        b.hs    5f
        ldrb    w3, [x4]
        cmp     w3, #' '
        b.eq    5f
        cmp     w3, #9
        b.ne    Llm_no
5:      mov     x0, #1
        mov     x1, #1
        mov     x2, #1
        ret
Llm_no: mov     x0, #0
        ret

// md_list_item(type, mlen, start, q, ind, e, p)
        .p2align 2
_md_list_item:
        ENTER
        mov     x19, x0                         // type 1/2
        mov     x20, x1                         // marker length
        mov     x21, x2                         // start number
        mov     x22, x3                         // q (marker)
        mov     x23, x4                         // marker column
        mov     x24, x5                         // e
        mov     x27, x6                         // raw line p
        add     x25, x22, x20                   // just after the marker
        mov     x0, x25
        mov     x1, x24
        bl      _md_skip_ws
        mov     x26, x0                         // content start
        // A paragraph outside lists can only be interrupted by a non-empty
        // item that is a bullet or starts at 1.
        ldr     x0, [x28, #ST_NLIST]
        cbnz    x0, 1f
        ldr     x0, [x28, #ST_PARA]
        cbz     x0, 1f
        cmp     x26, x24
        b.eq    Lli_notitem
        cmp     x19, #2
        b.ne    1f
        cmp     x21, #1
        b.eq    1f
Lli_notitem:
        mov     x0, x27
        mov     x1, x24
        bl      _md_leaf
        b       Lli_ret
1:      bl      _md_close_leaf
        // content column = marker col + marker len + spaces (1..4)
        sub     x0, x26, x25                    // blanks after the marker
        cmp     x26, x24
        b.eq    2f                              // empty item
        cmp     x0, #4
        b.ls    3f
2:      mov     x0, #1                          // empty or code-indented: 1 space
        add     x26, x25, #1
        cmp     x26, x24
        csel    x26, x26, x24, ls
3:      add     x25, x23, x20
        add     x25, x25, x0                    // x25 = content column
Lli_level:
        ldr     x0, [x28, #ST_NLIST]
        cbz     x0, Lli_open
        bl      _md_top
        ldr     x1, [x0, #LI_CCOL]
        cmp     x23, x1
        b.hs    Lli_nested
        ldr     x1, [x0, #LI_MCOL]
        cmp     x23, x1
        b.lo    Lli_pop
        ldr     x1, [x0, #LI_TYPE]
        cmp     x1, x19
        b.ne    Lli_pop
Lli_sibling:
        OUTS    "</li>\n"
        bl      _md_top
        str     x25, [x0, #LI_CCOL]
        b       Lli_li
Lli_pop:
        bl      _md_pop_list
        b       Lli_level
Lli_nested:
        ldr     x0, [x28, #ST_NLIST]
        cmp     x0, #MAXLIST
        b.hs    Lli_sibling                     // too deep: keep as sibling
Lli_open:
        ldr     x0, [x28, #ST_NLIST]
        add     x0, x0, #1
        str     x0, [x28, #ST_NLIST]
        bl      _md_top
        str     x19, [x0, #LI_TYPE]
        str     x23, [x0, #LI_MCOL]
        str     x25, [x0, #LI_CCOL]
        cmp     x19, #2
        b.eq    4f
        OUTS    "<ul>\n"
        b       Lli_li
4:      cmp     x21, #1
        b.ne    5f
        OUTS    "<ol>\n"
        b       Lli_li
5:      OUTS    "<ol start=\""
        ldr     x0, [x28, #ST_OUT]
        mov     x1, x21
        bl      _buf_put_dec
        OUTS    "\">\n"
Lli_li:
        bl      _md_top
        str     xzr, [x0, #LI_BLK]
        str     xzr, [x28, #ST_LBLANK]
        OUTS    "<li>"
        // task list item: "[ ] " / "[x] "
        sub     x0, x24, x26
        cmp     x0, #3
        b.lo    7f
        ldrb    w1, [x26]
        cmp     w1, #'['
        b.ne    7f
        ldrb    w1, [x26, #2]
        cmp     w1, #']'
        b.ne    7f
        cmp     x0, #3
        b.eq    6f
        ldrb    w2, [x26, #3]
        cmp     w2, #' '
        b.eq    6f
        cmp     w2, #9
        b.ne    7f
6:      ldrb    w1, [x26, #1]
        cmp     w1, #' '
        b.eq    61f
        orr     w1, w1, #0x20
        cmp     w1, #'x'
        b.ne    7f
        CSTR    x0, "☑"                         // the box starts the item's paragraph
        b       62f
61:     CSTR    x0, "☐"
62:     add     x1, x0, #3                      // both are 3 UTF-8 bytes
        bl      _md_para_add
        add     x26, x26, #3
        mov     x0, x26
        mov     x1, x24
        bl      _md_skip_ws
        mov     x26, x0
7:      cmp     x26, x24
        b.hs    Lli_ret
        mov     x0, x26
        mov     x1, x24
        bl      _md_leaf
Lli_ret:
        LEAVE

// md_pop_list(): close the innermost list
        .p2align 2
_md_pop_list:
        ENTER
        bl      _md_close_leaf
        bl      _md_top
        ldr     x19, [x0, #LI_TYPE]
        OUTS    "</li>\n"
        cmp     x19, #2
        b.eq    1f
        OUTS    "</ul>\n"
        b       2f
1:      OUTS    "</ol>\n"
2:      ldr     x0, [x28, #ST_NLIST]
        sub     x0, x0, #1
        str     x0, [x28, #ST_NLIST]
        bl      _md_count_block                 // the list is a block of its parent item
        LEAVE

// md_close_lists(): close the open leaf and every open list
        .p2align 2
_md_close_lists:
        ENTER
        bl      _md_close_leaf
1:      ldr     x0, [x28, #ST_NLIST]
        cbz     x0, 2f
        bl      _md_pop_list
        b       1b
2:      str     xzr, [x28, #ST_LBLANK]
        LEAVE

// md_close_leaf(): finish an open paragraph, indented code block or table
        .p2align 2
_md_close_leaf:
        ENTER
        str     xzr, [x28, #ST_HTMLB]
        ldr     x0, [x28, #ST_PARA]
        cbz     x0, 3f
        str     xzr, [x28, #ST_PARA]
        mov     x19, #1                         // always <p> (li p has no margin)
        cbz     x19, 2f
        OUTS    "<p>"
2:      ldr     x20, [x28, #ST_PBUF]
        ldr     x21, [x28, #ST_PBUF + 8]
        add     x21, x20, x21
21:     cmp     x21, x20                        // drop trailing hard-break marks
        b.ls    22f
        ldrb    w0, [x21, #-1]
        cmp     w0, #1
        b.ne    22f
        sub     x21, x21, #1
        b       21b
22:     mov     x0, x20
        mov     x1, x21
        mov     x2, #0
        bl      _md_inline
        cbz     x19, 23f
        OUTS    "</p>"
23:     OUTC    10
        str     xzr, [x28, #ST_PBUF + 8]
        bl      _md_count_block
3:      ldr     x0, [x28, #ST_ICODE]
        cbz     x0, 4f
        str     xzr, [x28, #ST_ICODE]
        str     xzr, [x28, #ST_IBLANK]
        bl      _md_code_close
        bl      _md_count_block
4:      ldr     x0, [x28, #ST_TABLE]
        cbz     x0, 5f
        str     xzr, [x28, #ST_TABLE]
        OUTS    "</tbody></table>\n"
        bl      _md_count_block
5:      LEAVE

// md_para_add(p, e): append a line to the open paragraph (opening one)
        .p2align 2
_md_para_add:
        ENTER
        mov     x20, x1
        bl      _md_skip_ws
        mov     x19, x0
        ldr     x0, [x28, #ST_PARA]
        cbz     x0, 1f
        add     x0, x28, #ST_PBUF
        mov     w1, #10
        bl      _buf_putc
        b       2f
1:      mov     x0, #1
        str     x0, [x28, #ST_PARA]
        str     xzr, [x28, #ST_PLINES]
        str     xzr, [x28, #ST_PBUF + 8]
2:      ldr     x0, [x28, #ST_PLINES]
        add     x0, x0, #1
        str     x0, [x28, #ST_PLINES]
        mov     x21, x20                        // trim trailing blanks
        mov     x22, #0
3:      cmp     x21, x19
        b.ls    4f
        ldrb    w0, [x21, #-1]
        cmp     w0, #' '
        b.eq    31f
        cmp     w0, #9
        b.ne    4f
31:     sub     x21, x21, #1
        add     x22, x22, #1
        b       3b
4:      cmp     x22, #2
        cset    x23, hs                         // 2+ trailing spaces = hard break
        mov     x24, x21                        // trailing backslash (odd run)?
        mov     x25, #0
5:      cmp     x24, x19
        b.ls    6f
        ldrb    w0, [x24, #-1]
        cmp     w0, #'\\'
        b.ne    6f
        sub     x24, x24, #1
        add     x25, x25, #1
        b       5b
6:      tbz     x25, #0, 7f
        sub     x21, x21, #1
        mov     x23, #1
7:      add     x0, x28, #ST_PBUF
        mov     x1, x19
        sub     x2, x21, x19
        bl      _buf_put
        cbz     x23, 8f
        add     x0, x28, #ST_PBUF
        mov     w1, #1                          // \x01 = hard break mark
        bl      _buf_putc
8:      LEAVE

// ====================================================================
// md_leaf(p, e): leaf blocks inside the current container.
        .p2align 2
_md_leaf:
        ENTER
        mov     x19, x0
        mov     x20, x1
Llf_top:
        mov     x0, x19
        mov     x1, x20
        bl      _md_indent
        mov     x21, x0                         // q
        mov     x22, x1                         // indent column
        cmp     x21, x20
        b.eq    Llf_ret
        ldr     x0, [x28, #ST_HTMLB]            // inside a raw HTML block?
        cbnz    x0, Llf_html
        ldr     x0, [x28, #ST_PARA]
        cbz     x0, Llf_nopara
        cmp     x22, #4                         // indented lines continue it
        b.hs    Llf_paraadd
        mov     x0, x21
        mov     x1, x20
        bl      _md_setext
        cbz     x0, 1f
        bl      _md_para_heading
        b       Llf_ret
1:      ldr     x0, [x28, #ST_PLINES]
        cmp     x0, #1
        b.ne    2f
        mov     x0, x21
        mov     x1, x20
        bl      _md_table_start
        cbnz    x0, Llf_ret
2:      mov     x0, x21
        mov     x1, x20
        bl      _md_is_block_start
        cbz     x0, Llf_paraadd
        bl      _md_close_leaf
        b       Llf_nopara
Llf_paraadd:
        mov     x0, x21
        mov     x1, x20
        bl      _md_para_add
        b       Llf_ret
Llf_nopara:
        ldr     x0, [x28, #ST_TABLE]
        cbz     x0, 3f
        mov     x0, x21
        mov     w1, #'|'
        sub     x2, x20, x21
        bl      _memchr
        cbz     x0, 31f
        mov     x0, x21
        mov     x1, x20
        mov     x2, #0
        bl      _md_table_row
        b       Llf_ret
31:     bl      _md_close_leaf
3:      cmp     x22, #4
        b.lo    4f
        ldr     x0, [x28, #ST_NLIST]
        cbnz    x0, Llf_paraadd                 // no indented code inside lists
        mov     x0, x19
        mov     x1, x20
        bl      _md_icode_line
        b       Llf_ret
4:      ldr     x0, [x28, #ST_ICODE]
        cbz     x0, 5f
        bl      _md_close_leaf
5:      mov     x0, x21
        mov     x1, x20
        mov     x2, x22
        bl      _md_fence_open
        cbnz    x0, Llf_ret
        mov     x0, x21
        mov     x1, x20
        bl      _md_atx
        cbnz    x0, Llf_ret
        mov     x0, x21
        mov     x1, x20
        bl      _md_is_hr
        cbz     x0, 6f
        OUTS    "<table class='hr'><tr><td class='hr'></td></tr></table>\n"
        bl      _md_count_block
        b       Llf_ret
6:      sub     x0, x20, x21                    // "<!--" starts a comment
        cmp     x0, #4
        b.lo    7f
        ldr     w0, [x21]
        movz    w1, #0x213C                     // "<!--" little-endian
        movk    w1, #0x2D2D, lsl #16
        cmp     w0, w1
        b.ne    7f
        add     x0, x21, #4
        mov     x1, x20
        bl      _md_comment_end
        cbnz    x0, 61f
        mov     x0, #1
        str     x0, [x28, #ST_COMMENT]
        b       Llf_ret
61:     mov     x19, x0                         // continue after "-->"
        b       Llf_top
7:      mov     x0, x21
        mov     x1, x20
        bl      _md_is_html_block
        cbz     x0, Llf_paraadd
        mov     x0, #1                          // raw HTML block starts
        str     x0, [x28, #ST_HTMLB]
Llf_html:
        mov     x0, x21                         // raw HTML line
        mov     x1, x20
        mov     x2, #0
        bl      _md_inline
        OUTC    10
        bl      _md_count_block
Llf_ret:
        LEAVE

// md_setext(q, e) -> 1 for "===", 2 for "---", else 0
        .p2align 2
_md_setext:
        cmp     x0, x1
        b.hs    9f
        ldrb    w2, [x0]
        mov     x3, #1
        cmp     w2, #'='
        b.eq    1f
        mov     x3, #2
        cmp     w2, #'-'
        b.ne    9f
1:      cmp     x0, x1
        b.hs    3f
        ldrb    w4, [x0]
        cmp     w4, w2
        b.ne    2f
        add     x0, x0, #1
        b       1b
2:      cmp     w4, #' '                        // only trailing blanks allowed
        b.eq    21f
        cmp     w4, #9
        b.ne    9f
21:     add     x0, x0, #1
        cmp     x0, x1
        b.hs    3f
        ldrb    w4, [x0]
        b       2b
3:      mov     x0, x3
        ret
9:      mov     x0, #0
        ret

// md_para_heading(level): turn the open paragraph into <h1>/<h2>
        .p2align 2
_md_para_heading:
        ENTER
        mov     x19, x0
        str     xzr, [x28, #ST_PARA]
        OUTS    "<h"
        ldr     x0, [x28, #ST_OUT]
        add     w1, w19, #'0'
        bl      _buf_putc
        OUTC    '>'
        ldr     x20, [x28, #ST_PBUF]
        ldr     x21, [x28, #ST_PBUF + 8]
        add     x21, x20, x21
1:      cmp     x21, x20
        b.ls    2f
        ldrb    w0, [x21, #-1]
        cmp     w0, #1
        b.ne    2f
        sub     x21, x21, #1
        b       1b
2:      mov     x0, x20
        mov     x1, x21
        mov     x2, #0
        bl      _md_inline
        OUTS    "</h"
        ldr     x0, [x28, #ST_OUT]
        add     w1, w19, #'0'
        bl      _buf_putc
        OUTS    ">\n"
        str     xzr, [x28, #ST_PBUF + 8]
        bl      _md_count_block
        LEAVE

// md_atx(q, e) -> 1 if the line was an ATX heading (and was emitted)
        .p2align 2
_md_atx:
        ENTER
        mov     x19, x0
        mov     x20, x1
        mov     x21, #0
1:      add     x0, x19, x21                    // count the '#' run
        cmp     x0, x20
        b.hs    2f
        ldrb    w1, [x0]
        cmp     w1, #'#'
        b.ne    2f
        add     x21, x21, #1
        b       1b
2:      cbz     x21, Latx_no
        cmp     x21, #6
        b.hi    Latx_no
        add     x22, x19, x21
        cmp     x22, x20
        b.hs    3f
        ldrb    w1, [x22]
        cmp     w1, #' '
        b.eq    3f
        cmp     w1, #9
        b.ne    Latx_no
3:      mov     x0, x22
        mov     x1, x20
        bl      _md_skip_ws
        mov     x22, x0                         // content start
        mov     x0, x22
        mov     x1, x20
        bl      _md_rtrim
        mov     x23, x0                         // content end
        mov     x24, x23                        // strip a closing "###"
4:      cmp     x24, x22
        b.ls    5f
        ldrb    w1, [x24, #-1]
        cmp     w1, #'#'
        b.ne    5f
        sub     x24, x24, #1
        b       4b
5:      cmp     x24, x22
        b.ne    51f
        mov     x23, x22                        // only hashes
        b       6f
51:     cmp     x24, x23
        b.eq    6f
        ldrb    w1, [x24, #-1]
        cmp     w1, #' '
        b.eq    52f
        cmp     w1, #9
        b.ne    6f
52:     mov     x0, x22
        mov     x1, x24
        bl      _md_rtrim
        mov     x23, x0
6:      bl      _md_close_leaf
        OUTS    "<h"
        ldr     x0, [x28, #ST_OUT]
        add     w1, w21, #'0'
        bl      _buf_putc
        OUTC    '>'
        mov     x0, x22
        mov     x1, x23
        mov     x2, #0
        bl      _md_inline
        OUTS    "</h"
        ldr     x0, [x28, #ST_OUT]
        add     w1, w21, #'0'
        bl      _buf_putc
        OUTS    ">\n"
        bl      _md_count_block
        mov     x0, #1
        LEAVE
Latx_no:
        mov     x0, #0
        LEAVE

// md_rtrim(p, e) -> e without trailing blanks
        .p2align 2
_md_rtrim:
1:      cmp     x1, x0
        b.ls    2f
        ldrb    w2, [x1, #-1]
        cmp     w2, #' '
        b.eq    3f
        cmp     w2, #9
        b.ne    2f
3:      sub     x1, x1, #1
        b       1b
2:      mov     x0, x1
        ret

// md_is_hr(q, e) -> 1 for a thematic break (3+ of - * _ with blanks)
        .p2align 2
_md_is_hr:
        cmp     x0, x1
        b.hs    9f
        ldrb    w2, [x0]
        cmp     w2, #'-'
        b.eq    1f
        cmp     w2, #'*'
        b.eq    1f
        cmp     w2, #'_'
        b.ne    9f
1:      mov     x3, #0
2:      cmp     x0, x1
        b.hs    4f
        ldrb    w4, [x0], #1
        cmp     w4, w2
        b.ne    3f
        add     x3, x3, #1
        b       2b
3:      cmp     w4, #' '
        b.eq    2b
        cmp     w4, #9
        b.eq    2b
        b       9f
4:      cmp     x3, #3
        cset    x0, hs
        ret
9:      mov     x0, #0
        ret

// md_is_block_start(p, e) -> 1 if the line would start a new block
// (heading, fence, rule, quote or list item) and so ends a paragraph.
        .p2align 2
_md_is_block_start:
        ENTER
        mov     x20, x1
        bl      _md_indent
        mov     x19, x0
        cmp     x1, #4
        b.hs    Lbs_no
        cmp     x19, x20
        b.hs    Lbs_no
        ldrb    w21, [x19]
        cmp     w21, #'>'
        b.eq    Lbs_yes
        cmp     w21, #'#'
        b.ne    2f
        mov     x0, x19                         // 1-6 '#' then blank / end
1:      add     x0, x0, #1
        cmp     x0, x20
        b.hs    11f
        ldrb    w1, [x0]
        cmp     w1, #'#'
        b.eq    1b
        cmp     w1, #' '
        b.eq    11f
        cmp     w1, #9
        b.ne    Lbs_no
11:     sub     x0, x0, x19
        cmp     x0, #6
        b.ls    Lbs_yes
        b       Lbs_no
2:      cmp     w21, #'`'
        b.eq    21f
        cmp     w21, #'~'
        b.ne    3f
21:     sub     x0, x20, x19                    // fence: 3 of the same char
        cmp     x0, #3
        b.lo    3f
        ldrb    w1, [x19, #1]
        cmp     w1, w21
        b.ne    3f
        ldrb    w1, [x19, #2]
        cmp     w1, w21
        b.eq    Lbs_yes
3:      mov     x0, x19
        mov     x1, x20
        bl      _md_is_hr
        cbnz    x0, Lbs_yes
        mov     x0, x19
        mov     x1, x20
        bl      _md_list_marker
        cbnz    x0, Lbs_yes
Lbs_no: mov     x0, #0
        LEAVE
Lbs_yes:
        mov     x0, #1
        LEAVE

// ====================================================================
// code blocks

// md_fence_open(q, e, indent) -> 1 if q opens a ``` / ~~~ fence
        .p2align 2
_md_fence_open:
        ENTER
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        ldrb    w22, [x19]
        cmp     w22, #'`'
        b.eq    1f
        cmp     w22, #'~'
        b.ne    Lfo_no
1:      mov     x23, #0                         // run length
2:      add     x0, x19, x23
        cmp     x0, x20
        b.hs    3f
        ldrb    w1, [x0]
        cmp     w1, w22
        b.ne    3f
        add     x23, x23, #1
        b       2b
3:      cmp     x23, #3
        b.lo    Lfo_no
        add     x0, x19, x23
        mov     x1, x20
        bl      _md_skip_ws
        mov     x24, x0                         // info string
        cmp     w22, #'`'                       // ``` info may not contain '`'
        b.ne    4f
        cmp     x24, x20
        b.hs    4f
        mov     x0, x24
        mov     w1, #'`'
        sub     x2, x20, x24
        bl      _memchr
        cbnz    x0, Lfo_no
4:      mov     x25, x24                        // language word
5:      cmp     x25, x20
        b.hs    6f
        ldrb    w1, [x25]
        cmp     w1, #' '
        b.eq    6f
        cmp     w1, #9
        b.eq    6f
        cmp     w1, #'{'
        b.eq    6f
        cmp     w1, #','
        b.eq    6f
        add     x25, x25, #1
        b       5b
6:      bl      _md_close_leaf
        mov     x0, #1
        str     x0, [x28, #ST_FENCE]
        str     x22, [x28, #ST_FCH]
        str     x23, [x28, #ST_FLEN]
        str     x21, [x28, #ST_FIND]
        str     xzr, [x28, #ST_FSTATE]
        str     xzr, [x28, #ST_CLINES]
        str     xzr, [x28, #ST_FLANG]
        str     xzr, [x28, #ST_FBASE]
        ldr     x0, [x28, #ST_NLIST]
        cbz     x0, 7f
        bl      _md_top
        ldr     x0, [x0, #LI_CCOL]
        str     x0, [x28, #ST_FBASE]
7:      cmp     x25, x24
        b.ls    8f
        mov     x0, x24
        sub     x1, x25, x24
        bl      _syn_lang_for_name
        str     x0, [x28, #ST_FLANG]
8:      bl      _md_code_open
        mov     x0, #1
        LEAVE
Lfo_no: mov     x0, #0
        LEAVE

// md_fence_line(p, e): a line inside a fenced code block
        .p2align 2
_md_fence_line:
        ENTER
        mov     x20, x1
        ldr     x2, [x28, #ST_FBASE]
        bl      _md_strip_cols
        mov     x19, x0
        mov     x1, x20
        bl      _md_indent
        mov     x21, x0
        cmp     x1, #4
        b.hs    Lfl_code
        cmp     x21, x20
        b.hs    Lfl_code
        ldrb    w0, [x21]
        ldr     x1, [x28, #ST_FCH]
        cmp     w0, w1
        b.ne    Lfl_code
        mov     x22, x21                        // closing run must be long enough
1:      cmp     x22, x20
        b.hs    2f
        ldrb    w0, [x22]
        cmp     w0, w1
        b.ne    2f
        add     x22, x22, #1
        b       1b
2:      sub     x0, x22, x21
        ldr     x2, [x28, #ST_FLEN]
        cmp     x0, x2
        b.lo    Lfl_code
        mov     x0, x22
        mov     x1, x20
        bl      _md_skip_ws
        cmp     x0, x20
        b.ne    Lfl_code
        bl      _md_code_close
        str     xzr, [x28, #ST_FENCE]
        bl      _md_count_block
        LEAVE
Lfl_code:
        mov     x0, x19
        mov     x1, x20
        ldr     x2, [x28, #ST_FIND]
        bl      _md_strip_cols
        mov     x19, x0
        mov     x0, #1
        bl      _md_code_sep
        mov     x0, x19
        mov     x1, x20
        bl      _md_emit_code
        LEAVE

// md_code_open() / md_code_close(): start / end a code block. At top level
// it sits in a shaded, padded table cell (the importer ignores padding on
// <pre>); inside lists a table would disturb the numbering, so plain <pre>.
        .p2align 2
_md_code_open:
        ENTER
        str     xzr, [x28, #ST_CLINES]
        ldr     x0, [x28, #ST_NLIST]
        cmp     x0, #0
        cset    x19, eq
        str     x19, [x28, #ST_CTABLE]
        cbz     x19, 1f
        OUTS    "<table class='cb'><tr><td class='cb'>"
1:      OUTS    "<pre><code>"
        LEAVE

        .p2align 2
_md_code_close:
        ENTER
        OUTS    "</code></pre>"
        ldr     x0, [x28, #ST_CTABLE]
        cbz     x0, 1f
        OUTS    "</td></tr></table>"
1:      OUTC    10
        LEAVE

// md_code_sep(n): before a code line, emit n line separators if the block
// already has lines. Inside lists the importer would number every
// paragraph, so lines are joined with <br> there instead of '\n'.
        .p2align 2
_md_code_sep:
        ENTER
        mov     x19, x0
        ldr     x20, [x28, #ST_CLINES]
        add     x0, x20, #1
        str     x0, [x28, #ST_CLINES]
        cbz     x20, 9f
1:      cbz     x19, 9f
        ldr     x0, [x28, #ST_NLIST]
        cbz     x0, 2f
        OUTS    "<br>"
        b       3f
2:      OUTC    10
3:      sub     x19, x19, #1
        b       1b
9:      LEAVE

// md_emit_code(c, e): one code line, syntax-highlighted when the fence has
// a known language. Span offsets are relative to ST_SRC.
        .p2align 2
_md_emit_code:
        ENTER
        mov     x19, x0
        mov     x20, x1
        ldr     x21, [x28, #ST_FLANG]
        cbnz    x21, 1f
        OUTH    x19, x20
        LEAVE
1:      str     xzr, [x28, #ST_SPANS + 8]
        ldr     x22, [x28, #ST_SRC]
        mov     x0, x21
        mov     x1, x22
        sub     x2, x19, x22
        sub     x3, x20, x22
        add     x4, x28, #ST_FSTATE
        add     x5, x28, #ST_SPANS
        bl      _syn_line
        ldr     x23, [x28, #ST_SPANS]
        ldr     x24, [x28, #ST_SPANS + 8]
        add     x24, x23, x24
        mov     x25, x19                        // emitted up to here
2:      cmp     x23, x24
        b.hs    9f
        ldp     w0, w1, [x23]
        ldr     w21, [x23, #8]
        add     x23, x23, #16
        add     x26, x22, x0                    // span start
        add     x27, x22, x1                    // span end
        cmp     x26, x25                        // ignore malformed spans
        b.lo    2b
        cmp     x27, x20
        b.hi    2b
        cmp     x27, x26
        b.ls    2b
        cmp     w21, #1
        b.lo    2b
        cmp     w21, #SYN_LINK
        b.hi    2b
        OUTH    x25, x26
        OUTS    "<span class='s"
        ldr     x0, [x28, #ST_OUT]
        mov     x1, x21
        bl      _buf_put_dec
        OUTS    "'>"
        OUTH    x26, x27
        OUTS    "</span>"
        mov     x25, x27
        b       2b
9:      OUTH    x25, x20
        LEAVE

// md_icode_line(p, e): a line of an indented (4-space) code block
        .p2align 2
_md_icode_line:
        ENTER
        mov     x19, x0
        mov     x20, x1
        ldr     x0, [x28, #ST_ICODE]
        cbnz    x0, 1f
        mov     x0, #1
        str     x0, [x28, #ST_ICODE]
        bl      _md_code_open
1:      ldr     x0, [x28, #ST_IBLANK]           // pending blank lines + this one
        add     x0, x0, #1
        str     xzr, [x28, #ST_IBLANK]
        bl      _md_code_sep
        mov     x0, x19
        mov     x1, x20
        mov     x2, #4
        bl      _md_strip_cols
        mov     x19, x0
        OUTH    x19, x20
        LEAVE

// ====================================================================
// tables

// md_trim(p, e) -> x0, x1 without surrounding blanks
        .p2align 2
_md_trim:
1:      cmp     x0, x1
        b.hs    3f
        ldrb    w2, [x0]
        cmp     w2, #' '
        b.eq    2f
        cmp     w2, #9
        b.ne    3f
2:      add     x0, x0, #1
        b       1b
3:      cmp     x1, x0
        b.ls    5f
        ldrb    w2, [x1, #-1]
        cmp     w2, #' '
        b.eq    4f
        cmp     w2, #9
        b.ne    5f
4:      sub     x1, x1, #1
        b       3b
5:      ret

// md_table_prep(p, e) -> trimmed row without the outer pipes
        .p2align 2
_md_table_prep:
        stp     x29, x30, [sp, #-16]!
        mov     x29, sp
        bl      _md_trim
        cmp     x0, x1
        b.hs    2f
        ldrb    w2, [x0]
        cmp     w2, #'|'
        b.ne    1f
        add     x0, x0, #1
1:      cmp     x1, x0
        b.ls    2f
        ldrb    w2, [x1, #-1]
        cmp     w2, #'|'
        b.ne    2f
        sub     x3, x1, #2
        cmp     x3, x0
        b.lo    11f
        ldrb    w2, [x3]
        cmp     w2, #'\\'
        b.eq    2f
11:     sub     x1, x1, #1
2:      ldp     x29, x30, [sp], #16
        ret

// md_split_cell(p, e) -> end of the cell (next unescaped '|' or e)
        .p2align 2
_md_split_cell:
1:      cmp     x0, x1
        b.hs    3f
        ldrb    w2, [x0]
        cmp     w2, #'|'
        b.eq    3f
        cmp     w2, #'\\'
        b.ne    2f
        add     x0, x0, #1
        cmp     x0, x1
        b.hs    3f
2:      add     x0, x0, #1
        b       1b
3:      ret

// md_count_cells(p, e) -> number of cells in a row
        .p2align 2
_md_count_cells:
        stp     x29, x30, [sp, #-32]!
        mov     x29, sp
        stp     x19, x20, [sp, #16]
        bl      _md_table_prep
        mov     x20, x1
        mov     x19, #1
1:      mov     x1, x20
        bl      _md_split_cell
        cmp     x0, x20
        b.hs    2f
        add     x19, x19, #1
        add     x0, x0, #1
        b       1b
2:      mov     x0, x19
        ldp     x19, x20, [sp, #16]
        ldp     x29, x30, [sp], #32
        ret

// md_table_start(q, e) -> 1 if q is a delimiter row turning the one-line
// paragraph above it into a table header
        .p2align 2
_md_table_start:
        ENTER
        mov     x19, x0
        mov     x20, x1
        ldr     x21, [x28, #ST_PBUF]
        ldr     x22, [x28, #ST_PBUF + 8]
        add     x22, x21, x22
1:      cmp     x22, x21                        // drop hard-break marks
        b.ls    2f
        ldrb    w0, [x22, #-1]
        cmp     w0, #1
        b.ne    2f
        sub     x22, x22, #1
        b       1b
2:      mov     x0, x21                         // header must contain '|'
        mov     w1, #'|'
        sub     x2, x22, x21
        cbz     x2, Lts_no
        bl      _memchr
        cbz     x0, Lts_no
        mov     x0, x19
        mov     x1, x20
        bl      _md_table_prep
        mov     x23, x0
        mov     x24, x1
        cmp     x23, x24
        b.hs    Lts_no
        mov     x25, #0                         // columns
Lts_cell:
        mov     x0, x23
        mov     x1, x24
        bl      _md_split_cell
        mov     x26, x0
        mov     x0, x23
        mov     x1, x26
        bl      _md_trim
        cmp     x0, x1
        b.hs    Lts_no
        mov     x2, #0                          // bit0 = left ':', bit1 = right ':'
        ldrb    w3, [x0]
        cmp     w3, #':'
        b.ne    3f
        orr     x2, x2, #1
        add     x0, x0, #1
3:      cmp     x1, x0
        b.ls    Lts_no
        ldrb    w3, [x1, #-1]
        cmp     w3, #':'
        b.ne    4f
        orr     x2, x2, #2
        sub     x1, x1, #1
4:      cmp     x0, x1
        b.hs    Lts_no
5:      ldrb    w3, [x0], #1                    // the rest must be dashes
        cmp     w3, #'-'
        b.ne    Lts_no
        cmp     x0, x1
        b.lo    5b
        mov     x3, #0                          // alignment code
        cmp     x2, #3
        b.ne    6f
        mov     x3, #2
        b       8f
6:      cmp     x2, #2
        b.ne    7f
        mov     x3, #3
        b       8f
7:      cmp     x2, #1
        b.ne    8f
        mov     x3, #1
8:      cmp     x25, #MAXCOLS
        b.hs    9f
        add     x4, x28, #ST_ALIGN
        strb    w3, [x4, x25]
9:      add     x25, x25, #1
        cmp     x26, x24
        b.hs    Lts_rows
        add     x23, x26, #1
        b       Lts_cell
Lts_rows:
        mov     x0, x21
        mov     x1, x22
        bl      _md_count_cells
        cmp     x0, x25
        b.ne    Lts_no
        str     xzr, [x28, #ST_PARA]
        cmp     x25, #MAXCOLS
        mov     x0, #MAXCOLS
        csel    x25, x25, x0, ls
        str     x25, [x28, #ST_TCOLS]
        mov     x0, #1
        str     x0, [x28, #ST_TABLE]
        OUTS    "<table>\n<thead>\n"
        mov     x0, x21
        mov     x1, x22
        mov     x2, #1
        bl      _md_table_row
        OUTS    "</thead>\n<tbody>\n"
        str     xzr, [x28, #ST_PBUF + 8]
        mov     x0, #1
        LEAVE
Lts_no: mov     x0, #0
        LEAVE

// md_table_row(p, e, header): one <tr> with exactly TCOLS cells
        .p2align 2
_md_table_row:
        ENTER
        mov     x21, x2
        bl      _md_table_prep
        mov     x19, x0
        mov     x20, x1
        OUTS    "<tr>"
        mov     x22, #0                         // column
        mov     x23, #1                         // cells left in the source row
Ltr_col:
        ldr     x0, [x28, #ST_TCOLS]
        cmp     x22, x0
        b.hs    Ltr_done
        mov     x24, x20
        mov     x25, x20
        cbz     x23, 2f
        mov     x0, x19
        mov     x1, x20
        bl      _md_split_cell
        mov     x26, x0
        mov     x0, x19
        mov     x1, x26
        bl      _md_trim
        mov     x24, x0
        mov     x25, x1
        cmp     x26, x20
        b.lo    1f
        mov     x23, #0
        b       2f
1:      add     x19, x26, #1
2:      cbz     x21, 3f
        OUTS    "<th"
        b       4f
3:      OUTS    "<td"
4:      add     x0, x28, #ST_ALIGN
        ldrb    w0, [x0, x22]
        cmp     w0, #1
        b.ne    5f
        OUTS    " style='text-align:left'"
        b       7f
5:      cmp     w0, #2
        b.ne    6f
        OUTS    " style='text-align:center'"
        b       7f
6:      cmp     w0, #3
        b.ne    7f
        OUTS    " style='text-align:right'"
7:      OUTC    '>'
        mov     x0, x24
        mov     x1, x25
        mov     x2, #0
        bl      _md_inline
        cbz     x21, 8f
        OUTS    "</th>"
        b       9f
8:      OUTS    "</td>"
9:      add     x22, x22, #1
        b       Ltr_col
Ltr_done:
        OUTS    "</tr>\n"
        LEAVE

// ====================================================================
// md_inline(p, e, depth): inline Markdown → HTML
//
// Registers: x19 cursor, x20 end, x21 depth, x23 start of the range.
// Locals ([sp, #0..55]) receive link / tag parse results.
        .p2align 2
_md_inline:
        ENTER   64
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x23, x0
Lin_loop:
        cmp     x19, x20
        b.hs    Lin_done
        ADDR    x9, l_special
        mov     x24, x19                        // copy a run of plain bytes
1:      ldrb    w0, [x24]
        ldrb    w1, [x9, x0]
        cbnz    w1, 2f
        add     x24, x24, #1
        cmp     x24, x20
        b.lo    1b
2:      cmp     x24, x19
        b.eq    3f
        OUTR    x19, x24
        mov     x19, x24
        b       Lin_loop
3:      ldrb    w0, [x19]
        ldrb    w22, [x9, x0]
        cmp     w22, #1
        b.eq    Lin_bs
        cmp     w22, #2
        b.eq    Lin_br
        cmp     w22, #3
        b.eq    Lin_tick
        cmp     w22, #4
        b.eq    Lin_emph
        cmp     w22, #5
        b.eq    Lin_emph
        cmp     w22, #6
        b.eq    Lin_emph
        cmp     w22, #7
        b.eq    Lin_bang
        cmp     w22, #8
        b.eq    Lin_link
        cmp     w22, #9
        b.eq    Lin_lt
        cmp     w22, #10
        b.eq    Lin_amp
        cmp     w22, #13
        b.eq    Lin_url
Lin_lit1:                                       // one byte, HTML-escaped
        add     x25, x19, #1
        OUTH    x19, x25
        mov     x19, x25
        b       Lin_loop
Lin_done:
        LEAVE

// ---- backslash escape
Lin_bs: add     x24, x19, #1
        cmp     x24, x20
        b.hs    Lin_lit1
        ldrb    w0, [x24]
        sub     w1, w0, #33                     // ASCII punctuation?
        cmp     w1, #14
        b.ls    1f
        sub     w1, w0, #58
        cmp     w1, #6
        b.ls    1f
        sub     w1, w0, #91
        cmp     w1, #5
        b.ls    1f
        sub     w1, w0, #123
        cmp     w1, #3
        b.hi    Lin_lit1
1:      add     x25, x24, #1
        OUTH    x24, x25
        mov     x19, x25
        b       Lin_loop

// ---- hard line break mark
Lin_br: OUTS    "<br>\n"
        add     x19, x19, #1
        b       Lin_loop

// ---- `code span`
Lin_tick:
        mov     x24, x19
1:      cmp     x24, x20
        b.hs    2f
        ldrb    w0, [x24]
        cmp     w0, #'`'
        b.ne    2f
        add     x24, x24, #1
        b       1b
2:      sub     x25, x24, x19                   // opening run length
        mov     x0, #SCANMAX
        add     x26, x19, x0
        cmp     x26, x20
        csel    x26, x26, x20, lo               // search limit
        mov     x27, x24
3:      cmp     x27, x26
        b.hs    Lct_none
        STEP    Lct_none
        ldrb    w0, [x27]
        cmp     w0, #'`'
        b.eq    4f
        add     x27, x27, #1
        b       3b
4:      mov     x0, x27                         // measure this run
5:      cmp     x0, x20
        b.hs    6f
        ldrb    w1, [x0]
        cmp     w1, #'`'
        b.ne    6f
        add     x0, x0, #1
        b       5b
6:      sub     x1, x0, x27
        cmp     x1, x25
        b.eq    7f
        mov     x27, x0
        b       3b
7:      mov     x26, x27                        // content = x24 .. x26
        sub     x0, x26, x24                    // strip one space on both sides
        cmp     x0, #2
        b.lo    8f
        ldrb    w0, [x24]
        cmp     w0, #' '
        b.ne    8f
        ldrb    w0, [x26, #-1]
        cmp     w0, #' '
        b.ne    8f
        add     x24, x24, #1
        sub     x26, x26, #1
8:      OUTS    "<code>"
        mov     x0, x24
        mov     x1, x26
        bl      _md_put_code
        OUTS    "</code>"
        add     x19, x27, x25
        b       Lin_loop
Lct_none:
        OUTR    x19, x24                        // no closer: literal backticks
        mov     x19, x24
        b       Lin_loop

// ---- *em* **strong** ***both*** _em_ __strong__ ~~del~~
Lin_emph:
        ldrb    w26, [x19]                      // delimiter
        mov     x24, x19
1:      cmp     x24, x20
        b.hs    2f
        ldrb    w0, [x24]
        cmp     w0, w26
        b.ne    2f
        add     x24, x24, #1
        b       1b
2:      sub     x25, x24, x19                   // run length
        cmp     x21, #MAXDEPTH
        b.hs    Lem_lit
        cmp     x25, #3
        b.hi    Lem_lit
        cmp     w26, #'~'
        b.ne    3f
        cmp     x25, #2
        b.ne    Lem_lit
3:      cmp     x24, x20                        // must be followed by non-blank
        b.hs    Lem_lit
        ldrb    w0, [x24]
        bl      _md_is_blank
        cbnz    x0, Lem_lit
        cmp     w26, #'_'                       // no intraword '_'
        b.ne    4f
        cmp     x19, x23
        b.eq    4f
        ldrb    w0, [x19, #-1]
        bl      _md_is_alnum
        cbnz    x0, Lem_lit
4:      mov     x0, #SCANMAX
        add     x27, x19, x0
        cmp     x27, x20
        csel    x27, x27, x20, lo
        mov     x22, x24
Lem_find:
        cmp     x22, x27
        b.hs    Lem_lit
        STEP    Lem_lit
        ldrb    w0, [x22]
        cmp     w0, #'\\'
        b.ne    1f
        add     x22, x22, #2
        b       Lem_find
1:      cmp     w0, #'`'
        b.ne    2f
11:     add     x22, x22, #1
        cmp     x22, x27
        b.hs    Lem_lit
        ldrb    w0, [x22]
        cmp     w0, #'`'
        b.eq    11b
        b       Lem_find
2:      cmp     w0, w26
        b.eq    3f
        add     x22, x22, #1
        b       Lem_find
3:      mov     x0, x22                         // measure the candidate run
31:     cmp     x0, x20
        b.hs    32f
        ldrb    w1, [x0]
        cmp     w1, w26
        b.ne    32f
        add     x0, x0, #1
        b       31b
32:     str     x0, [sp, #0]                    // end of the candidate run
        sub     x1, x0, x22
        cmp     x1, x25
        b.ne    Lem_skip
        ldrb    w0, [x22, #-1]                  // preceded by non-blank
        bl      _md_is_blank
        cbnz    x0, Lem_skip
        cmp     w26, #'_'
        b.ne    Lem_found
        ldr     x0, [sp, #0]
        cmp     x0, x20
        b.hs    Lem_found
        ldrb    w0, [x0]
        bl      _md_is_alnum
        cbz     x0, Lem_found
Lem_skip:
        ldr     x22, [sp, #0]
        b       Lem_find
Lem_found:
        cmp     w26, #'~'
        b.ne    1f
        OUTS    "<del>"
        b       4f
1:      cmp     x25, #2
        b.eq    2f
        b.hi    3f
        OUTS    "<em>"
        b       4f
2:      OUTS    "<strong>"
        b       4f
3:      OUTS    "<strong><em>"
4:      mov     x0, x24
        mov     x1, x22
        add     x2, x21, #1
        bl      _md_inline
        cmp     w26, #'~'
        b.ne    5f
        OUTS    "</del>"
        b       8f
5:      cmp     x25, #2
        b.eq    6f
        b.hi    7f
        OUTS    "</em>"
        b       8f
6:      OUTS    "</strong>"
        b       8f
7:      OUTS    "</em></strong>"
8:      add     x19, x22, x25
        b       Lin_loop
Lem_lit:
        OUTR    x19, x24
        mov     x19, x24
        b       Lin_loop

// ---- ![alt](src): never loaded, shown as a placeholder
Lin_bang:
        add     x0, x19, #1
        cmp     x0, x20
        b.hs    Lin_lit1
        ldrb    w1, [x0]
        cmp     w1, #'['
        b.ne    Lin_lit1
        mov     x1, x20
        mov     x2, sp
        bl      _md_parse_link
        cbz     x0, Lin_lit1
        OUTS    "<span class='img'>🖼 "
        ldp     x24, x25, [sp, #0]
        OUTH    x24, x25
        OUTS    "</span>"
        ldr     x19, [sp, #48]
        b       Lin_loop

// ---- [text](url "title")
Lin_link:
        cmp     x21, #MAXDEPTH
        b.hs    Lin_lit1
        mov     x0, x19
        mov     x1, x20
        mov     x2, sp
        bl      _md_parse_link
        cbz     x0, Lin_lit1
        ldp     x24, x25, [sp, #16]
        mov     x0, x24
        mov     x1, x25
        bl      _md_url_ok
        mov     x26, x0
        cbz     x26, 2f
        OUTS    "<a href=\""
        OUTH    x24, x25
        OUTC    '"'
        ldp     x24, x25, [sp, #32]
        cmp     x25, x24
        b.ls    1f
        OUTS    " title=\""
        OUTH    x24, x25
        OUTC    '"'
1:      OUTC    '>'
2:      ldp     x0, x1, [sp, #0]
        add     x2, x21, #1
        bl      _md_inline
        cbz     x26, 3f
        OUTS    "</a>"
3:      ldr     x19, [sp, #48]
        b       Lin_loop

// ---- '<': comment, autolink, whitelisted tag, or escaped text
Lin_lt: sub     x0, x20, x19
        cmp     x0, #4
        b.lo    1f
        ldr     w0, [x19]
        movz    w1, #0x213C                     // "<!--"
        movk    w1, #0x2D2D, lsl #16
        cmp     w0, w1
        b.ne    1f
        add     x0, x19, #4
        mov     x1, x20
        bl      _md_comment_end
        cbz     x0, Lin_lit1
        mov     x19, x0                         // drop the comment
        b       Lin_loop
1:      mov     x0, x19
        mov     x1, x20
        bl      _md_autolink_end
        cbz     x0, 2f
        mov     x25, x0
        add     x24, x19, #1
        OUTS    "<a href=\""
        OUTH    x24, x25
        OUTS    "\">"
        OUTH    x24, x25
        OUTS    "</a>"
        add     x19, x25, #1
        b       Lin_loop
2:      mov     x0, x19
        mov     x1, x20
        mov     x2, sp
        bl      _md_tag
        cbz     x0, Lin_lit1
        mov     x27, x0                         // just after '>'
        ldp     x24, x25, [sp, #0]              // tag name
        mov     x0, x24
        sub     x1, x25, x24
        bl      _md_is_img_name
        cbz     x0, 3f
        OUTS    "<span class='img'>🖼 "
        mov     x0, x19
        mov     x1, x27
        CSTR    x2, "alt"
        bl      _md_attr
        cbz     x0, 21f
        mov     x24, x0
        mov     x25, x1
        OUTH    x24, x25
21:     OUTS    "</span>"
        mov     x19, x27
        b       Lin_loop
3:      mov     x0, x24
        sub     x1, x25, x24
        bl      _md_whitelisted
        cbz     x0, Lin_lit1
        cmp     x0, #3                          // <picture>/<source>: drop
        b.ne    31f
        mov     x19, x27
        b       Lin_loop
31:     OUTC    '<'
        ldr     x0, [sp, #16]
        cbz     x0, 4f
        OUTC    '/'
4:      OUTR    x24, x25
        ldr     x0, [sp, #16]                   // keep only a safe href on <a>
        cbnz    x0, 5f
        sub     x0, x25, x24
        cmp     x0, #1
        b.ne    5f
        ldrb    w0, [x24]
        orr     w0, w0, #0x20
        cmp     w0, #'a'
        b.ne    5f
        mov     x0, x19
        mov     x1, x27
        CSTR    x2, "href"
        bl      _md_attr
        cbz     x0, 5f
        mov     x24, x0
        mov     x25, x1
        bl      _md_url_ok
        cbz     x0, 5f
        OUTS    " href=\""
        OUTH    x24, x25
        OUTC    '"'
5:      OUTC    '>'
        mov     x19, x27
        b       Lin_loop

// ---- &entity; passes through, a lone & is escaped
Lin_amp:
        add     x24, x19, #1
        cmp     x24, x20
        b.hs    Lamp_no
        ldrb    w0, [x24]
        cmp     w0, #'#'
        b.ne    Lamp_name
        add     x24, x24, #1
        cmp     x24, x20
        b.hs    Lamp_no
        ldrb    w0, [x24]
        orr     w0, w0, #0x20
        cmp     w0, #'x'
        b.ne    Lamp_dec
        add     x24, x24, #1                    // &#x hex;
        mov     x25, x24
1:      cmp     x24, x20
        b.hs    Lamp_no
        ldrb    w0, [x24]
        sub     w1, w0, #'0'
        cmp     w1, #9
        b.ls    2f
        orr     w1, w0, #0x20
        sub     w1, w1, #'a'
        cmp     w1, #5
        b.hi    3f
2:      add     x24, x24, #1
        b       1b
3:      sub     x0, x24, x25
        cmp     x0, #1
        b.lo    Lamp_no
        cmp     x0, #6
        b.hi    Lamp_no
        b       Lamp_semi
Lamp_dec:                                       // &#123;
        mov     x25, x24
1:      cmp     x24, x20
        b.hs    Lamp_no
        ldrb    w0, [x24]
        sub     w1, w0, #'0'
        cmp     w1, #9
        b.hi    2f
        add     x24, x24, #1
        b       1b
2:      sub     x0, x24, x25
        cmp     x0, #1
        b.lo    Lamp_no
        cmp     x0, #7
        b.hi    Lamp_no
        b       Lamp_semi
Lamp_name:                                      // &name;
        orr     w1, w0, #0x20
        sub     w1, w1, #'a'
        cmp     w1, #25
        b.hi    Lamp_no
        mov     x25, x24
1:      cmp     x24, x20
        b.hs    Lamp_no
        ldrb    w0, [x24]
        sub     w1, w0, #'0'
        cmp     w1, #9
        b.ls    2f
        orr     w1, w0, #0x20
        sub     w1, w1, #'a'
        cmp     w1, #25
        b.hi    3f
2:      add     x24, x24, #1
        b       1b
3:      sub     x0, x24, x25
        cmp     x0, #31
        b.hi    Lamp_no
Lamp_semi:
        cmp     x24, x20
        b.hs    Lamp_no
        ldrb    w0, [x24]
        cmp     w0, #';'
        b.ne    Lamp_no
        add     x24, x24, #1
        OUTR    x19, x24
        mov     x19, x24
        b       Lin_loop
Lamp_no:
        OUTS    "&amp;"
        add     x19, x19, #1
        b       Lin_loop

// ---- bare http:// / https:// URLs
Lin_url:
        cmp     x19, x23
        b.eq    1f
        ldrb    w0, [x19, #-1]                  // must start a word
        bl      _md_is_alnum
        cbnz    x0, Lin_lit1
1:      mov     x0, x19
        mov     x1, x20
        CSTR    x2, "https://"
        bl      _md_prefix_ci
        mov     x25, #8
        cbnz    x0, 2f
        mov     x0, x19
        mov     x1, x20
        CSTR    x2, "http://"
        bl      _md_prefix_ci
        mov     x25, #7
        cbz     x0, Lin_lit1
2:      add     x25, x19, x25                   // end of the scheme
        mov     x24, x25
3:      cmp     x24, x20
        b.hs    4f
        ldrb    w0, [x24]
        cmp     w0, #'<'
        b.eq    4f
        cmp     w0, #'"'
        b.eq    4f
        bl      _md_is_blank
        cbnz    x0, 4f
        add     x24, x24, #1
        b       3b
4:      cmp     x24, x25                        // trim trailing punctuation
        b.ls    5f
        ldrb    w1, [x24, #-1]
        ADDR    x0, l_url_trail
        bl      _strchr
        cbz     x0, 5f
        sub     x24, x24, #1
        b       4b
5:      cmp     x24, x25
        b.ls    Lin_lit1
        OUTS    "<a href=\""
        OUTH    x19, x24
        OUTS    "\">"
        OUTH    x19, x24
        OUTS    "</a>"
        mov     x19, x24
        b       Lin_loop

// ====================================================================
// inline helpers

// md_is_blank(w0) -> 1 for ' ', '\t', '\n' and the hard-break mark
        .p2align 2
_md_is_blank:
        cmp     w0, #' '
        b.eq    1f
        cmp     w0, #9
        b.eq    1f
        cmp     w0, #10
        b.eq    1f
        cmp     w0, #1
        b.eq    1f
        mov     x0, #0
        ret
1:      mov     x0, #1
        ret

// md_is_alnum(w0) -> 1 for [A-Za-z0-9] and any non-ASCII byte
        .p2align 2
_md_is_alnum:
        cmp     w0, #0x80
        b.hs    1f
        sub     w1, w0, #'0'
        cmp     w1, #9
        b.ls    1f
        orr     w1, w0, #0x20
        sub     w1, w1, #'a'
        cmp     w1, #25
        b.ls    1f
        mov     x0, #0
        ret
1:      mov     x0, #1
        ret

// md_prefix_ci(p, e, "lowercase") -> 1 if p..e starts with it (ASCII, any case)
        .p2align 2
_md_prefix_ci:
1:      ldrb    w3, [x2], #1
        cbz     w3, 3f
        cmp     x0, x1
        b.hs    2f
        ldrb    w4, [x0], #1
        sub     w5, w4, #'A'
        cmp     w5, #25
        b.hi    4f
        orr     w4, w4, #0x20
4:      cmp     w4, w3
        b.eq    1b
2:      mov     x0, #0
        ret
3:      mov     x0, #1
        ret

// md_put_code(p, e): HTML-escaped code span text, line breaks become spaces
        .p2align 2
_md_put_code:
        ENTER
        mov     x19, x0
        mov     x20, x1
1:      cmp     x19, x20
        b.hs    9f
        mov     x21, x19
2:      cmp     x21, x20
        b.hs    3f
        ldrb    w0, [x21]
        cmp     w0, #10
        b.eq    3f
        cmp     w0, #1
        b.eq    3f
        add     x21, x21, #1
        b       2b
3:      OUTH    x19, x21
        cmp     x21, x20
        b.hs    9f
        OUTC    ' '
        add     x19, x21, #1
        b       1b
9:      LEAVE

// md_parse_link(p at '[', e, out) -> 1 on success; out = {text_s, text_e,
// url_s, url_e, title_s, title_e, after}
        .p2align 2
_md_parse_link:
        stp     x29, x30, [sp, #-16]!           // Lpl_skip is called with bl
        mov     x29, sp
        mov     x9, x2
        mov     x3, #SCANMAX
        add     x3, x0, x3
        cmp     x3, x1
        csel    x3, x3, x1, lo                  // limit
        add     x4, x0, #1                      // scan for the matching ']'
        mov     x5, #1
1:      cmp     x4, x3
        b.hs    Lpl_no
        STEP    Lpl_no
        ldrb    w6, [x4]
        cmp     w6, #'\\'
        b.ne    2f
        add     x4, x4, #2
        b       1b
2:      cmp     w6, #'['
        b.ne    3f
        add     x5, x5, #1
        b       4f
3:      cmp     w6, #']'
        b.ne    4f
        subs    x5, x5, #1
        b.eq    5f
4:      add     x4, x4, #1
        b       1b
5:      add     x6, x0, #1
        stp     x6, x4, [x9, #0]                // link text
        add     x4, x4, #1
        cmp     x4, x1
        b.hs    Lpl_no
        ldrb    w6, [x4]
        cmp     w6, #'('
        b.ne    Lpl_no
        add     x4, x4, #1
        bl      Lpl_skip
        cmp     x4, x1
        b.hs    Lpl_no
        ldrb    w6, [x4]
        cmp     w6, #'<'
        b.ne    7f
        add     x4, x4, #1                      // <url>
        mov     x7, x4
6:      cmp     x4, x1
        b.hs    Lpl_no
        ldrb    w6, [x4]
        cmp     w6, #10
        b.eq    Lpl_no
        cmp     w6, #'>'
        b.eq    61f
        add     x4, x4, #1
        b       6b
61:     stp     x7, x4, [x9, #16]
        add     x4, x4, #1
        b       9f
7:      mov     x7, x4                          // bare url, balanced parens
        mov     x8, #0
71:     cmp     x4, x1
        b.hs    8f
        ldrb    w6, [x4]
        cmp     w6, #' '
        b.ls    8f
        cmp     w6, #'\\'
        b.ne    72f
        add     x4, x4, #2
        cmp     x4, x1
        csel    x4, x4, x1, lo
        b       71b
72:     cmp     w6, #'('
        b.ne    73f
        add     x8, x8, #1
        b       74f
73:     cmp     w6, #')'
        b.ne    74f
        cbz     x8, 8f
        sub     x8, x8, #1
74:     add     x4, x4, #1
        b       71b
8:      stp     x7, x4, [x9, #16]
9:      stp     xzr, xzr, [x9, #32]             // optional title
        bl      Lpl_skip
        cmp     x4, x1
        b.hs    Lpl_no
        ldrb    w6, [x4]
        mov     w7, w6
        cmp     w6, #'"'
        b.eq    10f
        cmp     w6, #'\''
        b.eq    10f
        mov     w7, #')'
        cmp     w6, #'('
        b.ne    12f
10:     add     x4, x4, #1
        mov     x8, x4
11:     cmp     x4, x1
        b.hs    Lpl_no
        ldrb    w6, [x4]
        cmp     w6, w7
        b.eq    111f
        add     x4, x4, #1
        b       11b
111:    stp     x8, x4, [x9, #32]
        add     x4, x4, #1
        bl      Lpl_skip
12:     cmp     x4, x1
        b.hs    Lpl_no
        ldrb    w6, [x4]
        cmp     w6, #')'
        b.ne    Lpl_no
        add     x4, x4, #1
        str     x4, [x9, #48]
        mov     x0, #1
        ldp     x29, x30, [sp], #16
        ret
Lpl_no: mov     x0, #0
        ldp     x29, x30, [sp], #16
        ret
// local subroutine: skip blanks / newlines at x4 (uses x6)
Lpl_skip:
        cmp     x4, x1
        b.hs    2f
        ldrb    w6, [x4]
        cmp     w6, #' '
        b.eq    1f
        cmp     w6, #9
        b.eq    1f
        cmp     w6, #10
        b.eq    1f
        cmp     w6, #1
        b.ne    2f
1:      add     x4, x4, #1
        b       Lpl_skip
2:      ret

// md_url_ok(s, e) -> 1 if the URL is relative or http/https/mailto
        .p2align 2
_md_url_ok:
        stp     x29, x30, [sp, #-48]!
        mov     x29, sp
        stp     x19, x20, [sp, #16]
        stp     x21, x22, [sp, #32]
        mov     x19, x0
        mov     x20, x1
        mov     x21, x0
1:      cmp     x21, x20
        b.hs    Luo_yes                         // no scheme: relative
        ldrb    w0, [x21]
        cmp     w0, #':'
        b.eq    2f
        cmp     w0, #'/'
        b.eq    Luo_yes
        cmp     w0, #'?'
        b.eq    Luo_yes
        cmp     w0, #'#'
        b.eq    Luo_yes
        add     x21, x21, #1
        b       1b
2:      sub     x22, x21, x19                   // scheme length
        mov     x0, x19
        mov     x1, x21
        cmp     x22, #4
        b.ne    3f
        CSTR    x2, "http"
        b       5f
3:      cmp     x22, #5
        b.ne    4f
        CSTR    x2, "https"
        b       5f
4:      cmp     x22, #6
        b.ne    Luo_no
        CSTR    x2, "mailto"
5:      bl      _md_prefix_ci
        b       Luo_ret
Luo_yes:
        mov     x0, #1
        b       Luo_ret
Luo_no: mov     x0, #0
Luo_ret:
        ldp     x21, x22, [sp, #32]
        ldp     x19, x20, [sp, #16]
        ldp     x29, x30, [sp], #48
        ret

// md_autolink_end(p at '<', e) -> pointer to the closing '>' of
// <http://...> / <https://...> / <mailto:...>, or 0
        .p2align 2
_md_autolink_end:
        ENTER
        add     x19, x0, #1
        mov     x20, x1
        mov     x0, x19
        mov     x1, x20
        CSTR    x2, "https://"
        bl      _md_prefix_ci
        mov     x21, #8
        cbnz    x0, 1f
        mov     x0, x19
        mov     x1, x20
        CSTR    x2, "http://"
        bl      _md_prefix_ci
        mov     x21, #7
        cbnz    x0, 1f
        mov     x0, x19
        mov     x1, x20
        CSTR    x2, "mailto:"
        bl      _md_prefix_ci
        cbz     x0, 9f
1:      add     x21, x19, x21
        mov     x22, x21
2:      cmp     x22, x20
        b.hs    9f
        ldrb    w0, [x22]
        cmp     w0, #'>'
        b.eq    3f
        cmp     w0, #' '
        b.ls    9f
        cmp     w0, #'<'
        b.eq    9f
        add     x22, x22, #1
        b       2b
3:      cmp     x22, x21
        b.eq    9f
        mov     x0, x22
        LEAVE
9:      mov     x0, #0
        LEAVE

// md_tag(p at '<', e, out) -> pointer after '>' or 0;
// out = {name_s, name_e, closing}
        .p2align 2
_md_tag:
        mov     x9, x2
        add     x3, x0, #1
        mov     x4, #0
        cmp     x3, x1
        b.hs    Ltg_no
        ldrb    w6, [x3]
        cmp     w6, #'/'
        b.ne    1f
        mov     x4, #1
        add     x3, x3, #1
1:      mov     x5, x3                          // name: letter then alnum
        cmp     x3, x1
        b.hs    Ltg_no
        ldrb    w6, [x3]
        orr     w7, w6, #0x20
        sub     w7, w7, #'a'
        cmp     w7, #25
        b.hi    Ltg_no
2:      cmp     x3, x1
        b.hs    3f
        ldrb    w6, [x3]
        sub     w7, w6, #'0'
        cmp     w7, #9
        b.ls    21f
        orr     w7, w6, #0x20
        sub     w7, w7, #'a'
        cmp     w7, #25
        b.hi    3f
21:     add     x3, x3, #1
        b       2b
3:      mov     x8, x3                          // name end
        cmp     x3, x1
        b.hs    Ltg_no
        ldrb    w6, [x3]
        cmp     w6, #'>'
        b.eq    4f
        cmp     w6, #'/'
        b.eq    4f
        cmp     w6, #' '
        b.eq    4f
        cmp     w6, #9
        b.eq    4f
        cmp     w6, #10
        b.ne    Ltg_no
4:      mov     x10, #SCANMAX
        add     x10, x0, x10
        cmp     x10, x1
        csel    x10, x10, x1, lo
        mov     w11, #0                         // open quote char
5:      cmp     x3, x10
        b.hs    Ltg_no
        ldrb    w6, [x3]
        cbz     w11, 6f
        cmp     w6, w11
        b.ne    7f
        mov     w11, #0
        b       7f
6:      cmp     w6, #'"'
        b.eq    61f
        cmp     w6, #'\''
        b.ne    62f
61:     mov     w11, w6
        b       7f
62:     cmp     w6, #'>'
        b.eq    8f
        cmp     w6, #'<'
        b.eq    Ltg_no
7:      add     x3, x3, #1
        b       5b
8:      stp     x5, x8, [x9, #0]
        str     x4, [x9, #16]
        add     x0, x3, #1
        ret
Ltg_no: mov     x0, #0
        ret

// md_attr(tag_s, tag_e, "name") -> x0/x1 = attribute value, or x0 = 0
        .p2align 2
_md_attr:
        mov     x12, x30                        // Lat_blanks is called with bl
        mov     x11, #0                         // strlen(name)
1:      ldrb    w6, [x2, x11]
        cbz     w6, 2f
        add     x11, x11, #1
        b       1b
2:      add     x3, x0, #1                      // candidate position
Lat_next:
        add     x4, x3, x11
        cmp     x4, x1
        b.hs    Lat_no
        ldrb    w6, [x3, #-1]                   // preceded by a blank
        cmp     w6, #' '
        b.eq    3f
        cmp     w6, #9
        b.eq    3f
        cmp     w6, #10
        b.ne    Lat_skip
3:      mov     x5, #0                          // compare the name
4:      cmp     x5, x11
        b.hs    5f
        ldrb    w6, [x3, x5]
        sub     w7, w6, #'A'
        cmp     w7, #25
        b.hi    41f
        orr     w6, w6, #0x20
41:     ldrb    w7, [x2, x5]
        cmp     w6, w7
        b.ne    Lat_skip
        add     x5, x5, #1
        b       4b
5:      bl      Lat_blanks                      // x4 = after name
        cmp     x4, x1
        b.hs    Lat_no
        ldrb    w6, [x4]
        cmp     w6, #'='
        b.ne    Lat_skip
        add     x4, x4, #1
        bl      Lat_blanks
        cmp     x4, x1
        b.hs    Lat_no
        ldrb    w6, [x4]
        cmp     w6, #'"'
        b.eq    6f
        cmp     w6, #'\''
        b.eq    6f
        mov     x0, x4                          // unquoted value
51:     cmp     x4, x1
        b.hs    52f
        ldrb    w6, [x4]
        cmp     w6, #' '
        b.ls    52f
        cmp     w6, #'>'
        b.eq    52f
        add     x4, x4, #1
        b       51b
52:     mov     x1, x4
        ret     x12
6:      add     x4, x4, #1                      // quoted value
        mov     x0, x4
61:     cmp     x4, x1
        b.hs    Lat_no
        ldrb    w7, [x4]
        cmp     w7, w6
        b.eq    62f
        add     x4, x4, #1
        b       61b
62:     mov     x1, x4
        ret     x12
Lat_skip:
        add     x3, x3, #1
        b       Lat_next
Lat_no: mov     x0, #0
        ret     x12
Lat_blanks:                                     // skip blanks at x4 (leaf, x30 unused)
        cmp     x4, x1
        b.hs    2f
        ldrb    w6, [x4]
        cmp     w6, #' '
        b.eq    1f
        cmp     w6, #9
        b.eq    1f
        cmp     w6, #10
        b.ne    2f
1:      add     x4, x4, #1
        b       Lat_blanks
2:      ret

// md_whitelisted(name, len) -> 0 not allowed, 1 inline tag, 2 block tag,
//                                3 image wrapper (dropped)
        .p2align 2
_md_whitelisted:
        ADDR    x9, l_tags
1:      ldrb    w2, [x9]
        cbz     w2, 9f
        ldrb    w3, [x9, #1]
        add     x10, x9, #2
        cmp     x2, x1
        b.ne    4f
        mov     x4, #0
2:      cmp     x4, x1
        b.hs    5f
        ldrb    w5, [x0, x4]
        sub     w6, w5, #'A'
        cmp     w6, #25
        b.hi    3f
        orr     w5, w5, #0x20
3:      ldrb    w6, [x10, x4]
        cmp     w5, w6
        b.ne    4f
        add     x4, x4, #1
        b       2b
4:      add     x9, x10, x2
        b       1b
5:      mov     x0, x3
        ret
9:      mov     x0, #0
        ret

// md_is_img_name(name, len) -> 1 for "img" (any case)
        .p2align 2
_md_is_img_name:
        cmp     x1, #3
        b.ne    9f
        add     x1, x0, #3
        CSTR    x2, "img"
        b       _md_prefix_ci
9:      mov     x0, #0
        ret

// md_is_html_block(q, e) -> 1 if the line starts with a block-level
// whitelisted tag (or an <img>), so it is emitted raw instead of as <p>
        .p2align 2
_md_is_html_block:
        ENTER   32
        mov     x20, x1
        ldrb    w1, [x0]
        cmp     w1, #'<'
        b.ne    9f
        mov     x1, x20
        mov     x2, sp
        bl      _md_tag
        cbz     x0, 9f
        ldp     x19, x21, [sp, #0]
        mov     x0, x19
        sub     x1, x21, x19
        bl      _md_is_img_name
        cbnz    x0, 8f
        mov     x0, x19
        sub     x1, x21, x19
        bl      _md_whitelisted
        cmp     x0, #2
        b.lo    9f
8:      mov     x0, #1
        LEAVE
9:      mov     x0, #0
        LEAVE

// ==================================================================== data
        .section __TEXT,__const

// byte -> inline handler code (0 = plain text)
l_special:
        .byte   0                               // 00
        .byte   2                               // 01 hard-break mark
        .space  0x21 - 0x02
        .byte   7                               // 21 !
        .byte   12                              // 22 "
        .space  0x26 - 0x23
        .byte   10                              // 26 &
        .space  0x2A - 0x27
        .byte   4                               // 2A *
        .space  0x3C - 0x2B
        .byte   9                               // 3C <
        .byte   0                               // 3D
        .byte   11                              // 3E >
        .space  0x5B - 0x3F
        .byte   8                               // 5B [
        .byte   1                               // 5C backslash
        .space  0x5F - 0x5D
        .byte   5                               // 5F _
        .byte   3                               // 60 `
        .space  0x68 - 0x61
        .byte   13                              // 68 h (bare URLs)
        .space  0x7E - 0x69
        .byte   6                               // 7E ~
        .space  0x100 - 0x7F

// allowed raw HTML tags: {len, kind (1 inline, 2 block), name}
l_tags:
        .byte 1, 1
        .ascii "b"
        .byte 1, 1
        .ascii "i"
        .byte 1, 1
        .ascii "u"
        .byte 1, 1
        .ascii "s"
        .byte 1, 1
        .ascii "a"
        .byte 2, 1
        .ascii "em"
        .byte 6, 1
        .ascii "strong"
        .byte 4, 1
        .ascii "code"
        .byte 3, 1
        .ascii "kbd"
        .byte 3, 1
        .ascii "sub"
        .byte 3, 1
        .ascii "sup"
        .byte 2, 1
        .ascii "br"
        .byte 3, 1
        .ascii "del"
        .byte 3, 1
        .ascii "ins"
        .byte 4, 1
        .ascii "mark"
        .byte 5, 1
        .ascii "small"
        .byte 4, 1
        .ascii "span"
        .byte 3, 2
        .ascii "div"
        .byte 1, 2
        .ascii "p"
        .byte 7, 2
        .ascii "details"
        .byte 7, 2
        .ascii "summary"
        .byte 2, 2
        .ascii "hr"
        .byte 2, 2
        .ascii "h1"
        .byte 2, 2
        .ascii "h2"
        .byte 2, 2
        .ascii "h3"
        .byte 2, 2
        .ascii "h4"
        .byte 2, 2
        .ascii "h5"
        .byte 2, 2
        .ascii "h6"
        .byte 2, 2
        .ascii "ul"
        .byte 2, 2
        .ascii "ol"
        .byte 2, 2
        .ascii "li"
        .byte 5, 2
        .ascii "table"
        .byte 5, 2
        .ascii "thead"
        .byte 5, 2
        .ascii "tbody"
        .byte 2, 2
        .ascii "tr"
        .byte 2, 2
        .ascii "th"
        .byte 2, 2
        .ascii "td"
        .byte 10, 2
        .ascii "blockquote"
        .byte 3, 2
        .ascii "pre"
        .byte 7, 3                              // image wrappers: removed silently
        .ascii "picture"
        .byte 6, 3
        .ascii "source"
        .byte 0

        .section __TEXT,__cstring,cstring_literals
l_url_trail:
        .asciz  ".,:;!?)'\"*_~"

l_css_head:
        .ascii  "<!DOCTYPE html>\n<html><head><meta charset=\"utf-8\"><style>\n"
        .ascii  "body { font-family: -apple-system, \"Helvetica Neue\", Helvetica, sans-serif;"
        .ascii  " font-size: 14px; line-height: 1.5; margin: 0; padding: 0; }\n"
        .ascii  "h1, h2, h3, h4, h5, h6 { font-weight: 600; line-height: 1.25; margin: 22px 0 12px 0; }\n"
        .ascii  "h1 { font-size: 2em; padding-bottom: 6px; border-bottom: 1px solid; }\n"
        .ascii  "h2 { font-size: 1.5em; padding-bottom: 6px; border-bottom: 1px solid; }\n"
        .ascii  "h3 { font-size: 1.25em; } h4 { font-size: 1em; }"
        .ascii  " h5 { font-size: 0.875em; } h6 { font-size: 0.85em; }\n"
        .ascii  "p, blockquote, pre, table { margin: 0 0 14px 0; }\n"
        .ascii  "ul, ol { margin: 0 0 14px 0; padding-left: 2em; }\n"
        .ascii  "li { margin: 2px 0; }\n"
        .ascii  "code { font-family: Menlo, monospace; font-size: 12px; }\n"
        .ascii  "pre { font-family: Menlo, monospace; font-size: 12px; line-height: 1.45; margin: 0; }\n"
        .ascii  "table.cb { border-collapse: collapse; width: 100%; margin: 0 0 14px 0; }\n"
        .ascii  "td.cb { border: 0; padding: 10px 14px; }\n"
        .ascii  "table.bq { border-collapse: collapse; width: 100%; margin: 0 0 14px 0; }\n"
        .ascii  "td.bq { border: 0; border-left: 4px solid; padding: 0 14px; }\n"
        .ascii  "table.hr { border-collapse: collapse; width: 100%; margin: 6px 0 14px 0; }\n"
        .ascii  "td.hr { border: 0; border-top: 2px solid; padding: 0; font-size: 1px; line-height: 1px; }\n"
        .ascii  "li p { margin: 0; }\n"
        .ascii  "table { border-collapse: collapse; }\n"
        .ascii  "th, td { padding: 6px 13px; border: 1px solid; }\n"
        .ascii  "th { font-weight: 600; }\n"
                .ascii  "a { text-decoration: none; }\n"
        .ascii  ".s9 { font-weight: bold; }\n"
        .byte   0

l_css_light:
        .ascii  "body { color: #1F2328; }\n"
        .ascii  "th, td, td.bq, td.hr { border-color: #D1D9E0; }\n"
        .ascii  "td.bq, .img, del { color: #59636E; }\n"
        .ascii  "code { background-color: #EFF1F3; }\n"
        .ascii  "td.cb, pre, pre code { background-color: #F6F8FA; }\n"
        .ascii  "a { color: #0969DA; }\n"
        .ascii  ".s1 { color: #9B2393; } .s2 { color: #3900A0; } .s3 { color: #C41A16; }\n"
        .ascii  ".s4 { color: #1C00CF; } .s5 { color: #5D6C79; } .s6 { color: #643820; }\n"
        .ascii  ".s7 { color: #326D74; } .s8 { color: #0B4F79; } .s9 { color: #0B4F79; }\n"
        .ascii  ".s10 { color: #0E0EFF; }\n"
        .byte   0

l_css_dark:
        .ascii  "body { color: #F0F6FC; }\n"
        .ascii  "th, td, td.bq, td.hr { border-color: #3D444D; }\n"
        .ascii  "td.bq, .img, del { color: #9198A1; }\n"
        .ascii  "code { background-color: #2F353D; }\n"
        .ascii  "td.cb, pre, pre code { background-color: #151B23; }\n"
        .ascii  "a { color: #4493F8; }\n"
        .ascii  ".s1 { color: #FF7AB2; } .s2 { color: #DABAFF; } .s3 { color: #FF8170; }\n"
        .ascii  ".s4 { color: #D9C97C; } .s5 { color: #7F8C98; } .s6 { color: #FD8F3F; }\n"
        .ascii  ".s7 { color: #67B7A4; } .s8 { color: #6BDFFF; } .s9 { color: #6BDFFF; }\n"
        .ascii  ".s10 { color: #6699FF; }\n"
        .byte   0

l_css_tail:
        .asciz  "</style></head><body>\n"

        .subsections_via_symbols
