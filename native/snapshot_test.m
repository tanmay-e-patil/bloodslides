// Standalone macOS test. Uses synthetic pixels and never captures the desktop.
#import "macos_wm.m"
#include <assert.h>

@interface BSRefreshProbe : NSObject
@property(nonatomic) NSInteger ticks;
@property(nonatomic) double first;
@property(nonatomic) double last;
@property(nonatomic) NSInteger moving;
@property(nonatomic) NSInteger fading;
@property(nonatomic) double lastX;
@property(nonatomic) BOOL growing;
@end
@implementation BSRefreshProbe
- (void)tick:(CADisplayLink *)link {
    if (!_ticks++) _first = link.timestamp;
    _last = link.timestamp;
    CALayer *clip = bs_overlay.contentView.layer.sublayers.lastObject.presentationLayer;
    CALayer *picture = clip.sublayers.firstObject;
    if (!picture || clip.opacity <= 0) return;
    CATransform3D transform = picture.transform;
    assert(fabs(transform.m11 - transform.m22) < 0.0001);
    assert(fabs(CGRectGetMidX(clip.bounds)) < 0.01);
    if (clip.opacity < 1) _fading++;
    if (clip.position.x > 40 && clip.position.x < 60) {
        assert(_growing ? transform.m11 > 1 : transform.m11 < 1);
        if (_lastX != clip.position.x) _moving++;
        _lastX = clip.position.x;
    }
}
@end

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        NSScreen *screen = NSScreen.screens.firstObject;
        assert(screen);
        CGSize full = {160,100}, half = {160,50};
        assert(bs_snapshot_scale(full, half) < 1 && bs_snapshot_scale(half, full) > 1);
        assert(bs_snapshot_scale(full, full) == 1);
        for (int growing = 0; growing <= 1; growing++) {
            BSAnimItem item = {.handle=123, .start={20,100,80,60}, .target={20,100,40,60}};
            if (growing) { item.start.w = 40; item.target.w = 80; }
            NSValue *tile = [NSValue value:&item withObjCType:@encode(BSAnimItem)];
            CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
            CGContextRef ctx = CGBitmapContextCreate(NULL,item.start.w * 2,120,8,item.start.w * 8,space,(CGBitmapInfo)kCGImageAlphaPremultipliedLast);
            CGContextSetRGBFillColor(ctx,0.6,0.1,0.2,1);
            CGContextFillRect(ctx,CGRectMake(0,0,160,120));
            id img = CFBridgingRelease(CGBitmapContextCreateImage(ctx));
            CGContextRelease(ctx);
            CGColorSpaceRelease(space);
            BSRefreshProbe *probe = [BSRefreshProbe new];
            probe.growing = growing;
            CADisplayLink *link = [screen displayLinkWithTarget:probe selector:@selector(tick:)];
            [link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
            bs_present_overlay(@[tile],@{@123:img},screen);
            assert(bs_overlay.ignoresMouseEvents && bs_overlay.visible);
            CALayer *layer = bs_overlay.contentView.layer.sublayers.lastObject;
            CALayer *picture = layer.sublayers.firstObject;
            assert(layer.masksToBounds && picture.contentsScale == 2);
            assert([picture.contentsGravity isEqual:kCAGravityResizeAspect]);
            assert(layer.opacity == 0 && layer.frame.size.width == item.target.w);
            CAAnimationGroup *group = (CAAnimationGroup *)[layer animationForKey:@"transition"];
            assert(group.animations.count == 3);
            assert(group.preferredFrameRateRange.preferred == screen.maximumFramesPerSecond);
            link.preferredFrameRateRange = group.preferredFrameRateRange;
            [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:BS_SNAPSHOT_DURATION]];
            [link invalidate];
            printf("Requested %.0f Hz, %ld callbacks, %.1f Hz over %.1f ms\n",
                   group.preferredFrameRateRange.preferred,(long)probe.ticks,
                   probe.ticks > 1 ? (probe.ticks-1)/(probe.last-probe.first) : 0,
                   (probe.last-probe.first)*1000);
            printf("Growing=%d, moving samples=%ld, fade samples=%ld\n", growing, (long)probe.moving, (long)probe.fading);
            assert(probe.moving >= 2 && probe.fading >= 1);
            bs_clear_overlay();
            assert(!bs_overlay);
        }
    }
}
