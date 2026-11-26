// make_icon.m — draws Plumb's app icon and writes AppIcon.icns (+ a 1024 px PNG).
//
//   clang -fobjc-arc -framework AppKit icon/make_icon.m -o /tmp/make_icon && /tmp/make_icon icon
//
// A dark "silicon" tile (macOS icon grid: 824 of 1024, continuous corners)
// with faint circuit traces, and a git graph drawn like PCB traces: a teal
// trunk, an orange branch that leaves at 45°, makes one commit and merges
// back, round pads for the commits. Every size is drawn from vectors, so
// the small ones stay sharp.
#import <AppKit/AppKit.h>

static NSColor *rgb(int hex, CGFloat a) {
    return [NSColor colorWithSRGBRed:((hex >> 16) & 255) / 255.0 green:((hex >> 8) & 255) / 255.0
                                blue:(hex & 255) / 255.0 alpha:a];
}

// Draw in a 1024 × 1024 space (y up).
static void draw_icon(void) {
    NSRect tile = NSMakeRect(100, 100, 824, 824);
    NSBezierPath *shape = [NSBezierPath bezierPathWithRoundedRect:tile xRadius:185 yRadius:185];

    // the tile's drop shadow
    [NSGraphicsContext saveGraphicsState];
    NSShadow *sh = [NSShadow new];
    sh.shadowOffset = NSMakeSize(0, -12);
    sh.shadowBlurRadius = 28;
    sh.shadowColor = [NSColor colorWithWhite:0 alpha:0.45];
    [sh set];
    [rgb(0x0B1020, 1) setFill];
    [shape fill];
    [NSGraphicsContext restoreGraphicsState];

    // the tile: deep navy, lighter towards the top
    [NSGraphicsContext saveGraphicsState];
    [shape addClip];
    NSGradient *bg = [[NSGradient alloc] initWithColors:@[ rgb(0x0A0F24, 1), rgb(0x141E46, 1), rgb(0x263F86, 1) ]];
    [bg drawInRect:tile angle:90];

    // a soft light from the top left
    NSGradient *glow = [[NSGradient alloc] initWithStartingColor:[NSColor colorWithWhite:1 alpha:0.07]
                                                     endingColor:[NSColor colorWithWhite:1 alpha:0]];
    [glow drawFromCenter:NSMakePoint(300, 860) radius:0 toCenter:NSMakePoint(300, 860) radius:620 options:0];

    // faint circuit traces in the background
    NSBezierPath *traces = [NSBezierPath bezierPath];
    traces.lineWidth = 6;
    traces.lineCapStyle = NSLineCapStyleRound;
    traces.lineJoinStyle = NSLineJoinStyleRound;
    CGFloat pts[][6] = {   // x0 y0  x1 y1  x2 y2   (two segments, the second at 45°)
        { 160, 250, 260, 250, 330, 180 },
        { 160, 420, 250, 420, 300, 470 },
        { 760, 220, 760, 300, 840, 380 },
        { 870, 610, 790, 610, 740, 660 },
        { 690, 860, 690, 790, 760, 720 },
        { 200, 820, 270, 750, 270, 690 },
    };
    for (int i = 0; i < 6; i++) {
        [traces moveToPoint:NSMakePoint(pts[i][0], pts[i][1])];
        [traces lineToPoint:NSMakePoint(pts[i][2], pts[i][3])];
        [traces lineToPoint:NSMakePoint(pts[i][4], pts[i][5])];
    }
    [[NSColor colorWithWhite:1 alpha:0.07] setStroke];
    [traces stroke];
    for (int i = 0; i < 6; i++) {   // little vias at the ends
        NSRect r = NSMakeRect(pts[i][4] - 13, pts[i][5] - 13, 26, 26);
        NSBezierPath *via = [NSBezierPath bezierPathWithOvalInRect:r];
        via.lineWidth = 6;
        [via stroke];
    }

    // a thin bright rim at the top edge
    [NSGraphicsContext restoreGraphicsState];
    [NSGraphicsContext saveGraphicsState];
    NSBezierPath *rim = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(tile, 2, 2) xRadius:183 yRadius:183];
    rim.lineWidth = 4;
    NSGradient *rimg = [[NSGradient alloc] initWithStartingColor:[NSColor colorWithWhite:1 alpha:0.0]
                                                     endingColor:[NSColor colorWithWhite:1 alpha:0.22]];
    [rim addClip];
    [shape addClip];
    [rimg drawInRect:tile angle:90];
    [NSGraphicsContext restoreGraphicsState];

    // the git graph
    NSColor *teal = rgb(0x2DD4BF, 1), *orange = rgb(0xFB923C, 1);
    CGFloat w = 46;
    NSBezierPath *trunk = [NSBezierPath bezierPath];
    [trunk moveToPoint:NSMakePoint(436, 168)];
    [trunk lineToPoint:NSMakePoint(436, 856)];
    NSBezierPath *branch = [NSBezierPath bezierPath];   // out at 45°, up its own lane, back at 45°
    [branch moveToPoint:NSMakePoint(436, 280)];
    [branch lineToPoint:NSMakePoint(596, 440)];
    [branch lineToPoint:NSMakePoint(596, 584)];
    [branch lineToPoint:NSMakePoint(436, 744)];
    for (NSBezierPath *p in @[ trunk, branch ]) {
        p.lineWidth = w;
        p.lineCapStyle = NSLineCapStyleRound;
        p.lineJoinStyle = NSLineJoinStyleRound;
    }

    [NSGraphicsContext saveGraphicsState];   // neon glow under the lines
    NSShadow *g1 = [NSShadow new];
    g1.shadowBlurRadius = 36;
    g1.shadowOffset = NSZeroSize;
    g1.shadowColor = [orange colorWithAlphaComponent:0.75];
    [g1 set];
    [orange setStroke];
    [branch stroke];
    g1.shadowColor = [teal colorWithAlphaComponent:0.75];
    [g1 set];
    [teal setStroke];
    [trunk stroke];
    [NSGraphicsContext restoreGraphicsState];

    // commits: pads (a colored ring around a dark hole)
    struct { CGFloat x, y, r, hole; int color; } pads[] = {
        { 436, 280, 62, 28, 0x2DD4BF },     // branch point
        { 436, 744, 62, 28, 0x2DD4BF },     // merge
        { 596, 512, 54, 24, 0xFB923C },     // the branch's commit
        { 436, 512, 44, 17, 0x2DD4BF },     // a commit on main meanwhile
    };
    for (int i = 0; i < 4; i++) {
        CGFloat r = pads[i].r;
        NSBezierPath *outer = [NSBezierPath bezierPathWithOvalInRect:
                               NSMakeRect(pads[i].x - r, pads[i].y - r, 2 * r, 2 * r)];
        [NSGraphicsContext saveGraphicsState];
        NSShadow *g2 = [NSShadow new];
        g2.shadowBlurRadius = 30;
        g2.shadowColor = [rgb(pads[i].color, 1) colorWithAlphaComponent:0.8];
        [g2 set];
        [rgb(pads[i].color, 1) setFill];
        [outer fill];
        [NSGraphicsContext restoreGraphicsState];
        CGFloat h = pads[i].hole;
        [rgb(0x0E1630, 1) setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(pads[i].x - h, pads[i].y - h, 2 * h, 2 * h)] fill];
    }
}

static NSBitmapImageRep *render(int px) {
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc]
        initWithBitmapDataPlanes:NULL pixelsWide:px pixelsHigh:px bitsPerSample:8 samplesPerPixel:4
                        hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    rep.size = NSMakeSize(px, px);
    NSGraphicsContext *ctx = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
    [NSGraphicsContext saveGraphicsState];
    [NSGraphicsContext setCurrentContext:ctx];
    ctx.imageInterpolation = NSImageInterpolationHigh;
    CGContextScaleCTM(ctx.CGContext, px / 1024.0, px / 1024.0);
    draw_icon();
    [ctx flushGraphics];
    [NSGraphicsContext restoreGraphicsState];
    return rep;
}

static void write_png(NSBitmapImageRep *rep, NSString *path) {
    NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    if (![png writeToFile:path atomically:YES]) { fprintf(stderr, "can't write %s\n", path.UTF8String); exit(1); }
}

int main(int argc, char **argv) {
    @autoreleasepool {
        NSString *dir = argc > 1 ? @(argv[1]) : @".";
        NSString *set = [dir stringByAppendingPathComponent:@"AppIcon.iconset"];
        [[NSFileManager defaultManager] createDirectoryAtPath:set withIntermediateDirectories:YES attributes:nil error:nil];
        int sizes[] = { 16, 32, 128, 256, 512 };
        for (int i = 0; i < 5; i++) {
            int s = sizes[i];
            write_png(render(s), [set stringByAppendingFormat:@"/icon_%dx%d.png", s, s]);
            write_png(render(2 * s), [set stringByAppendingFormat:@"/icon_%dx%d@2x.png", s, s]);
        }
        write_png(render(1024), [dir stringByAppendingPathComponent:@"AppIcon.png"]);
    }
    return 0;
}
