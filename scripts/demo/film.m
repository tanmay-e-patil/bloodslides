#import "macos_wm.m"
#define R NSMakeRect
static NSColor *rgb(int n) {
    return [NSColor colorWithSRGBRed:(n >> 16) / 255.
                               green:(n >> 8 & 255) / 255.
                                blue:(n & 255) / 255.
                               alpha:1];
}
static CGContextRef c;
static NSBezierPath *box(NSRect r, int col, double rad) {
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:r xRadius:rad yRadius:rad];
    [rgb(col) setFill];
    [p fill];
    return p;
}
static void txt(NSString *s, double x, double y, double size, int color, int style) {
    NSFont *f = style == 2 ? [NSFont monospacedSystemFontOfSize:size weight:0]
                           : [NSFont systemFontOfSize:size weight:style ? NSFontWeightSemibold : 0];
    NSDictionary *a = @{NSFontAttributeName : f, NSForegroundColorAttributeName : rgb(color)};
    if (x < 0)
        x = -x - [s sizeWithAttributes:a].width / 2;
    [s drawAtPoint:NSMakePoint(x, y) withAttributes:a];
}
// Draw a fictional project offscreen. No screen capture or running apps needed.
static void gradient(NSRect rect, NSArray *colors, double angle) {
    [[[NSGradient alloc] initWithColors:colors] drawInRect:rect angle:angle];
}
static double rnd(unsigned *seed) {
    *seed = *seed * 1664525u + 1013904223u;
    return (double)*seed / 4294967296.;
}
static void poster(void) {
    unsigned seed = 241;
    // Extend the landscape on both sides of the original cover.
    CGContextTranslateCTM(c, 190, 0);
    gradient(
        R(-190, 0, 980, 740),
        @[ rgb(0x140f2e), rgb(0xff6d50), rgb(0xffbf7d), rgb(0xec5364), rgb(0x693472), rgb(0x1b1741) ],
        90);
    for (int i = 0; i < 330; i++) {
        double x = rnd(&seed) * 980 - 190, y = rnd(&seed) * 260 + 480, w = 1.6 * rnd(&seed) + .4;
        [[NSColor colorWithWhite:1 alpha:rnd(&seed) * .7] setFill];
        NSRectFill(R(x, y, w, w));
    }
    [rgb(0xffefba) setFill];
    [[NSBezierPath bezierPathWithOvalInRect:R(302, 301, 162, 162)] fill];
    int cols[] = {0xe76854, 0xbf4554, 0x8b3553, 0x59254a, 0x342044, 0x201833};
    for (int k = 0; k < 6; k++) {
        NSBezierPath *p = [NSBezierPath bezierPath];
        [p moveToPoint:NSMakePoint(-190, 193)];
        for (int i = -190; i <= 790; i++) {
            double h = 371 - k * 34 + 34 * cos(i * .012 + k * 1.5) + 14 * sin(i * .029 + 2 * k) +
                       5 * sin(i * .082 + k) + 3 * cos(i * .127 + k) + 2 * rnd(&seed);
            [p lineToPoint:NSMakePoint(i, fmax(195, h))];
        }
        [p lineToPoint:NSMakePoint(790, 193)];
        [rgb(cols[k]) setFill];
        [p fill];
    }
    gradient(R(-190, 0, 980, 194), @[ rgb(0x1d183a), rgb(0x863859), rgb(0xff9260) ], 90);
    for (int i = 0; i < 400; i++) {
        double y = rnd(&seed) * 193, x = 382 + (rnd(&seed) - .5) * (245 - y * .74);
        [[rgb(0xffda94) colorWithAlphaComponent:rnd(&seed) * .72] setFill];
        NSRectFill(R(x, y, rnd(&seed) * 38 + 3, 1.5));
    }
    [rgb(0x100e24) setFill];
    for (int i = 0; i < 235; i++) {
        double x = rnd(&seed) * 980 - 190,
               h = 20 + pow(fabs(x - 330) / 510, 3) * (100 + 160 * rnd(&seed));
        NSRectFill(R(x - 7, 0, 14, h * .45));
        for (int j = 0; j < 6; j++) {
            double y = h * (1 - .12 * j), w = h * (.04 + j * .011);
            NSBezierPath *p = [NSBezierPath bezierPath];
            [p moveToPoint:NSMakePoint(x, y)];
            [p lineToPoint:NSMakePoint(x - w, y - h * .27)];
            [p lineToPoint:NSMakePoint(x + w, y - h * .27)];
            [p fill];
        }
    }
    txt(@"F I E L D   N O T E S      /      0 1", -300, 666, 15, 0xffe6c7, 1);
    NSString *name = @"Winter walks";
    NSDictionary *attrs = @{
        NSFontAttributeName : [NSFont fontWithName:@"Baskerville" size:78],
        NSForegroundColorAttributeName : rgb(0xfff3dd)
    };
    [name drawAtPoint:NSMakePoint((600 - [name sizeWithAttributes:attrs].width) / 2, 563)
        withAttributes:attrs];
}
static CGImageRef artwork;
enum Window { EDITOR, COVER, NOTE };
static void win(enum Window type, NSRect r, double magnify) {
    CGContextSaveGState(c);
    CGContextTranslateCTM(c, r.origin.x, r.origin.y);
    double w = r.size.width, h = r.size.height;
    int bg[] = {0x181923, 0x25232e, 0xfffbf4};
    CGContextSetShadowWithColor(c, CGSizeMake(0, -6), 18, [NSColor colorWithWhite:0 alpha:.55].CGColor);
    NSBezierPath *border = box(R(0, 0, w, h), bg[type], 12);
    CGContextSetShadowWithColor(c, CGSizeZero, 0, NULL);
    [border addClip];
    box(R(0, h - 38, w, 38), type == NOTE ? 0xf4efe6 : 0x2a2b35, 0);
    for (int j = 0; j < 3; j++) {
        int colors[] = {0xff5f57, 0xfebc2e, 0x28c840};
        [rgb(colors[j]) setFill];
        [[NSBezierPath bezierPathWithOvalInRect:R(14 + j * 19, h - 25, 12, 12)] fill];
    }
    txt(@[ @"index.html", @"Dusk.png", @"Notes" ][type], -w / 2, h - 27, 14,
        type == NOTE ? 0x403833 : 0xe1e0e9, 1);
    if (type == EDITOR) {
        box(R(0, 0, 49, h - 38), 0x1d1f2a, 0);
        NSArray *lines = @[
            @"<!doctype html>", @"<html lang=\"en\">", @"  <head>", @"    <title>Field notes</title>",
            @"  </head>", @"  <body>", @"    <main>", @"      <h1>Winter walks</h1>",
            @"      <img src=\"Dusk.png\">", @"      <p>December 28</p>", @"    </main>", @"  </body>",
            @"</html>"
        ];
        for (int j = 0; j < lines.count; j++) {
            double y = h - 67 - j * 23;
            if (j == 8)
                box(R(0, y - 3, w, 25), 0x2c3041, 0);
            txt(@(j + 1).stringValue, -24, y, 14, 0x838598, 2);
            txt(lines[j], 65, y, 18, j == 8 ? 0xffca89 : j == 7 ? 0x9ce2c1 : 0xb8beff, 2);
        }
        box(R(0, 0, w, 26), 0x232632, 0);
        txt(@"main     HTML     UTF-8", 14, 5, 12, 0xbdbed2, 2);
    } else if (type == COVER) {
        CGContextClipToRect(c, R(0, 0, w, h - 38));
        double height = MAX(h - 38, w * 740 / 980) * (1 + .18 * magnify);
        double width = height * 980 / 740;
        CGContextDrawImage(c, R((w - width) / 2, (h - 38 - height) * .5, width, height), artwork);
    } else {
        txt(@"Winter walks", 44, h - 154, 35, 0x342f31, 1);
        txt(@"Dusk at the ridge", 45, h - 193, 22, 0x71665f, 0);
        NSArray *a = @[ @"Choose a cover image", @"Add the route map", @"Publish field notes" ];
        for (int j = 0; j < 3; j++) {
            int y = h - 265 - 46 * j;
            txt(j ? @"○" : @"●", 44, y, 24, 0xd9910b, 0);
            txt(a[j], 79, y, 20, 0x342f31, 0);
        }
    }
    [[NSColor colorWithWhite:1 alpha:.22] setStroke];
    [border stroke];
    CGContextRestoreGState(c);
}
static double ease(double t) { return bs_ease_in_out(fmax(0, fmin(1, t))); }

// Compress the Evening preset into the final shot.
static const double dawn = 17.0, dusk = 18.6;
static double bounce(double elapsed, const double *times, const double *values, int count) {
    for (int i = 1; i < count; i++) {
        if (elapsed <= times[i]) {
            double f = ease((elapsed - times[i - 1]) / (times[i] - times[i - 1]));
            return values[i - 1] + f * (values[i] - values[i - 1]);
        }
    }
    return 0;
}

// Sample the keyframes from BSHudView.animateTheme at video frame time.
static void tray(int active, double t, double scale, double center, double y, double alpha, double now) {
    const int slides[] = {1, 2, 10}; // 10 is A in bs_slide_label.
    int selected = active == 10 ? 2 : active - 1;
    bool morning = now < dusk;
    double elapsed = now - (morning ? dawn : dusk);
    double peak = morning ? .25 : .18, landing = morning ? .48 : .34;
    CGContextSaveGState(c);
    CGContextSetAlpha(c, alpha);
    CGContextBeginTransparencyLayer(c, NULL);
    CGContextTranslateCTM(c, center, y);
    CGContextScaleCTM(c, scale, scale);
    for (int d = 2; d >= 0; d--) {
        for (int i = 0; i < 3; i++) {
            if (abs(selected - i) != d)
                continue;
            double delay = d * .045;
            BSHudSlide *v = [[BSHudSlide alloc] initWithFrame:R(0, 0, BSHudWidth, BSHudHeight)];
            v.occupied = YES;
            v.selected = i == selected;
            v.number = slides[i];
            v.clean = now >= dawn + .25 + delay && now < dusk + .18 + delay;
            double lift = 0, rotation = 0;
            if (v.selected) {
                const double times[] = {0, .065, peak, landing, landing + .07, landing + .16};
                const double values[] = {
                    0, morning ? -3 : -5, morning ? 16 : 18, morning ? 0 : -3, morning ? 3 : 5, 0};
                lift =
                    BSHudLift * (1 - pow(1 - fmin(t / .18, 1), 3)) + bounce(elapsed, times, values, 6);
            } else {
                const double times[] = {0, .065, .13, .195, .26}, values[] = {0, 1, -.48, .18, 0};
                rotation = (i < selected ? 1 : -1) * (morning ? .105 : .16) / sqrt(d) *
                           bounce(elapsed - landing - delay, times, values, 5);
            }
            CGContextSaveGState(c);
            CGContextTranslateCTM(c, (i - 1) * BSHudStep, lift + BSHudHeight / 2);
            CGContextRotateCTM(c, rotation);
            CGContextTranslateCTM(c, -BSHudWidth / 2, -BSHudHeight / 2);
            [v drawRect:v.bounds];
            double flash = (elapsed - peak - delay) / .18;
            if (morning && d && flash > 0 && flash < 1) {
                [[NSColor colorWithWhite:1 alpha:.32 * sin(M_PI * flash)] setFill];
                [[NSBezierPath bezierPathWithRoundedRect:v.bounds xRadius:4 yRadius:4] fill];
            }
            CGContextRestoreGState(c);
        }
    }
    CGContextEndTransparencyLayer(c);
    CGContextRestoreGState(c);
}
// Captions sit outside the desktop so the controls never cover the work.
static void caption(int shot, double dt) {
    NSArray *labels = @[
        @"Editor and cover art on slide 1", @"Open your notes on slide A",
        @"Return to the previous slide", @"Move Preview to slide A", @"See both windows together",
        @"Give Preview the whole slide", @"Bring the notes back"
    ];
    NSArray *keys = @[
        @[], @[ @"⌥", @"A" ], @[ @"⌥", @"Tab" ], @[ @"⌥", @"⇧", @"A" ], @[ @"⌥", @"A" ], @[ @"⌥", @"/" ],
        @[ @"⌥", @"/" ]
    ];
    double a = ease((dt + .6) / .2) * (shot == 6 ? 1 : 1 - ease((dt - 1.60) / .27));
    CGContextSaveGState(c);
    CGContextSetAlpha(c, a);
    CGContextBeginTransparencyLayer(c, NULL);
    double x = 972, press = ease((dt + .12) / .12) * (1 - ease((dt - .19) / .22));
    for (NSString *key in [keys[shot] reverseObjectEnumerator]) {
        double w = key.length == 1 ? 51 : 80;
        x -= w;
        NSRect r = R(x, 48 - 3 * press, w, 45);
        box(NSOffsetRect(r, 0, -4), 0x37363e, 9);
        NSBezierPath *p = box(r, 0x23232c, 9);
        [[rgb(0x505059) blendedColorWithFraction:press ofColor:rgb(0xff425e)] setStroke];
        [p stroke];
        [[rgb(0xe12844) colorWithAlphaComponent:press] setFill];
        [p fill];
        txt(key, -(x + w / 2), r.origin.y + 7, 24, 0xffffff, 1);
        x -= 9;
    }
    txt(labels[shot], 28, 53 - 5 * (1 - a), 27, 0xf6f6fa, 1);
    CGContextEndTransparencyLayer(c);
    CGContextRestoreGState(c);
}
static void menuBar(enum Window focus, int ws, double now) {
    const CGFloat mid = 441;
    box(R(0, 427, 1000, 28), 0x191725, 0);
    CGFloat x = 17;
    for (NSString *item in @[
             @"", @[ @"TextEdit", @"Preview", @"Notes" ][focus], @"File", @"Edit", @"View", @"Window",
             @"Help"
         ]) {
        BOOL apple = x == 17;
        NSFont *font = [NSFont systemFontOfSize:apple ? 16 : 13
                                         weight:x < 50 ? NSFontWeightSemibold : NSFontWeightMedium];
        NSDictionary *attrs =
            @{NSFontAttributeName : font, NSForegroundColorAttributeName : rgb(0xf9f8fb)};
        NSSize size = [item sizeWithAttributes:attrs];
        [item drawAtPoint:NSMakePoint(x, mid - size.height / 2) withAttributes:attrs];
        x += ceil(size.width) + 18;
    }

    CGFloat right = 984;
    NSDictionary *clock = @{
        NSFontAttributeName : [NSFont systemFontOfSize:13 weight:NSFontWeightMedium],
        NSForegroundColorAttributeName : NSColor.whiteColor
    };
    NSString *time = now < dawn ? @"Mon 5:59 AM" : now < dusk ? @"Mon 6:00 AM" : @"Mon 6:00 PM";
    NSSize size = [time sizeWithAttributes:clock];
    [time drawAtPoint:NSMakePoint(right - size.width, mid - size.height / 2) withAttributes:clock];
    right -= size.width + 15;
    for (NSString *name in @[ @"switch.2", @"wifi", @"battery.100percent" ]) {
        NSImage *icon = [NSImage imageWithSystemSymbolName:name accessibilityDescription:nil];
        CGFloat width = 14 * icon.size.width / MAX(1, icon.size.height);
        NSRect rect = R(right - width, mid - 7, width, 14);
        CGContextBeginTransparencyLayer(c, NULL);
        [icon drawInRect:rect];
        [NSColor.whiteColor setFill];
        NSRectFillUsingOperation(rect, NSCompositingOperationSourceIn);
        CGContextEndTransparencyLayer(c);
        right -= width + 15;
    }
    [bs_menubar_icon(now >= dawn && now < dusk) drawInRect:R(right - 30, mid - 9, 18, 18)];
    txt(bs_slide_label(ws), right - 9, mid - 8, 13, 0xffffff, 1);
}
static void draw(double t, bool still) {
    int action = MIN(6, (int)(t / 2.5)), ws = (int[]){1, 10, 1, 1, 10, 10, 10}[action];
    double dt = t - action * 2.5;
    bool mono = action == 5;
    enum Window focus = action == 1 ? NOTE : action == 3 ? EDITOR : COVER;
    box(R(0, 0, 1000, 563), 0x101015, 0);
    CGContextSaveGState(c);
    // Push in on the first switch and pull back to reveal the new desktop.
    double zoom = ease((t - 1.73) / .78) * (1 - ease((t - 3.04) / .82));
    NSRect frame = R(14, 108, 972, 442.26);
    NSBezierPath *mask = box(frame, 0x171524, 14);
    [mask addClip];
    CGContextTranslateCTM(c, frame.origin.x, frame.origin.y);
    CGContextScaleCTM(c, frame.size.width / 1000, frame.size.width / 1000);
    CGContextTranslateCTM(c, 500, 322);
    CGContextScaleCTM(c, 1 + 1.24 * zoom, 1 + 1.24 * zoom);
    CGContextTranslateCTM(c, -500, -322);
    gradient(R(0, 0, 1000, 455), @[ rgb(0xfc8459), rgb(0xb9355a), rgb(0x482458), rgb(0x201933) ], 25);
    const CGFloat gap = 5;
    NSRect full = NSInsetRect(R(0, 0, 1000, 427), gap, gap);
    NSRect left = full;
    left.size.width = (full.size.width - gap) / 2;
    CGFloat travel = left.size.width + gap;
    double f = ease(dt / BS_ANIM_DURATION);
    if (action == 1) {
        win(NOTE, full, 0);
    } else if (action == 3) {
        left.size.width += travel * f;
        win(EDITOR, left, 0);
    } else {
        double expand = mono ? f : action == 6 ? 1 - f : 0;
        if (expand < 1)
            win(ws == 1 ? EDITOR : NOTE, left, 0);
        NSRect cover = full;
        CGFloat offset = travel * (1 - expand);
        cover.origin.x += offset;
        cover.size.width -= offset;
        win(COVER, cover, ease((t - 12.75) / .65) * (1 - ease((t - 14.22) / .65)));
    }
    menuBar(focus, ws, t);
    if (action <= 4) {
        double intro = action == 0 ? 1 - ease((t - .85) / .6) : 0;
        double alpha = 1 - ease((dt - .9 - .48 * (action == 0)) / .22);
        if (alpha > 0)
            tray(ws, dt, 1 + 1.25 * intro, 500, 309 - 140 * intro - 71 * zoom, alpha, t);
    }
    CGContextRestoreGState(c);
    [[NSColor colorWithWhite:1 alpha:.2] setStroke];
    [mask stroke];
    int cue = MIN(6, (int)((t + .6) / 2.5));
    double reveal = ease((t - 16.1) / .45);
    if (!still && reveal < 1) {
        CGContextSetAlpha(c, 1 - reveal);
        caption(cue, t - cue * 2.5);
        CGContextSetAlpha(c, 1);
    }
    if (reveal > 0) {
        CGContextSaveGState(c);
        CGContextSetAlpha(c, reveal);
        CGContextBeginTransparencyLayer(c, NULL);
        gradient(R(0, 0, 1000, 563), @[ rgb(0x101014), rgb(0x212129), rgb(0x101014) ], 90);
        txt(@"Automatic themes", -500, 489, 30, 0xf5f5fa, 1);
        tray(ws, 1, 2.85 * reveal, 500, 155, 1, t);
        bool clean = t >= dawn + .25 && t < dusk + .18;
        txt(t < dawn ? @"5:59 AM" : t < dusk ? @"6:00 AM" : @"6:00 PM", -500, 83, 25, 0xb9b9c6, 2);
        txt(clean ? @"Clean" : @"Blood", -500, 29, 40, clean ? 0xffffff : 0xff5266, 1);
        CGContextEndTransparencyLayer(c);
        CGContextRestoreGState(c);
    }
}
int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc == 3 && !strcmp(argv[1], "--tray")) {
            NSURL *src = [NSURL fileURLWithPath:@"assets/slide.wav"];
            AVAudioFile *file = [[AVAudioFile alloc] initForReading:src error:NULL];
            if (!file)
                return 1;
            AVAudioPCMBuffer *slide = [[AVAudioPCMBuffer alloc] initWithPCMFormat:file.processingFormat
                                                                    frameCapacity:file.length];
            if (![file readIntoBuffer:slide error:NULL])
                return 1;
            AVAudioPCMBuffer *sound = bs_make_tray_sound(slide);
            NSURL *out = [NSURL fileURLWithPath:@(argv[2])];
            AVAudioFile *wav = [[AVAudioFile alloc] initForWriting:out
                                                          settings:sound.format.settings
                                                             error:NULL];
            return [wav writeFromBuffer:sound error:NULL] ? 0 : 1;
        }
        [NSApplication sharedApplication];
        CGColorSpaceRef colors = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        c = CGBitmapContextCreate(NULL, 1960, 1480, 8, 7840, colors,
                                  (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
        NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithCGContext:c flipped:NO];
        CGContextScaleCTM(c, 2, 2);
        poster();
        artwork = CGBitmapContextCreateImage(c);
        CGContextRelease(c);
        int w = 1600, h = 900;
        c = CGBitmapContextCreate(NULL, w, h, 8, w * 4, colors,
                                  (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
        NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithCGContext:c flipped:NO];
        CGContextScaleCTM(c, 1.6, 1.6);
        for (int f = 0; f < (argc > 1 ? 1 : 597); f++)
            @autoreleasepool {
                draw(argc > 1 ? atof(argv[1]) : f / 30., argc > 1);
                fwrite(CGBitmapContextGetData(c), 1, w * h * 4, stdout);
            }
    }
    return 0;
}
