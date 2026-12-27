#pragma once
#import <ScreenCaptureKit/ScreenCaptureKit.h>

// Main-thread only. The generation also cancels captures still in flight.
static NSPanel *bs_overlay;
static NSPanel *bs_overlay_cached;
static uint64_t bs_overlay_generation;
static BOOL bs_overlay_capturing;

// Warm cache of SCShareableContent so splits skip the ~30-60ms XPC enumeration.
static SCShareableContent *bs_sc_cache;
static double bs_sc_cache_time;
static BOOL bs_sc_refresh_in_flight;

static void bs_clear_overlay(void) {
    bs_overlay_generation++;
    bs_overlay_capturing = NO;
    [bs_overlay orderOut:nil];
    bs_overlay.contentView.layer.sublayers = nil;
    bs_overlay = nil;
}

static void bs_warm_shareable_content(void) {
    if (bs_sc_refresh_in_flight) return;
    if (!bs_snapshot_animations_enabled() || !CGPreflightScreenCaptureAccess()) return;
    double now = CACurrentMediaTime();
    if (bs_sc_cache != nil && (now - bs_sc_cache_time) < 0.25) return;
    bs_sc_refresh_in_flight = YES;
    [SCShareableContent getShareableContentExcludingDesktopWindows:YES onScreenWindowsOnly:YES
        completionHandler:^(SCShareableContent *content, NSError *error) {
        (void)error;
        dispatch_async(dispatch_get_main_queue(), ^{
            bs_sc_refresh_in_flight = NO;
            if (content != nil) {
                bs_sc_cache = content;
                bs_sc_cache_time = CACurrentMediaTime();
            }
        });
    }];
}

static CGRect bs_layer_frame(BSRect rect, CGFloat height) {
    return CGRectMake(rect.x, height - rect.y - rect.h, rect.w, rect.h);
}

static const double BS_SNAPSHOT_DURATION = 0.240;

// The clip changes aspect ratio, but the image always scales uniformly.
// Limit magnification so a half-screen tile doesn't double its text size.
static CGFloat bs_snapshot_scale(CGSize from, CGSize to) {
    double ratio = sqrt((to.width * to.height) / (from.width * from.height));
    return fmin(1.12, fmax(0.90, ratio));
}

// A centered coordinate system lets the snapshot stay at (0,0) throughout
// the resize. Position carries the image and the clip together.
static CGRect bs_centered_bounds(CGSize size) {
    return CGRectMake(-size.width / 2, -size.height / 2, size.width, size.height);
}

// Fill exposed margins with the window's own tone until the real app redraws.
// Crop a tiny 16x16 patch instead of downscaling the full 5K Retina image on CPU.
static NSColor *bs_snapshot_backdrop(CGImageRef image) {
    if (!image) return NSColor.windowBackgroundColor;
    size_t iw = CGImageGetWidth(image);
    size_t ih = CGImageGetHeight(image);
    CGImageRef sample = NULL;
    if (iw > 32 && ih > 32) {
        CGRect crop = CGRectMake((iw - 16) / 2, MIN((size_t)8, ih - 16), 16, 16);
        sample = CGImageCreateWithImageInRect(image, crop);
    }
    CGImageRef src = sample ?: image;
    unsigned char pixel[4] = {0};
    CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(pixel, 1, 1, 8, 4, rgb,
        kCGBitmapByteOrder32Big | (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(rgb);
    if (!ctx) {
        if (sample) CGImageRelease(sample);
        return NSColor.windowBackgroundColor;
    }
    CGContextSetInterpolationQuality(ctx, kCGInterpolationLow);
    CGContextDrawImage(ctx, CGRectMake(0, 0, 1, 1), src);
    CGContextRelease(ctx);
    if (sample) CGImageRelease(sample);
    return [NSColor colorWithSRGBRed:pixel[0]/255.0 green:pixel[1]/255.0 blue:pixel[2]/255.0 alpha:1];
}

static void bs_present_overlay_with_colors(NSArray<NSValue *> *items, NSDictionary *images,
                                           NSDictionary *colors, NSScreen *screen) {
    NSPanel *panel = bs_overlay_cached;
    if (panel == nil || !NSEqualRects(panel.frame, screen.frame)) {
        panel = [[NSPanel alloc] initWithContentRect:screen.frame
            styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
            backing:NSBackingStoreBuffered defer:NO];
        panel.opaque = NO;
        panel.backgroundColor = NSColor.clearColor;
        panel.hasShadow = NO;
        panel.ignoresMouseEvents = YES;
        panel.hidesOnDeactivate = NO;
        panel.animationBehavior = NSWindowAnimationBehaviorNone;
        panel.collectionBehavior = NSWindowCollectionBehaviorTransient | NSWindowCollectionBehaviorIgnoresCycle;
        panel.level = NSFloatingWindowLevel;
        panel.contentView.wantsLayer = YES;
        bs_overlay_cached = panel;
    } else {
        panel.contentView.layer.sublayers = nil;
    }
    bs_overlay = panel;
    float hz = MAX(1, screen.maximumFramesPerSecond);
    CAFrameRateRange rate = CAFrameRateRangeMake(MIN(60, hz), hz, hz);
    // Snappy Apple-style exponential ease-out curve for crisp 120Hz ProMotion feel.
    CAMediaTimingFunction *ease = [CAMediaTimingFunction functionWithControlPoints:0.16 :1.00 :0.30 :1.00];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (NSValue *value in items) {
        BSAnimItem item;
        [value getValue:&item size:sizeof(item)];
        CGRect from = bs_layer_frame(item.start, screen.frame.size.height);
        CGRect to = bs_layer_frame(item.target, screen.frame.size.height);
        CGImageRef image = (__bridge CGImageRef)images[@(item.handle)];
        NSColor *bgColor = colors[@(item.handle)] ?: bs_snapshot_backdrop(image);
        CALayer *layer = [CALayer layer];
        layer.masksToBounds = YES;
        layer.bounds = bs_centered_bounds(to.size);
        layer.position = CGPointMake(CGRectGetMidX(to), CGRectGetMidY(to));
        layer.backgroundColor = bgColor.CGColor;
        layer.cornerRadius = 10;
        [panel.contentView.layer addSublayer:layer];

        CALayer *picture = [CALayer layer];
        picture.contents = (__bridge id)image;
        picture.contentsScale = CGImageGetWidth(image) / item.start.w;
        picture.contentsGravity = kCAGravityResizeAspect;
        picture.bounds = (CGRect){CGPointZero, from.size};
        picture.position = CGPointZero;
        CGFloat scale = bs_snapshot_scale(from.size, to.size);
        picture.transform = CATransform3DMakeScale(scale, scale, 1);
        [layer addSublayer:picture];

        CABasicAnimation *zoom = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
        zoom.fromValue = @1;
        zoom.toValue = @(scale);
        zoom.timingFunction = ease;
        zoom.duration = BS_SNAPSHOT_DURATION;
        zoom.preferredFrameRateRange = rate;
        [picture addAnimation:zoom forKey:@"zoom"];

        CABasicAnimation *move = [CABasicAnimation animationWithKeyPath:@"position"];
        move.fromValue = [NSValue valueWithPoint:CGPointMake(CGRectGetMidX(from), CGRectGetMidY(from))];
        move.toValue = [NSValue valueWithPoint:layer.position];
        CABasicAnimation *clip = [CABasicAnimation animationWithKeyPath:@"bounds"];
        clip.fromValue = [NSValue valueWithRect:bs_centered_bounds(from.size)];
        clip.toValue = [NSValue valueWithRect:layer.bounds];
        move.duration = clip.duration = BS_SNAPSHOT_DURATION;
        move.timingFunction = clip.timingFunction = ease;
        // Stay opaque while live windows finish resizing & repainting, then melt smoothly.
        CAKeyframeAnimation *fade = [CAKeyframeAnimation animationWithKeyPath:@"opacity"];
        fade.keyTimes = @[@0, @0.74, @1];
        fade.values = @[@1, @1, @0];
        fade.duration = BS_SNAPSHOT_DURATION;
        layer.opacity = 0;
        CAAnimationGroup *transition = [CAAnimationGroup animation];
        transition.animations = @[move, clip, fade];
        transition.duration = BS_SNAPSHOT_DURATION;
        transition.preferredFrameRateRange = rate;
        [layer addAnimation:transition forKey:@"transition"];
    }
    [panel orderFrontRegardless];
    [CATransaction commit];
    [CATransaction flush];
}

static void bs_present_overlay(NSArray<NSValue *> *items, NSDictionary *images, NSScreen *screen) {
    bs_present_overlay_with_colors(items, images, nil, screen);
}

static SCWindow *bs_find_sc_window(SCShareableContent *content, CGWindowID wid, pid_t pid) {
    if (!content) return nil;
    for (SCWindow *w in content.windows) {
        if (w.windowID == wid && w.owningApplication.processID == pid) return w;
    }
    return nil;
}

// Resolve the whole batch together. A late or failed capture must never
// cover a newer workspace or delay a layout indefinitely.
static void bs_prepare_overlay(BSAnimItem *items, int count, uint64_t focused_handle, void (^ready)(BOOL)) {
    NSMutableArray *tiles = [NSMutableArray array];
    NSValue *focused_tile = nil;
    NSScreen *screen = NSScreen.screens.firstObject;
    for (int i = 0; i < count; i++) {
        if (items[i].place_once) continue;
        BSAnimItem tile = items[i];
        tile.ax_win = NULL;
        NSValue *val = [NSValue value:&tile withObjCType:@encode(BSAnimItem)];
        if (focused_handle != 0 && tile.handle == focused_handle) {
            focused_tile = val;
        } else {
            [tiles addObject:val];
        }
    }
    // Keep the focused window on top of background windows during the glide.
    if (focused_tile != nil) [tiles addObject:focused_tile];

    if (!screen || !tiles.count || tiles.count > 6 ||
        !bs_snapshot_animations_enabled() || !CGPreflightScreenCaptureAccess()) {
        ready(NO);
        return;
    }
    uint64_t token = bs_overlay_generation;
    bs_overlay_capturing = YES;
    __block BOOL finished = NO;
    NSMutableDictionary *images = [NSMutableDictionary dictionary];
    NSMutableDictionary *colors = [NSMutableDictionary dictionary];
    void (^finish)(BOOL) = ^(BOOL ok) {
        if (finished || token != bs_overlay_generation) return;
        finished = YES;
        bs_overlay_capturing = NO;
        if (ok) bs_present_overlay_with_colors(tiles, images, colors, screen);
        [images removeAllObjects];
        [colors removeAllObjects];
        ready(ok);
    };

    void (^captureWithContent)(SCShareableContent *) = ^(SCShareableContent *content) {
        if (finished || token != bs_overlay_generation) return;
        for (NSValue *value in tiles) {
            BSAnimItem tile;
            [value getValue:&tile size:sizeof(tile)];
            SCWindow *match = bs_find_sc_window(content, (CGWindowID)tile.handle, tile.pid);
            if (!match) { finish(NO); return; }
            SCContentFilter *filter = [[SCContentFilter alloc] initWithDesktopIndependentWindow:match];
            SCStreamConfiguration *config = [SCStreamConfiguration new];
            config.showsCursor = NO;
            config.ignoreShadowsSingleWindow = YES;
            config.width = MAX(1, round(tile.start.w * filter.pointPixelScale));
            config.height = MAX(1, round(tile.start.h * filter.pointPixelScale));
            [SCScreenshotManager captureImageWithFilter:filter configuration:config
                completionHandler:^(CGImageRef image, NSError *err) {
                (void)err;
                id pixels = (__bridge id)image;
                // Sample backdrop color off the main thread.
                NSColor *bg = image ? bs_snapshot_backdrop(image) : nil;
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (finished || token != bs_overlay_generation) return;
                    if (!pixels) { finish(NO); return; }
                    images[@(tile.handle)] = pixels;
                    if (bg) colors[@(tile.handle)] = bg;
                    if (images.count == tiles.count) finish(YES);
                });
            }];
        }
    };

    // The first screenshot initializes the capture service. Allow that
    // one request more time, without delaying successful captures.
    static BOOL firstCapture = YES;
    int timeoutMs = firstCapture ? 180 : 100;
    firstCapture = NO;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, timeoutMs * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{ finish(NO); });

    // Fast path: use warm SCShareableContent cache if all tiles are already present.
    BOOL cache_hit = (bs_sc_cache != nil);
    if (cache_hit) {
        for (NSValue *value in tiles) {
            BSAnimItem tile;
            [value getValue:&tile size:sizeof(tile)];
            if (!bs_find_sc_window(bs_sc_cache, (CGWindowID)tile.handle, tile.pid)) {
                cache_hit = NO;
                break;
            }
        }
    }
    if (cache_hit) {
        captureWithContent(bs_sc_cache);
        return;
    }

    [SCShareableContent getShareableContentExcludingDesktopWindows:YES onScreenWindowsOnly:YES
        completionHandler:^(SCShareableContent *content, NSError *error) {
        (void)error;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (content != nil) {
                bs_sc_cache = content;
                bs_sc_cache_time = CACurrentMediaTime();
            }
            captureWithContent(content);
        });
    }];
}
