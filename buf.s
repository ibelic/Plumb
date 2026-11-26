// buf.s — growable byte buffers and small UTF-8 helpers (pure C ABI, no ObjC).
//
// A buffer is a 24-byte struct, zero-initialised = empty:
//
//      struct buf { u8 *ptr; u64 len; u64 cap; };
//
// The capacity always leaves room for one extra byte, so _buf_terminate can
// NUL-terminate without reallocating. Never append a buffer's own bytes to
// itself (the source could move when the buffer grows).
//
// A "span" (used by the syntax highlighter and diff renderer) is 16 bytes:
//
//      struct span { u32 start; u32 end; u32 cls; u32 pad; };
//
// start/end are byte offsets (end exclusive).

        .include "macros.inc"
        .text

// --------------------------------------------------------------------
// u8 *buf_reserve(buf *b, u64 extra)  ->  write pointer (ptr + len)
        .globl  _buf_reserve
        .p2align 2
_buf_reserve:
        ldp     x2, x3, [x0]                    // ptr, len
        ldr     x4, [x0, #16]                   // cap
        add     x5, x3, x1
        add     x5, x5, #1                      // needed = len + extra + 1
        cmp     x5, x4
        b.hi    1f
        add     x0, x2, x3
        ret
1:      stp     x29, x30, [sp, #-32]!
        mov     x29, sp
        stp     x19, x20, [sp, #16]
        mov     x19, x0
        lsl     x4, x4, #1                      // grow to max(cap*2, needed, 256)
        cmp     x4, x5
        csel    x4, x4, x5, hs
        mov     x6, #256
        cmp     x4, x6
        csel    x20, x4, x6, hs
        mov     x0, x2
        mov     x1, x20
        bl      _realloc
        cbz     x0, 2f
        str     x0, [x19]
        str     x20, [x19, #16]
        ldr     x3, [x19, #8]
        add     x0, x0, x3
        ldp     x19, x20, [sp, #16]
        ldp     x29, x30, [sp], #32
        ret
2:      bl      _abort

// --------------------------------------------------------------------
// void buf_putc(buf *b, u8 c)
        .globl  _buf_putc
        .p2align 2
_buf_putc:
        ldp     x2, x3, [x0]
        ldr     x4, [x0, #16]
        add     x5, x3, #2
        cmp     x5, x4
        b.hi    1f
        strb    w1, [x2, x3]                    // fast path: room available
        add     x3, x3, #1
        str     x3, [x0, #8]
        ret
1:      stp     x29, x30, [sp, #-32]!
        mov     x29, sp
        stp     x19, x20, [sp, #16]
        mov     x19, x0
        mov     w20, w1
        mov     x1, #1
        bl      _buf_reserve
        strb    w20, [x0]
        ldr     x3, [x19, #8]
        add     x3, x3, #1
        str     x3, [x19, #8]
        ldp     x19, x20, [sp, #16]
        ldp     x29, x30, [sp], #32
        ret

// --------------------------------------------------------------------
// void buf_put(buf *b, const void *src, u64 n)
        .globl  _buf_put
        .p2align 2
_buf_put:
        cbz     x2, 9f
        stp     x29, x30, [sp, #-48]!
        mov     x29, sp
        stp     x19, x20, [sp, #16]
        str     x21, [sp, #32]
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        mov     x1, x2
        bl      _buf_reserve
        mov     x1, x20
        mov     x2, x21
        bl      _memcpy
        ldr     x3, [x19, #8]
        add     x3, x3, x21
        str     x3, [x19, #8]
        ldr     x21, [sp, #32]
        ldp     x19, x20, [sp, #16]
        ldp     x29, x30, [sp], #48
9:      ret

// --------------------------------------------------------------------
// void buf_puts(buf *b, const char *s)
        .globl  _buf_puts
        .p2align 2
_buf_puts:
        stp     x29, x30, [sp, #-32]!
        mov     x29, sp
        stp     x19, x20, [sp, #16]
        mov     x19, x0
        mov     x20, x1
        mov     x0, x1
        bl      _strlen
        mov     x2, x0
        mov     x0, x19
        mov     x1, x20
        ldp     x19, x20, [sp, #16]
        ldp     x29, x30, [sp], #32
        b       _buf_put

// --------------------------------------------------------------------
// void buf_put_html(buf *b, const u8 *src, u64 n)   escapes & < > "
        .globl  _buf_put_html
        .p2align 2
_buf_put_html:
        cbz     x2, Lph_ret
        stp     x29, x30, [sp, #-48]!
        mov     x29, sp
        stp     x19, x20, [sp, #16]
        str     x21, [sp, #32]
        mov     x19, x0
        mov     x20, x1
        mov     x21, x2
        lsl     x1, x2, #3                      // worst case: 6 bytes per input byte
        bl      _buf_reserve                    // x0 = write pointer
Lph_loop:
        cbz     x21, Lph_done
        ldrb    w4, [x20], #1
        sub     x21, x21, #1
        cmp     w4, #'&'
        b.eq    Lph_amp
        cmp     w4, #'<'
        b.eq    Lph_lt
        cmp     w4, #'>'
        b.eq    Lph_gt
        cmp     w4, #'"'
        b.eq    Lph_quot
        strb    w4, [x0], #1
        b       Lph_loop
Lph_amp:
        ADDR    x6, l_ent_amp
        b       Lph_copy
Lph_lt: ADDR    x6, l_ent_lt
        b       Lph_copy
Lph_gt: ADDR    x6, l_ent_gt
        b       Lph_copy
Lph_quot:
        ADDR    x6, l_ent_quot
Lph_copy:
        ldrb    w7, [x6], #1
        cbz     w7, Lph_loop
        strb    w7, [x0], #1
        b       Lph_copy
Lph_done:
        ldr     x5, [x19]
        sub     x0, x0, x5
        str     x0, [x19, #8]
        ldr     x21, [sp, #32]
        ldp     x19, x20, [sp, #16]
        ldp     x29, x30, [sp], #48
Lph_ret:
        ret

// --------------------------------------------------------------------
// void buf_put_dec(buf *b, u64 n)
        .globl  _buf_put_dec
        .p2align 2
_buf_put_dec:
        mov     x2, #0
        b       _buf_put_dec_pad

// void buf_put_dec_pad(buf *b, u64 n, u64 width)   right-aligned with spaces
        .globl  _buf_put_dec_pad
        .p2align 2
_buf_put_dec_pad:
        ENTER   32
        mov     x19, x0
        mov     x20, x2                         // width
        add     x21, sp, #32                    // end of digit scratch
        mov     x22, x21
        mov     x10, #10
1:      udiv    x5, x1, x10
        msub    x6, x5, x10, x1
        add     w6, w6, #'0'
        strb    w6, [x22, #-1]!
        mov     x1, x5
        cbnz    x1, 1b
        sub     x23, x21, x22                   // digit count
        subs    x1, x20, x23
        b.ls    2f
        mov     x0, x19
        bl      _buf_put_spaces
2:      mov     x0, x19
        mov     x1, x22
        mov     x2, x23
        bl      _buf_put
        LEAVE

// --------------------------------------------------------------------
// void buf_put_spaces(buf *b, u64 n)
        .globl  _buf_put_spaces
        .p2align 2
_buf_put_spaces:
        cbz     x1, 9f
        stp     x29, x30, [sp, #-32]!
        mov     x29, sp
        stp     x19, x20, [sp, #16]
        mov     x19, x0
        mov     x20, x1
        bl      _buf_reserve
        mov     w1, #' '
        mov     x2, x20
        bl      _memset
        ldr     x3, [x19, #8]
        add     x3, x3, x20
        str     x3, [x19, #8]
        ldp     x19, x20, [sp, #16]
        ldp     x29, x30, [sp], #32
9:      ret

// --------------------------------------------------------------------
// void buf_put_span(buf *b, u32 start, u32 end, u32 cls)
        .globl  _buf_put_span
        .p2align 2
_buf_put_span:
        stp     x29, x30, [sp, #-48]!
        mov     x29, sp
        stp     x19, x20, [sp, #16]
        stp     x21, x22, [sp, #32]
        mov     x19, x0
        mov     w20, w1
        mov     w21, w2
        mov     w22, w3
        mov     x1, #16
        bl      _buf_reserve
        stp     w20, w21, [x0]
        stp     w22, wzr, [x0, #8]
        ldr     x3, [x19, #8]
        add     x3, x3, #16
        str     x3, [x19, #8]
        ldp     x21, x22, [sp, #32]
        ldp     x19, x20, [sp, #16]
        ldp     x29, x30, [sp], #48
        ret

// --------------------------------------------------------------------
// void buf_clear(buf *b)          len = 0, keeps memory
        .globl  _buf_clear
        .p2align 2
_buf_clear:
        str     xzr, [x0, #8]
        ret

// void buf_free(buf *b)           frees memory, buffer becomes empty
        .globl  _buf_free
        .p2align 2
_buf_free:
        stp     x29, x30, [sp, #-32]!
        mov     x29, sp
        str     x19, [sp, #16]
        mov     x19, x0
        ldr     x0, [x0]
        bl      _free
        stp     xzr, xzr, [x19]
        str     xzr, [x19, #16]
        ldr     x19, [sp, #16]
        ldp     x29, x30, [sp], #32
        ret

// const char *buf_terminate(buf *b)   writes NUL after the data (not counted)
        .globl  _buf_terminate
        .p2align 2
_buf_terminate:
        stp     x29, x30, [sp, #-32]!
        mov     x29, sp
        str     x19, [sp, #16]
        mov     x19, x0
        mov     x1, #0
        bl      _buf_reserve
        strb    wzr, [x0]
        ldr     x0, [x19]
        ldr     x19, [sp, #16]
        ldp     x29, x30, [sp], #32
        ret

// int buf_eq(const buf *a, const buf *b)   1 if same contents
        .globl  _buf_eq
        .p2align 2
_buf_eq:
        ldr     x2, [x0, #8]
        ldr     x3, [x1, #8]
        cmp     x2, x3
        b.ne    1f
        cbz     x2, 2f
        stp     x29, x30, [sp, #-16]!
        mov     x29, sp
        ldr     x0, [x0]
        ldr     x1, [x1]
        bl      _memcmp
        cmp     w0, #0
        cset    x0, eq
        ldp     x29, x30, [sp], #16
        ret
1:      mov     x0, #0
        ret
2:      mov     x0, #1
        ret

// --------------------------------------------------------------------
// u64 utf8_len(const u8 *p, u64 remaining)
// Length (1-4) of the well-formed UTF-8 sequence at p, or 0 if invalid.
        .globl  _utf8_len
        .p2align 2
_utf8_len:
        cbz     x1, Lu8_bad
        ldrb    w2, [x0]
        cmp     w2, #0x80
        b.lo    Lu8_one
        cmp     w2, #0xC2
        b.lo    Lu8_bad
        cmp     w2, #0xE0
        b.lo    Lu8_two
        cmp     w2, #0xF0
        b.lo    Lu8_three
        cmp     w2, #0xF5
        b.lo    Lu8_four
Lu8_bad:
        mov     x0, #0
        ret
Lu8_one:
        mov     x0, #1
        ret
Lu8_two:
        cmp     x1, #2
        b.lo    Lu8_bad
        ldrb    w3, [x0, #1]
        and     w4, w3, #0xC0
        cmp     w4, #0x80
        b.ne    Lu8_bad
        mov     x0, #2
        ret
Lu8_three:
        cmp     x1, #3
        b.lo    Lu8_bad
        ldrb    w3, [x0, #1]
        mov     w5, #0x80                       // allowed range of 2nd byte
        mov     w6, #0xBF
        cmp     w2, #0xE0
        b.ne    1f
        mov     w5, #0xA0                       // no overlongs
1:      cmp     w2, #0xED
        b.ne    2f
        mov     w6, #0x9F                       // no surrogates
2:      cmp     w3, w5
        b.lo    Lu8_bad
        cmp     w3, w6
        b.hi    Lu8_bad
        ldrb    w3, [x0, #2]
        and     w4, w3, #0xC0
        cmp     w4, #0x80
        b.ne    Lu8_bad
        mov     x0, #3
        ret
Lu8_four:
        cmp     x1, #4
        b.lo    Lu8_bad
        ldrb    w3, [x0, #1]
        mov     w5, #0x80
        mov     w6, #0xBF
        cmp     w2, #0xF0
        b.ne    1f
        mov     w5, #0x90                       // no overlongs
1:      cmp     w2, #0xF4
        b.ne    2f
        mov     w6, #0x8F                       // max U+10FFFF
2:      cmp     w3, w5
        b.lo    Lu8_bad
        cmp     w3, w6
        b.hi    Lu8_bad
        ldrb    w3, [x0, #2]
        and     w4, w3, #0xC0
        cmp     w4, #0x80
        b.ne    Lu8_bad
        ldrb    w3, [x0, #3]
        and     w4, w3, #0xC0
        cmp     w4, #0x80
        b.ne    Lu8_bad
        mov     x0, #4
        ret

// --------------------------------------------------------------------
// void buf_put_clean(buf *b, const u8 *src, u64 n)
// Appends src as valid UTF-8: drops '\r', replaces invalid bytes with U+FFFD.
        .globl  _buf_put_clean
        .p2align 2
_buf_put_clean:
        ENTER
        mov     x19, x0
        mov     x20, x1                         // src
        mov     x21, x2                         // remaining
        lsl     x1, x2, #2
        bl      _buf_reserve
        mov     x22, x0                         // dst
Lpc_loop:
        cbz     x21, Lpc_done
        ldrb    w2, [x20]
        cmp     w2, #0x80
        b.hs    Lpc_multi
        add     x20, x20, #1
        sub     x21, x21, #1
        cmp     w2, #13
        b.eq    Lpc_loop
        strb    w2, [x22], #1
        b       Lpc_loop
Lpc_multi:
        mov     x0, x20
        mov     x1, x21
        bl      _utf8_len
        cbz     x0, Lpc_bad
        sub     x21, x21, x0
1:      ldrb    w2, [x20], #1
        strb    w2, [x22], #1
        subs    x0, x0, #1
        b.ne    1b
        b       Lpc_loop
Lpc_bad:
        mov     w2, #0xEF                       // U+FFFD replacement character
        strb    w2, [x22], #1
        mov     w2, #0xBF
        strb    w2, [x22], #1
        mov     w2, #0xBD
        strb    w2, [x22], #1
        add     x20, x20, #1
        sub     x21, x21, #1
        b       Lpc_loop
Lpc_done:
        ldr     x2, [x19]
        sub     x3, x22, x2
        str     x3, [x19, #8]
        LEAVE

// --------------------------------------------------------------------
// u64 u16_map(const u8 *text, u64 n, u32 *map)
// For valid UTF-8 text fills map[0..n] with the UTF-16 index of each byte
// (map[n] = total UTF-16 length, which is also returned). NSString ranges
// are in UTF-16 units, our scanners work in bytes; this bridges the two.
        .globl  _u16_map
        .p2align 2
_u16_map:
        mov     w3, #0
1:      cbz     x1, 2f
        str     w3, [x2], #4
        ldrb    w4, [x0], #1
        sub     x1, x1, #1
        and     w5, w4, #0xC0
        cmp     w5, #0x80
        b.eq    1b                              // continuation byte
        add     w3, w3, #1
        cmp     w4, #0xF0
        cinc    w3, w3, hs                      // 4-byte sequence = surrogate pair
        b       1b
2:      str     w3, [x2]
        mov     w0, w3
        ret

// ==================================================================== data
        .section __TEXT,__cstring,cstring_literals
l_ent_amp:      .asciz "&amp;"
l_ent_lt:       .asciz "&lt;"
l_ent_gt:       .asciz "&gt;"
l_ent_quot:     .asciz "&quot;"

        .subsections_via_symbols
