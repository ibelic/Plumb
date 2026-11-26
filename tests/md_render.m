// md_render.m — test-only: render Markdown through md_to_html and AppKit's
// HTML importer into an offscreen NSTextView, and save a PNG.
//   md_render in.md out.png [dark]
#import <Cocoa/Cocoa.h>
#include <stdint.h>
typedef struct { uint8_t *ptr; uint64_t len, cap; } buf;
void md_to_html(const uint8_t *src, uint64_t len, buf *out, uint64_t dark);
__attribute__((weak)) const void *syn_lang_for_name(const uint8_t *n, uint64_t l) { return 0; }
__attribute__((weak)) void syn_line(const void *a, const uint8_t *t, uint64_t s, uint64_t e, uint64_t *st, buf *sp) {}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc < 3) { fprintf(stderr, "usage: md_render in.md out.png [dark]\n"); return 2; }
        BOOL dark = argc > 3;
        [NSApplication sharedApplication];
        NSAppearance *app = [NSAppearance appearanceNamed:dark ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
        NSApp.appearance = app;
        NSData *md = [NSData dataWithContentsOfFile:@(argv[1])];
        buf b = {0};
        NSData *html;
        if ([@(argv[1]) hasSuffix:@".html"]) html = md;     // raw HTML experiments
        else {
            md_to_html(md.bytes, md.length, &b, dark);
            html = [NSData dataWithBytes:b.ptr length:b.len];
        }
        NSDate *t0 = [NSDate date];
        NSAttributedString *as = [[NSAttributedString alloc] initWithHTML:html documentAttributes:NULL];
        fprintf(stderr, "import: %.0f ms, %lu chars\n", -[t0 timeIntervalSinceNow] * 1000, (unsigned long)as.length);
        NSRect r = NSMakeRect(0, 0, 800, 2400);
        NSWindow *w = [[NSWindow alloc] initWithContentRect:r styleMask:NSWindowStyleMaskBorderless
                                                    backing:NSBackingStoreBuffered defer:NO];
        w.appearance = app;
        NSTextView *tv = [[NSTextView alloc] initWithFrame:r];
        [tv layoutManager];
        tv.textContainerInset = NSMakeSize(16, 16);
        tv.drawsBackground = YES;
        tv.backgroundColor = NSColor.textBackgroundColor;
        [tv.textStorage setAttributedString:as];
        w.contentView = tv;
        [tv.layoutManager ensureLayoutForTextContainer:tv.textContainer];
        NSRect used = [tv.layoutManager usedRectForTextContainer:tv.textContainer];
        NSRect shot = NSMakeRect(0, 0, 800, MIN(2400, used.size.height + 40));
        NSBitmapImageRep *rep = [tv bitmapImageRepForCachingDisplayInRect:shot];
        [tv cacheDisplayInRect:shot toBitmapImageRep:rep];
        [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:@(argv[2]) atomically:YES];
        printf("wrote %s (%.0f px tall)\n", argv[2], shot.size.height);
    }
    return 0;
}
