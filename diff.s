// diff.s — turns `git diff -U100000` output into the inline whole-file view.
//
// Pass 1 (_diff_build, pure byte work):
//   every diff line becomes   "  12   13   content\n"   (old no, new no, marker)
//   plus three side tables:
//     spans: {start,end,colorIndex}  gutter, +/- markers, syntax tokens
//     lines: {start,end,kind}        kind 0 context, 1 added, 2 removed, 3 @@
//   Syntax state is tracked separately for the old and the new version, so a
//   "/*" on a removed line can't turn the added lines below into a comment.
//
// Pass 2 (_diff_attributed, Cocoa):
//   builds an NSMutableAttributedString, converts byte offsets to UTF-16
//   offsets (u16_map), paints runs of added/removed lines with full-width
//   NSTextBlock backgrounds and colors every span.

        .include "macros.inc"
        .include "theme.inc"
        .text

// --------------------------------------------------------------------
// u64 diff_build(const u8 *diff, u64 n, const void *lang,
//                buf *text, buf *spans, buf *lines)
// returns 0 ok, 1 binary file, 2 no hunks (nothing textual), 3 too large
        .globl  _diff_build
        .p2align 2
_diff_build:
        ENTER   80
        // locals: [0] state_new  [8] state_old  [16..39] scratch spans buf
        //         [40] line end  [48] kind  [56] content ptr  [64] line start (text)
        //         [72] content start (text)
        stp     xzr, xzr, [sp]
        stp     xzr, xzr, [sp, #16]
        str     xzr, [sp, #32]
        mov     x19, x0                         // p
        add     x20, x0, x1                     // end
        mov     x21, x2                         // lang
        mov     x22, x3                         // text
        mov     x23, x4                         // spans
        mov     x24, x5                         // lines
        mov     x0, #3
        lsr     x9, x1, #23                     // > 8 MB of diff: too large
        cbnz    x9, Ldb_ret

Ldb_find:                                       // skip the header up to the first @@
        cmp     x19, x20
        b.hs    Ldb_nohunk
        sub     x9, x20, x19
        cmp     x9, #2
        b.lo    1f
        ldrh    w0, [x19]
        mov     w1, #0x4040                     // "@@"
        cmp     w0, w1
        b.eq    Ldb_found
        cmp     x9, #12
        b.lo    1f
        mov     x0, x19
        CSTR    x1, "Binary files"
        mov     x2, #12
        bl      _memcmp
        cbz     w0, Ldb_binary
1:      mov     x0, x19
        mov     w1, #10
        sub     x2, x20, x19
        bl      _memchr
        cbz     x0, Ldb_nohunk
        add     x19, x0, #1
        b       Ldb_find
Ldb_binary:
        mov     x0, #1
        b       Ldb_ret
Ldb_nohunk:
        mov     x0, #2
        b       Ldb_ret

Ldb_found:
        // gutter width W = digits(number of diff lines), at least 3
        mov     x0, x19
        mov     x1, #1
1:      cmp     x0, x20
        b.hs    2f
        ldrb    w2, [x0], #1
        cmp     w2, #10
        cinc    x1, x1, eq
        b       1b
2:      mov     x25, #1
        mov     x2, #10
3:      cmp     x1, x2
        b.lo    4f
        add     x25, x25, #1
        add     x2, x2, x2, lsl #2              // x2 *= 10
        lsl     x2, x2, #1
        b       3b
4:      cmp     x25, #3
        mov     x9, #3
        csel    x25, x9, x25, lo
        lsl     x0, x25, #1
        add     x0, x0, #4                      // gutter = W + 1 + W + 1 + marker + space
        STORE   x0, _g_gutter_chars
        mov     x26, #0                         // old line number
        mov     x27, #0                         // new line number
        mov     x28, #1                         // still at the first hunk

Ldb_line:
        cmp     x19, x20
        b.hs    Ldb_done
        mov     x0, x19
        mov     w1, #10
        sub     x2, x20, x19
        bl      _memchr
        cbnz    x0, 1f
        mov     x0, x20
1:      str     x0, [sp, #40]                   // line end
        cmp     x0, x19
        b.eq    Ldb_ctx_empty
        ldrb    w0, [x19]
        cmp     w0, #' '
        b.eq    Ldb_ctx
        cmp     w0, #'+'
        b.eq    Ldb_add
        cmp     w0, #'-'
        b.eq    Ldb_del
        cmp     w0, #'@'
        b.eq    Ldb_hunk
        cmp     w0, #'\\'
        b.eq    Ldb_next                        // "\ No newline at end of file"
        b       Ldb_done                        // anything else ends this file's diff
Ldb_ctx:
        mov     x10, #0
        add     x11, x19, #1
        b       Ldb_emit
Ldb_add:
        mov     x10, #1
        add     x11, x19, #1
        b       Ldb_emit
Ldb_del:
        mov     x10, #2
        add     x11, x19, #1
        b       Ldb_emit
Ldb_ctx_empty:
        mov     x10, #0
        mov     x11, x19

Ldb_emit:
        str     x10, [sp, #48]
        str     x11, [sp, #56]
        ldr     x9, [x22, #8]
        str     x9, [sp, #64]                   // line start in text
        // ---- gutter: "old new ± "
        cmp     x10, #1
        b.eq    1f
        mov     x0, x22
        mov     x1, x26
        mov     x2, x25
        bl      _buf_put_dec_pad
        b       2f
1:      mov     x0, x22
        mov     x1, x25
        bl      _buf_put_spaces
2:      mov     x0, x22
        mov     w1, #' '
        bl      _buf_putc
        ldr     x10, [sp, #48]
        cmp     x10, #2
        b.eq    3f
        mov     x0, x22
        mov     x1, x27
        mov     x2, x25
        bl      _buf_put_dec_pad
        b       4f
3:      mov     x0, x22
        mov     x1, x25
        bl      _buf_put_spaces
4:      mov     x0, x22
        mov     w1, #' '
        bl      _buf_putc
        ldr     x10, [sp, #48]
        mov     w1, #' '
        mov     w9, #'+'
        cmp     x10, #1
        csel    w1, w9, w1, eq
        mov     w9, #'-'
        cmp     x10, #2
        csel    w1, w9, w1, eq
        mov     x0, x22
        bl      _buf_putc
        mov     x0, x22
        mov     w1, #' '
        bl      _buf_putc
        // ---- spans for the numbers and the marker
        ldr     x1, [sp, #64]
        lsl     x2, x25, #1
        add     x2, x2, #1
        add     x2, x1, x2
        mov     x0, x23
        mov     w3, #COL_GUTTER
        bl      _buf_put_span
        ldr     x10, [sp, #48]
        cbz     x10, 5f
        ldr     x1, [sp, #64]
        lsl     x9, x25, #1
        add     x9, x9, #2
        add     x1, x1, x9
        add     x2, x1, #1
        mov     w3, #COL_ADD_MARK
        mov     w9, #COL_DEL_MARK
        cmp     x10, #1
        csel    w3, w3, w9, eq
        mov     x0, x23
        bl      _buf_put_span
5:      ldr     x10, [sp, #48]                  // advance line numbers
        cmp     x10, #1
        b.eq    6f
        add     x26, x26, #1
6:      cmp     x10, #2
        b.eq    7f
        add     x27, x27, #1
7:      // ---- the content itself (valid UTF-8, no CR)
        ldr     x9, [x22, #8]
        str     x9, [sp, #72]
        ldr     x1, [sp, #56]
        ldr     x2, [sp, #40]
        sub     x2, x2, x1
        mov     x0, x22
        bl      _buf_put_clean
        // ---- syntax colors
        cbz     x21, Ltok_done
        ldr     x10, [sp, #48]
        cmp     x10, #2
        b.eq    Ltok_old
        ldp     x11, x12, [sp]                  // state_new, state_old
        cmp     x11, x12
        cset    x13, eq
        str     x13, [sp, #56]                  // states equal? (content ptr no longer needed)
        mov     x0, x21
        ldr     x1, [x22]
        ldr     x2, [sp, #72]
        ldr     x3, [x22, #8]
        mov     x4, sp                          // &state_new
        mov     x5, x23
        bl      _syn_line
        ldr     x10, [sp, #48]
        cbnz    x10, Ltok_done                  // added line: new side only
        ldr     x13, [sp, #56]
        cbz     x13, 8f
        ldr     x11, [sp]                       // context line, same state: copy it
        str     x11, [sp, #8]
        b       Ltok_done
8:      add     x0, sp, #16                     // states differ: run old side too,
        bl      _buf_clear                      // discarding its spans
        mov     x0, x21
        ldr     x1, [x22]
        ldr     x2, [sp, #72]
        ldr     x3, [x22, #8]
        add     x4, sp, #8
        add     x5, sp, #16
        bl      _syn_line
        b       Ltok_done
Ltok_old:
        mov     x0, x21
        ldr     x1, [x22]
        ldr     x2, [sp, #72]
        ldr     x3, [x22, #8]
        add     x4, sp, #8                      // &state_old
        mov     x5, x23
        bl      _syn_line
Ltok_done:
        mov     x0, x22
        mov     w1, #10
        bl      _buf_putc
        mov     x0, x24                         // line record {start, end, kind}
        ldr     x1, [sp, #64]
        ldr     x2, [x22, #8]
        ldr     x3, [sp, #48]
        bl      _buf_put_span
Ldb_next:
        ldr     x19, [sp, #40]
        add     x19, x19, #1
        b       Ldb_line

Ldb_hunk:                                       // "@@ -a,b +c,d @@ ..."
        ldr     x12, [sp, #40]
        mov     x9, x19
1:      cmp     x9, x12
        b.hs    Ldb_next
        ldrb    w15, [x9], #1
        cmp     w15, #'-'
        b.ne    1b
        bl      Lparse_num
        mov     x26, x13
2:      cmp     x9, x12
        b.hs    Ldb_next
        ldrb    w15, [x9], #1
        cmp     w15, #'+'
        b.ne    2b
        bl      Lparse_num
        mov     x27, x13
        cbnz    x28, 3f
        // later hunks (files > 100k lines): show the @@ line as a separator
        ldr     x9, [x22, #8]
        str     x9, [sp, #64]
        lsl     x1, x25, #1
        add     x1, x1, #4
        mov     x0, x22
        bl      _buf_put_spaces
        ldr     x9, [x22, #8]
        str     x9, [sp, #72]
        mov     x0, x22
        mov     x1, x19
        ldr     x2, [sp, #40]
        sub     x2, x2, x19
        bl      _buf_put_clean
        mov     x0, x23
        ldr     x1, [sp, #72]
        ldr     x2, [x22, #8]
        mov     w3, #COL_HUNK
        bl      _buf_put_span
        mov     x0, x22
        mov     w1, #10
        bl      _buf_putc
        mov     x0, x24
        ldr     x1, [sp, #64]
        ldr     x2, [x22, #8]
        mov     w3, #3
        bl      _buf_put_span
3:      mov     x28, #0
        b       Ldb_next

Ldb_done:
        add     x0, sp, #16
        bl      _buf_free
        mov     x0, #0
Ldb_ret:
        LEAVE

// internal: x9 = cursor, x12 = end  ->  x13 = decimal value, x9 past the digits
Lparse_num:
        mov     x13, #0
        mov     x14, #10
1:      cmp     x9, x12
        b.hs    2f
        ldrb    w15, [x9]
        sub     w15, w15, #'0'
        cmp     w15, #9
        b.hi    2f
        madd    x13, x13, x14, x15
        add     x9, x9, #1
        b       1b
2:      ret

// --------------------------------------------------------------------
// NSMutableParagraphStyle *code_style(u64 indent_chars)
// Monospace-friendly paragraph: 4-column tabs, wrapped lines indented past
// the gutter. (autoreleased)
        .globl  _code_style
        .p2align 2
_code_style:
        ENTER
        mov     x19, x0
        CLS     x0, NSMutableParagraphStyle
        MSG     "new"
        MSG     "autorelease"
        mov     x20, x0
        CLS     x0, NSArray
        MSG     "array"
        mov     x2, x0
        mov     x0, x20
        MSG     "setTabStops:"
        ADDR    x9, _g_char_w
        ldr     d0, [x9]
        fmov    d1, #4.0
        fmul    d0, d0, d1
        mov     x0, x20
        MSG     "setDefaultTabInterval:"
        ADDR    x9, _g_char_w
        ldr     d0, [x9]
        ucvtf   d1, x19
        fmul    d0, d0, d1
        mov     x0, x20
        MSG     "setHeadIndent:"
        mov     x0, x20
        LEAVE

// NSParagraphStyle *block_style(NSParagraphStyle *base, u64 kind)
// Copy of base whose paragraphs sit in a full-width colored NSTextBlock.
        .p2align 2
_block_style:
        ENTER
        mov     x19, x0
        mov     x20, x1
        CLS     x0, NSTextBlock
        MSG     "new"
        MSG     "autorelease"
        mov     x21, x0
        ADDR    x9, _g_colors
        mov     x10, #COL_ADD_BG
        mov     x11, #COL_DEL_BG
        cmp     x20, #1
        csel    x10, x10, x11, eq
        ldr     x2, [x9, x10, lsl #3]
        mov     x0, x21
        MSG     "setBackgroundColor:"
        FLOAT   d0, 100
        mov     x2, #1                          // NSTextBlockPercentageValueType
        mov     x3, #0                          // NSTextBlockWidth
        mov     x0, x21
        MSG     "setValue:type:forDimension:"
        mov     x0, x19
        MSG     "mutableCopy"
        MSG     "autorelease"
        mov     x22, x0
        CLS     x0, NSArray
        mov     x2, x21
        MSG     "arrayWithObject:"
        mov     x2, x0
        mov     x0, x22
        MSG     "setTextBlocks:"
        mov     x0, x22
        LEAVE

// --------------------------------------------------------------------
// NSAttributedString *diff_attributed(const buf *text, const buf *spans, const buf *lines)
        .globl  _diff_attributed
        .p2align 2
_diff_attributed:
        ENTER   64
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        ldr     x0, [x19, #8]                   // byte -> UTF-16 offset map
        add     x0, x0, #1
        lsl     x0, x0, #2
        bl      _malloc
        mov     x22, x0
        ldp     x0, x1, [x19]
        mov     x2, x22
        bl      _u16_map
        mov     x9, #-1
        STORE   x9, _g_first_change
        CLS     x0, NSString
        MSG     "alloc"
        ldp     x2, x3, [x19]
        mov     x4, #4                          // NSUTF8StringEncoding
        MSG     "initWithBytes:length:encoding:"
        mov     x23, x0
        cbnz    x23, 1f
        NSSTR   x23, ""
1:      LOAD    x0, _g_gutter_chars
        bl      _code_style
        mov     x24, x0
        // base attributes { font, color, paragraph style }
        LOAD    x0, _g_mono_font
        str     x0, [sp, #0]
        ADDR    x9, _g_colors
        ldr     x0, [x9, #(COL_TEXT * 8)]
        str     x0, [sp, #8]
        str     x24, [sp, #16]
        EXTERN  x0, _NSFontAttributeName
        str     x0, [sp, #24]
        EXTERN  x0, _NSForegroundColorAttributeName
        str     x0, [sp, #32]
        EXTERN  x0, _NSParagraphStyleAttributeName
        str     x0, [sp, #40]
        CLS     x0, NSDictionary
        mov     x2, sp
        add     x3, sp, #24
        mov     x4, #3
        MSG     "dictionaryWithObjects:forKeys:count:"
        mov     x25, x0
        CLS     x0, NSMutableAttributedString
        MSG     "alloc"
        mov     x2, x23
        mov     x3, x25
        MSG     "initWithString:attributes:"
        mov     x25, x0
        MSGTO   x23, "release"
        MSGTO   x25, "beginEditing"

        // ---- runs of added / removed lines get a colored block
        ldp     x26, x27, [x21]
        add     x27, x26, x27
Lda_bg:
        cmp     x26, x27
        b.hs    Lda_bg_done
        ldr     w9, [x26, #8]
        cmp     w9, #1
        b.eq    1f
        cmp     w9, #2
        b.eq    1f
        add     x26, x26, #16
        b       Lda_bg
1:      mov     w28, w9                         // kind of this run
        ldr     w19, [x26]                      // run start
2:      ldr     w9, [x26, #4]
        str     x9, [sp, #48]                   // run end so far
        add     x26, x26, #16
        cmp     x26, x27
        b.hs    3f
        ldr     w9, [x26, #8]
        cmp     w9, w28
        b.eq    2b
3:      mov     x0, x24
        mov     x1, x28
        bl      _block_style
        mov     x3, x0
        ldr     w9, [x22, x19, lsl #2]
        ldr     x10, [sp, #48]
        ldr     w10, [x22, x10, lsl #2]
        LOAD    x11, _g_first_change            // remember where the first change is
        cmn     x11, #1
        b.ne    4f
        STORE   x9, _g_first_change
4:      mov     x4, x9
        sub     x5, x10, x9
        EXTERN  x2, _NSParagraphStyleAttributeName
        mov     x0, x25
        MSG     "addAttribute:value:range:"
        b       Lda_bg
Lda_bg_done:

        // ---- foreground colors for every span
        ldp     x26, x27, [x20]
        add     x27, x26, x27
        ADDR    x28, _g_colors
Lda_sp:
        cmp     x26, x27
        b.hs    Lda_sp_done
        ldp     w9, w10, [x26]
        ldr     w11, [x26, #8]
        add     x26, x26, #16
        cmp     w9, w10
        b.hs    Lda_sp
        cmp     w11, #COL_COUNT
        b.hs    Lda_sp
        ldr     w9, [x22, x9, lsl #2]
        ldr     w10, [x22, x10, lsl #2]
        mov     x4, x9
        sub     x5, x10, x9
        ldr     x3, [x28, x11, lsl #3]
        EXTERN  x2, _NSForegroundColorAttributeName
        mov     x0, x25
        MSG     "addAttribute:value:range:"
        b       Lda_sp
Lda_sp_done:
        MSGTO   x25, "endEditing"
        mov     x0, x22
        bl      _free
        MSGTO   x25, "autorelease"
        LEAVE

// ==================================================================== data
        .data
        .p2align 3
        .globl  _g_gutter_chars
_g_gutter_chars: .quad 12
        .globl  _g_first_change
_g_first_change: .quad -1                       // UTF-16 offset of the first +/- line

        .subsections_via_symbols
