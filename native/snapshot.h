#pragma once
#import <ScreenCaptureKit/ScreenCaptureKit.h>

// Main-thread only. The generation also cancels captures still in flight.
static NSPanel *bs_overlay;
static uint64_t bs_overlay_generation;

static void bs_clear_overlay(void) {
    bs_overlay_generation++;
    [bs_overlay orderOut:nil];
    bs_overlay.contentView.layer.sublayers = nil;
    bs_overlay = nil;
}

static CGRect bs_layer_frame(BSRect rect, CGFloat height) {
    return CGRectMake(rect.x, height - rect.y - rect.h, rect.w, rect.h);
}

static const double BS_SNAPSHOT_DURATION = 0.220;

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
static NSColor *bs_snapshot_backdrop(CGImageRef image) {
    unsigned char pixel[4] = {0};
    CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(pixel, 1, 1, 8, 4, rgb,
        kCGBitmapByteOrder32Big | (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(rgb);
    if (!ctx) return NSColor.windowBackgroundColor;
    CGContextSetInterpolationQuality(ctx, kCGInterpolationLow);
    CGContextDrawImage(ctx, CGRectMake(0, 0, 1, 1), image);
    CGContextRelease(ctx);
    return [NSColor colorWithSRGBRed:pixel[0]/255.0 green:pixel[1]/255.0 blue:pixel[2]/255.0 alpha:1];
}

static void bs_present_overlay(NSArray<NSValue *> *items, NSDictionary *images, NSScreen *screen) {
    NSPanel *panel = [[NSPanel alloc] initWithContentRect:screen.frame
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
    bs_overlay = panel;
    float hz = MAX(1, screen.maximumFramesPerSecond);
    CAFrameRateRange rate = CAFrameRateRangeMake(MIN(60, hz), hz, hz);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (NSValue *value in items) {
        BSAnimItem item;
        [value getValue:&item size:sizeof(item)];
        CGRect from = bs_layer_frame(item.start, screen.frame.size.height);
        CGRect to = bs_layer_frame(item.target, screen.frame.size.height);
        CGImageRef image = (__bridge CGImageRef)images[@(item.handle)];
        CALayer *layer = [CALayer layer];
        layer.masksToBounds = YES;
        layer.bounds = bs_centered_bounds(to.size);
        layer.position = CGPointMake(CGRectGetMidX(to), CGRectGetMidY(to));
        layer.backgroundColor = bs_snapshot_backdrop(image).CGColor;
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

        CAMediaTimingFunction *ease = [CAMediaTimingFunction functionWithControlPoints:0.22 :0.60 :0.32 :1];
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
        CAKeyframeAnimation *fade = [CAKeyframeAnimation animationWithKeyPath:@"opacity"];
        fade.keyTimes = @[@0, @0.62, @1];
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

// Resolve the whole batch together. A late or failed capture must never
// cover a newer workspace or delay a layout indefinitely.
static void bs_prepare_overlay(BSAnimItem *items, int count, void (^ready)(BOOL)) {
    NSMutableArray *tiles = [NSMutableArray array];
    NSScreen *screen = NSScreen.screens.firstObject;
    for (int i = 0; i < count; i++) {
        if (items[i].place_once) continue;
        BSAnimItem tile = items[i];
        tile.ax_win = NULL;
        [tiles addObject:[NSValue value:&tile withObjCType:@encode(BSAnimItem)]];
    }
    if (!screen || !tiles.count || tiles.count > 6 ||
        !bs_snapshot_animations_enabled() || !CGPreflightScreenCaptureAccess()) {
        ready(NO);
        return;
    }
    uint64_t token = bs_overlay_generation;
    __block BOOL finished = NO;
    NSMutableDictionary *images = [NSMutableDictionary dictionary];
    void (^finish)(BOOL) = ^(BOOL ok) {
        if (finished || token != bs_overlay_generation) return;
        finished = YES;
        if (ok) bs_present_overlay(tiles, images, screen);
        [images removeAllObjects];
        ready(ok);
    };
    // The first screenshot initializes the capture service. Allow that
    // one request more time, without delaying successful captures.
    static BOOL firstCapture = YES;
    int timeoutMs = firstCapture ? 180 : 100;
    firstCapture = NO;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, timeoutMs * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{ finish(NO); });
    [SCShareableContent getShareableContentExcludingDesktopWindows:YES onScreenWindowsOnly:YES
        completionHandler:^(SCShareableContent *content, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (finished || token != bs_overlay_generation) return;
            for (NSValue *value in tiles) {
                BSAnimItem tile;
                [value getValue:&tile size:sizeof(tile)];
                SCWindow *match = nil;
                for (SCWindow *w in content.windows) {
                    if (w.windowID == (CGWindowID)tile.handle &&
                        w.owningApplication.processID == tile.pid) { match = w; break; }
                }
                if (!match) { finish(NO); return; }
                SCContentFilter *filter = [[SCContentFilter alloc] initWithDesktopIndependentWindow:match];
                SCStreamConfiguration *config = [SCStreamConfiguration new];
                config.showsCursor = NO;
                config.ignoreShadowsSingleWindow = YES;
                config.width = MAX(1, round(tile.start.w * filter.pointPixelScale));
                config.height = MAX(1, round(tile.start.h * filter.pointPixelScale));
                [SCScreenshotManager captureImageWithFilter:filter configuration:config
                    completionHandler:^(CGImageRef image, NSError *err) {
                    id pixels = (__bridge id)image;
                    dispatch_async(dispatch_get_main_queue(), ^{
                        if (finished || token != bs_overlay_generation) return;
                        if (!pixels) { finish(NO); return; }
                        images[@(tile.handle)] = pixels;
                        if (images.count == tiles.count) finish(YES);
                    });
                }];
            }
        });
    }];
}
