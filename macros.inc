// macros.inc — shared macros for Plumb (Apple Silicon / ARM64 macOS)
//
// Conventions used by every .s file in this project:
//   * Apple ARM64 ABI: integer args x0-x7, float args d0-d7 (numbered
//     independently of the integer ones), result in x0. Float structs such
//     as NSRect / NSSize are passed and returned in d0-d3.
//   * x19-x28 are callee-saved. Functions that need them use ENTER / LEAVE,
//     which keep fp, lr and x19-x28 in one 96-byte frame.
//   * Every file ends with `.subsections_via_symbols`, so each NON-temporary
//     label starts a new linker atom. Labels *inside* a function must be
//     temporary: numeric (1:, 1b, 1f) or "L"-prefixed (Lfoo_loop:).
//   * Objective-C messaging uses compile-time selector and class references
//     (exactly what clang emits for Objective-C), fixed up by the runtime at
//     launch. main.s carries the __objc_imageinfo section that enables this.

// ============================================================ addresses

.macro ADDR reg, sym                    // reg = &sym           (symbol in this image)
        adrp    \reg, \sym@PAGE
        add     \reg, \reg, \sym@PAGEOFF
.endm

.macro LOAD reg, sym                    // reg = *(u64 *)&sym   (sym 8-byte aligned)
        adrp    \reg, \sym@PAGE
        ldr     \reg, [\reg, \sym@PAGEOFF]
.endm

.macro STORE reg, sym, tmp=x16          // *(u64 *)&sym = reg
        adrp    \tmp, \sym@PAGE
        str     \reg, [\tmp, \sym@PAGEOFF]
.endm

.macro EXTERN reg, sym                  // reg = value of a data symbol in another image
        adrp    \reg, \sym@GOTPAGE      //       e.g. EXTERN x2, _NSFontAttributeName
        ldr     \reg, [\reg, \sym@GOTPAGEOFF]
        ldr     \reg, [\reg]
.endm

.macro GOTADDR reg, sym                 // reg = &sym for a symbol in another image
        adrp    \reg, \sym@GOTPAGE
        ldr     \reg, [\reg, \sym@GOTPAGEOFF]
.endm

// ============================================================ functions

// ENTER [locals]: save fp/lr/x19-x28, then reserve `locals` bytes (multiple
// of 16) addressed as [sp, #0 .. locals-1]. LEAVE restores and returns.
.macro ENTER locals=0
        stp     x29, x30, [sp, #-96]!
        stp     x19, x20, [sp, #16]
        stp     x21, x22, [sp, #32]
        stp     x23, x24, [sp, #48]
        stp     x25, x26, [sp, #64]
        stp     x27, x28, [sp, #80]
        mov     x29, sp
.if \locals
        sub     sp, sp, #\locals
.endif
.endm

.macro LEAVE
        mov     sp, x29
        ldp     x19, x20, [sp, #16]
        ldp     x21, x22, [sp, #32]
        ldp     x23, x24, [sp, #48]
        ldp     x25, x26, [sp, #64]
        ldp     x27, x28, [sp, #80]
        ldp     x29, x30, [sp], #96
        ret
.endm

// ============================================================ strings

.macro CSTR reg, text                   // reg = "text"  (C string; may be UTF-8)
        .pushsection __TEXT,__cstring,cstring_literals
l_cs\@: .asciz "\text"
        .popsection
        adrp    \reg, l_cs\@@PAGE
        add     \reg, \reg, l_cs\@@PAGEOFF
.endm

.macro NSSTR reg, text                  // reg = @"text"  (constant NSString, ASCII ONLY)
        .pushsection __TEXT,__cstring,cstring_literals
l_ns\@: .asciz "\text"
L_ne\@:
        .section __DATA,__cfstring
        .p2align 3
l_cf\@: .quad   ___CFConstantStringClassReference
        .long   1992
        .space  4
        .quad   l_ns\@
        .quad   L_ne\@ - l_ns\@ - 1
        .popsection
        adrp    \reg, l_cf\@@PAGE
        add     \reg, \reg, l_cf\@@PAGEOFF
.endm

// ============================================================ Objective-C

.macro SEL reg, name                    // reg = @selector(name)
        .pushsection __TEXT,__objc_methname,cstring_literals
l_mn\@: .asciz "\name"
        .section __DATA,__objc_selrefs,literal_pointers,no_dead_strip
        .p2align 3
l_sr\@: .quad   l_mn\@
        .popsection
        adrp    \reg, l_sr\@@PAGE
        ldr     \reg, [\reg, l_sr\@@PAGEOFF]
.endm

.macro CLS reg, name                    // reg = class object, e.g. CLS x0, NSWindow
        .pushsection __DATA,__objc_classrefs,regular,no_dead_strip
        .p2align 3
l_cr\@: .quad   _OBJC_CLASS_$_\name
        .popsection
        adrp    \reg, l_cr\@@PAGE
        ldr     \reg, [\reg, l_cr\@@PAGEOFF]
.endm

.macro MSG name                         // x0 = [x0 name ...]  args already in x2.. / d0..
        SEL     x1, "\name"
        bl      _objc_msgSend
.endm

.macro MSGTO recv, name                 // x0 = [recv name ...]
        mov     x0, \recv
        MSG     "\name"
.endm

// ============================================================ floats

.macro FLOAT dreg, imm                  // dreg = (double)imm          (clobbers x9)
        mov     x9, #\imm
        scvtf   \dreg, x9
.endm

.macro RECT rx, ry, rw, rh              // d0-d3 = NSMakeRect(...)     (clobbers x9)
        FLOAT   d0, \rx
        FLOAT   d1, \ry
        FLOAT   d2, \rw
        FLOAT   d3, \rh
.endm

.macro SIZE rw, rh                      // d0-d1 = NSMakeSize(...)     (clobbers x9)
        FLOAT   d0, \rw
        FLOAT   d1, \rh
.endm

// ============================================================ constants

// Syntax-highlight span classes (the `cls` field of a span, see buf.s).
.equ SYN_KEYWORD,  1                    // if, return, class, SELECT ...
.equ SYN_TYPE,     2                    // Capitalized identifiers, registers
.equ SYN_STRING,   3                    // "..." '...' `...`
.equ SYN_NUMBER,   4                    // 42  0x1F  3.14  #12
.equ SYN_COMMENT,  5                    // // ...  /* ... */  # ...
.equ SYN_PREPROC,  6                    // #include  @Annotation  .directive
.equ SYN_FUNC,     7                    // name(   label:
.equ SYN_KEY,      8                    // JSON / YAML / CSS keys
.equ SYN_HEADING,  9                    // Markdown headings, INI sections
.equ SYN_LINK,    10                    // Markdown links
.equ SYN_NCLASSES, 11
