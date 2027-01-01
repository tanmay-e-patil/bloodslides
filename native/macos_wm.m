#import "macos_wm.h"
#import "anim.h"
#import "slide_audio.h"
#import "swipe.h"
#import <dlfcn.h>

#import <ApplicationServices/ApplicationServices.h>
#import <Carbon/Carbon.h>
#import <Cocoa/Cocoa.h>
#import <IOKit/IOKitLib.h>
#import <QuartzCore/QuartzCore.h>
#import <ServiceManagement/ServiceManagement.h>
#import <pthread.h>
#import <os/log.h>
#import <string.h>
#import <unistd.h>
#import <fcntl.h>
#import <errno.h>
#import <mach/mach_time.h>
#import <mach-o/dyld.h>
#import <signal.h>
#import <spawn.h>
#import <stdatomic.h>
#import <sys/socket.h>
#import <sys/stat.h>
#import <sys/un.h>
#import <sys/wait.h>

extern char **environ;

static void bs_sleep_until(double target_media_time) {
    double now = CACurrentMediaTime();
    double delta = target_media_time - now;
    if (delta <= 0.0) return;
    static mach_timebase_info_data_t s_tb = {0, 0};
    if (s_tb.denom == 0) mach_timebase_info(&s_tb);
    uint64_t delta_ns = (uint64_t)(delta * 1e9);
    uint64_t delta_ticks = (delta_ns * (uint64_t)s_tb.denom) / (uint64_t)s_tb.numer;
    mach_wait_until(mach_absolute_time() + delta_ticks);
}

// Private but standard macOS SPI used by AeroSpace/yabai/Hammerspoon to get stable CGWindowIDs.
extern AXError _AXUIElementGetWindow(AXUIElementRef element, CGWindowID *identifier) __attribute__((weak_import));

typedef struct {
    uint64_t handle;
    pid_t pid;
    int32_t is_focused;
    bool newly_visible;
    double fixed_width;
    double x;
    double y;
    double w;
    double h;
    char app_name[128];
    char title[256];
    AXUIElementRef ax_win;
} BSWindowEntry;

#define BS_MAX_WINDOWS 256
#define BS_HOTKEY_QUEUE_CAP 64
#define BS_MAX_HOTKEYS 128

static BSWindowEntry g_windows[BS_MAX_WINDOWS];
static int32_t g_window_count = 0;

typedef struct {
    uint32_t event_id;
    uint32_t keycode;
    uint32_t mod_mask;
} BSShortcutEntry;

static pthread_mutex_t g_shortcut_lock = PTHREAD_MUTEX_INITIALIZER;
static BSShortcutEntry g_shortcuts[BS_MAX_HOTKEYS];
static int32_t g_shortcut_count = 0;
static uint32_t g_slide_mod_mask = 2u;

static pthread_mutex_t g_tap_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t g_tap_cond = PTHREAD_COND_INITIALIZER;
static CFMachPortRef g_event_tap = NULL;
static CFRunLoopRef g_tap_runloop = NULL;
static pthread_t g_tap_thread;
static int32_t g_tap_running = 0;
static int32_t g_hotkeys_registered = 0;

static pthread_mutex_t g_queue_lock = PTHREAD_MUTEX_INITIALIZER;
static int32_t g_hotkey_queue[BS_HOTKEY_QUEUE_CAP];
static int32_t g_queue_head = 0;
static int32_t g_queue_tail = 0;

// Non-blocking self-pipe for instant event-driven wakeup of Blood ui.app Runner
// and native NSApp daemon run loop.
static int g_wake_pipe[2] = {-1, -1};
static pthread_once_t g_wake_pipe_once = PTHREAD_ONCE_INIT;
static bool g_is_daemon_mode = false;
static atomic_int g_daemon_wake = 0;

static void bs_init_wake_pipe(void) {
    if (pipe(g_wake_pipe) != 0) {
        g_wake_pipe[0] = -1;
        g_wake_pipe[1] = -1;
        return;
    }
    for (int i = 0; i < 2; i++) {
        int flags = fcntl(g_wake_pipe[i], F_GETFL, 0);
        if (flags >= 0) fcntl(g_wake_pipe[i], F_SETFL, flags | O_NONBLOCK);
        fcntl(g_wake_pipe[i], F_SETFD, FD_CLOEXEC);
    }
}

static void bs_signal_wake(void) {
    pthread_once(&g_wake_pipe_once, bs_init_wake_pipe);
    if (g_wake_pipe[1] >= 0) {
        uint8_t byte = 1;
        ssize_t r;
        do {
            r = write(g_wake_pipe[1], &byte, 1);
        } while (r < 0 && errno == EINTR);
    }
    if (g_is_daemon_mode) {
        int prev = atomic_exchange(&g_daemon_wake, 1);
        if (prev == 0 && NSApp != nil) {
            NSEvent *ev = [NSEvent otherEventWithType:NSEventTypeApplicationDefined
                                             location:NSZeroPoint
                                        modifierFlags:0
                                            timestamp:0
                                         windowNumber:0
                                              context:nil
                                              subtype:0x4253
                                                data1:0
                                                data2:0];
            [NSApp postEvent:ev atStart:NO];
        }
    }
}

int32_t bs_wake_fd(void) {
    pthread_once(&g_wake_pipe_once, bs_init_wake_pipe);
    return (int32_t)g_wake_pipe[0];
}

void bs_drain_wake_fd(void) {
    if (g_wake_pipe[0] < 0) return;
    uint8_t buf[64];
    while (read(g_wake_pipe[0], buf, sizeof(buf)) > 0) {}
}

enum { BSHudMaxCount = 35 };
static const CGFloat BSHudWidth = 40;
static const CGFloat BSHudHeight = 74;
static const CGFloat BSHudStep = 32;
static const CGFloat BSHudLift = 14;
static const CGFloat BSHudPadding = 8;

static BOOL g_theme_is_hex = NO;
static int32_t g_theme_mode_code = 0;

static NSString *bs_slide_label(int32_t ws) {
    if (ws >= 1 && ws <= 9) {
        return [NSString stringWithFormat:@"%d", ws];
    }
    if (ws >= 10 && ws <= 35) {
        unichar ch = (unichar)('A' + (ws - 10));
        return [NSString stringWithCharacters:&ch length:1];
    }
    return [NSString stringWithFormat:@"%d", ws];
}

static NSArray<NSNumber *> *bs_parse_tray_csv(const uint8_t *tray_csv, int32_t tray_len, int32_t fallback_ws) {
    NSMutableArray<NSNumber *> *out = [NSMutableArray array];
    if (tray_csv != NULL && tray_len > 0) {
        NSString *raw = [[NSString alloc] initWithBytes:tray_csv length:(NSUInteger)tray_len encoding:NSUTF8StringEncoding];
        if (raw != nil && raw.length > 0) {
            NSArray<NSString *> *parts = [raw componentsSeparatedByString:@","];
            for (NSString *p in parts) {
                int32_t ws = [p intValue];
                if (ws >= 1 && ws <= BSHudMaxCount) {
                    [out addObject:@(ws)];
                }
            }
        }
    }
    if (out.count == 0) {
        int32_t ws = (fallback_ws >= 1 && fallback_ws <= BSHudMaxCount) ? fallback_ws : 1;
        [out addObject:@(ws)];
    }
    return out;
}

@class BSHudSlide;

@interface BSHudSlideOverlay : NSView
@property (weak) BSHudSlide *slide;
@end

@interface BSHudSlide : NSView
@property NSInteger number;
@property BOOL selected;
@property BOOL occupied;
@property BOOL clean;
@property (strong) CAGradientLayer *glint;
@property (strong) NSView *glassView;
@property (strong) BSHudSlideOverlay *overlayView;
- (void)updateAppearance;
@end

@implementation BSHudSlideOverlay
- (void)drawRect:(NSRect)dirtyRect {
    BSHudSlide *s = self.slide;
    if (!s) return;
    BOOL light = s.selected && s.clean;
    NSRect glass = NSInsetRect(self.bounds, 0.5, 0.5);

    // Frosted writing area above the specimen.
    [[NSColor colorWithWhite:light ? 0.0 : 1.0 alpha:light ? 0.08 : 0.18] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(4, 44, 32, 25) xRadius:3 yRadius:3] fill];

    NSColor *ink = light ? NSColor.blackColor : NSColor.whiteColor;
    NSString *digit = bs_slide_label((int32_t)s.number);
    NSShadow *labelShadow = nil;
    if (!light) {
        labelShadow = [[NSShadow alloc] init];
        labelShadow.shadowColor = [NSColor colorWithWhite:0 alpha:0.35];
        labelShadow.shadowOffset = NSMakeSize(0, -0.5);
        labelShadow.shadowBlurRadius = 1.5;
    }
    NSMutableDictionary *attrs = [@{
        NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:15 weight:NSFontWeightSemibold],
        NSForegroundColorAttributeName: [ink colorWithAlphaComponent:s.selected || s.occupied ? 1.0 : 0.78]
    } mutableCopy];
    if (labelShadow) {
        attrs[NSShadowAttributeName] = labelShadow;
    }
    NSSize size = [digit sizeWithAttributes:attrs];
    [digit drawAtPoint:NSMakePoint(round(NSMidX(glass) - size.width / 2),
                                   round(56 - size.height / 2)) withAttributes:attrs];
    if (s.occupied) {
        NSColor *spot = s.selected || s.clean ? ink : NSColor.systemRedColor;
        [spot setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(16, 18, 8, 8)] fill];
    }
}
@end

@implementation BSHudSlide
- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.wantsLayer = YES;
#if defined(__MAC_26_0) && __MAC_OS_X_VERSION_MAX_ALLOWED >= __MAC_26_0
    if (@available(macOS 26.0, *)) {
        NSGlassEffectView *glass = [[NSGlassEffectView alloc] initWithFrame:self.bounds];
        glass.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        glass.cornerRadius = 6.0;
        glass.style = NSGlassEffectViewStyleClear;

        BSHudSlideOverlay *overlay = [[BSHudSlideOverlay alloc] initWithFrame:self.bounds];
        overlay.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        overlay.slide = self;
        glass.contentView = overlay;

        [self addSubview:glass];
        _glassView = glass;
        _overlayView = overlay;
    }
#endif
    return self;
}

- (void)updateAppearance {
#if defined(__MAC_26_0) && __MAC_OS_X_VERSION_MAX_ALLOWED >= __MAC_26_0
    if (@available(macOS 26.0, *)) {
        if ([_glassView isKindOfClass:[NSGlassEffectView class]]) {
            NSGlassEffectView *glass = (NSGlassEffectView *)_glassView;
            BOOL light = self.selected && self.clean;
            BOOL red = self.selected && !self.clean;
            BOOL solid = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceTransparency;
            glass.style = solid ? NSGlassEffectViewStyleRegular : NSGlassEffectViewStyleClear;
            if (light) {
                glass.tintColor = [NSColor colorWithWhite:1.0 alpha:solid ? 0.96 : 0.45];
            } else if (red) {
                glass.tintColor = [NSColor colorWithSRGBRed:0.86 green:0.01 blue:0.08 alpha:solid ? 0.96 : 0.42];
            } else {
                glass.tintColor = solid ? [NSColor colorWithSRGBRed:0.08 green:0.08 blue:0.11 alpha:0.92] : nil;
            }
            _overlayView.needsDisplay = YES;
            return;
        }
    }
#endif
    self.needsDisplay = YES;
}

- (void)drawRect:(NSRect)dirtyRect {
    if (_glassView != nil) return;
    BOOL light = self.selected && self.clean;
    BOOL red = self.selected && !self.clean;
    BOOL solid = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceTransparency;
    NSRect glass = NSInsetRect(self.bounds, 0.5, 0.5);
    NSBezierPath *edge = [NSBezierPath bezierPathWithRoundedRect:glass xRadius:4 yRadius:4];
    NSColor *base = light ? NSColor.whiteColor : red
        ? [NSColor colorWithSRGBRed:0.86 green:0.01 blue:0.08 alpha:1]
        : [NSColor colorWithSRGBRed:0.09 green:0.09 blue:0.12 alpha:1];
    NSColor *top = [base blendedColorWithFraction:0.16 ofColor:NSColor.whiteColor];
    NSGradient *tint = [[NSGradient alloc] initWithStartingColor:[top colorWithAlphaComponent:solid ? 1 : 0.96]
                                                   endingColor:[base colorWithAlphaComponent:solid ? 1 : 0.82]];
    [tint drawInBezierPath:edge angle:-90];
    [[NSColor colorWithWhite:1 alpha:self.selected ? 0.86 : 0.45] setStroke];
    [edge stroke];

    // Frosted writing area above the specimen.
    [[NSColor colorWithWhite:1 alpha:0.16] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(4, 44, 32, 25) xRadius:2 yRadius:2] fill];
    NSColor *ink = light ? NSColor.blackColor : NSColor.whiteColor;
    NSString *digit = bs_slide_label((int32_t)self.number);
    NSDictionary *attrs = @{
        NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:15 weight:NSFontWeightSemibold],
        NSForegroundColorAttributeName: [ink colorWithAlphaComponent:self.selected || self.occupied ? 1 : 0.68]
    };
    NSSize size = [digit sizeWithAttributes:attrs];
    [digit drawAtPoint:NSMakePoint(round(NSMidX(glass) - size.width / 2),
                                   round(56 - size.height / 2)) withAttributes:attrs];
    if (self.occupied) {
        NSColor *spot = self.selected || self.clean ? ink : NSColor.systemRedColor;
        [spot setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(16, 18, 8, 8)] fill];
    }
}
@end

static uint64_t g_hud_generation = 0;

@interface BSHudView : NSView
- (void)showWorkspace:(int32_t)active occupiedMask:(uint64_t)mask tray:(NSArray<NSNumber *> *)tray;
@end

@implementation BSHudView {
    NSMutableArray<BSHudSlide *> *_slides;
    NSArray<NSNumber *> *_tray;
}

- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.wantsLayer = YES;
    _slides = [NSMutableArray array];
    _tray = @[];
    return self;
}

- (void)rebuildSlides:(NSArray<NSNumber *> *)tray {
    for (BSHudSlide *slide in _slides) {
        [slide removeFromSuperview];
    }
    [_slides removeAllObjects];
    _tray = [tray copy];
    NSUInteger count = _tray.count;
    for (NSUInteger i = 0; i < count; i++) {
        NSRect rect = NSMakeRect(BSHudPadding + (CGFloat)i * BSHudStep, BSHudPadding, BSHudWidth, BSHudHeight);
        BSHudSlide *slide = [[BSHudSlide alloc] initWithFrame:rect];
        slide.number = _tray[i].integerValue;
        slide.wantsLayer = YES;
        slide.layer.shadowOpacity = slide.glassView ? 0.2 : 0.42;
        slide.layer.shadowOffset = CGSizeMake(0, -2);
        slide.layer.shadowRadius = 3;
        [self addSubview:slide];
        [_slides addObject:slide];
    }
}

- (void)showWorkspace:(int32_t)active occupiedMask:(uint64_t)mask tray:(NSArray<NSNumber *> *)tray {
    if (![_tray isEqualToArray:tray]) {
        [self rebuildSlides:tray];
    }
    BOOL reduceMotion = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
    NSInteger activePos = 0;
    NSInteger count = (NSInteger)_slides.count;
    for (NSInteger i = 0; i < count; i++) {
        if (_slides[(NSUInteger)i].number == active) {
            activePos = i;
            break;
        }
    }
    for (NSInteger i = 0; i < count; i++) {
        BSHudSlide *slide = _slides[(NSUInteger)i];
        NSInteger ws = slide.number;
        [slide.layer removeAnimationForKey:@"themeMotion"];
        [slide.glint removeFromSuperlayer];
        slide.glint = nil;
        slide.clean = g_theme_is_hex;
        slide.selected = ws == active;
        slide.occupied = (ws >= 1 && ws <= 63) && ((mask & (1ULL << (uint64_t)(ws - 1))) != 0);
        [slide updateAppearance];
        CALayer *layer = slide.layer;
        // Stack both sides toward the selected slide so its edges stay exposed.
        layer.zPosition = (CGFloat)(count - labs(i - activePos));
        CGFloat y = BSHudPadding + (slide.selected ? BSHudLift : 0);
        if (NSMinY(slide.frame) == y) continue;
        CGFloat start = (layer.presentationLayer ?: layer).position.y;
        [slide setFrameOrigin:NSMakePoint(NSMinX(slide.frame), y)];
        [layer removeAnimationForKey:@"lift"];
        if (reduceMotion) continue;
        CABasicAnimation *lift = [CABasicAnimation animationWithKeyPath:@"position.y"];
        lift.fromValue = @(start);
        lift.toValue = @(layer.position.y);
        lift.duration = 0.18;
        lift.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
        [layer addAnimation:lift forKey:@"lift"];
    }
}
- (void)animateTheme:(BOOL)clean generation:(uint64_t)generation {
    NSInteger center = 0;
    for (BSHudSlide *slide in _slides) {
        if (slide.selected) break;
        center++;
    }
    const double peak = clean ? 0.25 : 0.18;
    const double landing = clean ? 0.48 : 0.34;
    const double step = MIN(0.045, 0.21 / MAX(1, (NSInteger)_slides.count - 1));
    bs_request_slide_audio(BSPrewarm);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, landing * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (generation == g_hud_generation) bs_request_slide_audio(BSTray);
    });

    for (NSInteger i = 0; i < (NSInteger)_slides.count; i++) {
        BSHudSlide *slide = _slides[i];
        NSInteger distance = labs(i - center);
        double delay = distance * step;
        slide.clean = !clean;
        [slide updateAppearance];
        CAKeyframeAnimation *motion;
        if (slide.selected) {
            [slide.layer removeAnimationForKey:@"lift"];
            motion = [CAKeyframeAnimation animationWithKeyPath:@"transform.translation.y"];
            motion.values = clean ? @[@0, @-3, @16, @0, @3, @0] : @[@0, @-5, @18, @-3, @5, @0];
            motion.duration = landing + 0.16;
            motion.keyTimes = @[@0, @(0.065 / motion.duration), @(peak / motion.duration),
                                @(landing / motion.duration), @((landing + 0.07) / motion.duration), @1];
        } else {
            // Lean away from the impact, then recoil with decreasing amplitude.
            CGFloat tilt = (i < center ? 1 : -1) * (clean ? 0.105 : 0.16) / sqrt(distance);
            motion = [CAKeyframeAnimation animationWithKeyPath:@"transform.rotation.z"];
            motion.values = @[@0, @(tilt), @(-tilt * 0.48), @(tilt * 0.18), @0];
            motion.beginTime = [slide.layer convertTime:CACurrentMediaTime() fromLayer:nil] + landing + delay;
            motion.duration = 0.26;
        }
        motion.calculationMode = kCAAnimationCubic;
        [slide.layer addAnimation:motion forKey:@"themeMotion"];

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (peak + delay) * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            if (generation != g_hud_generation) return;
            slide.clean = clean;
            [slide updateAppearance];
            if (!clean || slide.selected) return;
            CAGradientLayer *glint = [CAGradientLayer layer];
            glint.frame = slide.bounds;
            glint.cornerRadius = slide.glassView ? 6 : 4;
            glint.startPoint = CGPointMake(0, 0.3);
            glint.endPoint = CGPointMake(1, 0.7);
            glint.colors = @[(id)NSColor.clearColor.CGColor, (id)NSColor.whiteColor.CGColor,
                             (id)NSColor.clearColor.CGColor];
            glint.opacity = 0;
            slide.glint = glint;
            [slide.layer addSublayer:glint];
            CAKeyframeAnimation *flash = [CAKeyframeAnimation animationWithKeyPath:@"opacity"];
            flash.values = @[@0, @0.32, @0];
            flash.duration = 0.18;
            [glint addAnimation:flash forKey:@"glint"];
        });
    }
}

@end

static NSPanel *g_hud_panel = nil;
static BSHudView *g_hud_view = nil;


@interface BSMenuTarget : NSObject <NSMenuDelegate, NSMenuItemValidation>
@end

static void bs_push_hotkey_event(int32_t code);
static void bs_clear_snapshot(void);
static void bs_warm_shareable_content(void);
void bs_restore_all_parked(void);

static BOOL g_paused = NO;
static NSMenuItem *g_theme_menu_items[3] = { nil, nil, nil };

static void bs_sync_theme_menu_items(void) {
    for (int i = 0; i < 3; i++) {
        if (g_theme_menu_items[i] == nil) continue;
        g_theme_menu_items[i].state = (g_theme_mode_code == i) ? NSControlStateValueOn : NSControlStateValueOff;
    }
}

static BOOL bs_snapshot_animations_enabled(void) {
    NSUserDefaults *prefs = NSUserDefaults.standardUserDefaults;
    if ([prefs objectForKey:@"snapshotAnimationsEnabled"] == nil) return YES;
    return [prefs boolForKey:@"snapshotAnimationsEnabled"];
}

int32_t bs_snapshot_animations_state(void) {
    @autoreleasepool {
        return (bs_snapshot_animations_enabled() && CGPreflightScreenCaptureAccess()) ? 1 : 0;
    }
}

static NSWindow *bs_controls_window(void) {
    for (NSWindow *window in NSApp.windows) {
        if ([window.title isEqualToString:@"bloodslides"]) return window;
    }
    return nil;
}

static void bs_set_controls_window_floating(BOOL floating) {
    void (^apply_level)(void) = ^{
        NSWindow *window = bs_controls_window();
        if (window == nil) return;
        NSWindowLevel level = floating ? NSFloatingWindowLevel : NSNormalWindowLevel;
        if (window.level != level) {
            [window setLevel:level];
        }
    };
    if ([NSThread isMainThread]) {
        apply_level();
    } else {
        dispatch_async(dispatch_get_main_queue(), apply_level);
    }
}

static void bs_activate_system_settings(NSRunningApplication *app) {
    if (app == nil) {
        NSArray<NSRunningApplication *> *apps =
            [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.apple.systempreferences"];
        app = apps.firstObject;
    }
    if (app == nil) return;
    if (app.isHidden) {
        [app unhide];
    }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    [app activateWithOptions:(NSApplicationActivateAllWindows | NSApplicationActivateIgnoringOtherApps)];
#pragma clang diagnostic pop
}

static void bs_open_system_settings(NSString *url_str) {
    void (^open_block)(void) = ^{
        @autoreleasepool {
            bs_set_controls_window_floating(NO);
            NSURL *url = [NSURL URLWithString:url_str];
            if (url == nil) return;
            NSWorkspaceOpenConfiguration *config = [NSWorkspaceOpenConfiguration configuration];
            config.activates = YES;
            [[NSWorkspace sharedWorkspace] openURL:url
                                     configuration:config
                                 completionHandler:^(NSRunningApplication * _Nullable app, NSError * _Nullable error) {
                (void)error;
                dispatch_async(dispatch_get_main_queue(), ^{
                    bs_set_controls_window_floating(NO);
                    bs_activate_system_settings(app);
                });
            }];
        }
    };
    if ([NSThread isMainThread]) {
        open_block();
    } else {
        dispatch_async(dispatch_get_main_queue(), open_block);
    }
}

int32_t bs_toggle_snapshot_animations(void) {
    @autoreleasepool {
        NSUserDefaults *prefs = NSUserDefaults.standardUserDefaults;
        if (bs_snapshot_animations_enabled() && CGPreflightScreenCaptureAccess()) {
            [prefs setBool:NO forKey:@"snapshotAnimationsEnabled"];
            bs_clear_snapshot();
            os_log_info(OS_LOG_DEFAULT, "Bloodslides snapshot animations disabled");
            return 0;
        }
        [prefs setBool:YES forKey:@"snapshotAnimationsEnabled"];
        if (!CGPreflightScreenCaptureAccess() && !CGRequestScreenCaptureAccess()) {
            bs_open_system_settings(@"x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture");
        }
        BOOL granted = CGPreflightScreenCaptureAccess();
        os_log_info(OS_LOG_DEFAULT, "Bloodslides snapshot animations enabled permission=%d", granted);
        return granted ? 1 : 0;
    }
}

static void bs_apply_controls_window_style(BOOL bring_to_front) {
    NSWindow *window = bs_controls_window();
    if (window == nil) return;
    bs_set_controls_window_floating(AXIsProcessTrusted());
    [window setHidesOnDeactivate:NO];
    if (bring_to_front) {
        if (window.isMiniaturized) [window deminiaturize:nil];
        [NSApp activateIgnoringOtherApps:YES];
        if (window.isVisible) {
            [window makeKeyAndOrderFront:nil];
        }
    }
}

void bs_raise_controls_window(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        @autoreleasepool {
            bs_apply_controls_window_style(YES);
        }
    });
}

@implementation BSMenuTarget

- (void)onToggleManagement:(id)sender {
    (void)sender;
    bs_push_hotkey_event(307);
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    SEL action = item.action;
    if (action == @selector(onToggleManagement:)) {
        item.title = g_paused ? @"Enable bloodslides" : @"Disable bloodslides";
    }
    return !g_paused || action != @selector(onSelectWorkspace:);
}

- (void)onSelectWorkspace:(NSMenuItem *)sender {
    int32_t ws = (int32_t)sender.tag;
    if (ws >= 1 && ws <= BSHudMaxCount) {
        bs_push_hotkey_event(ws);
    }
}

static void bs_prewarm_settings_helper(void);
static void bs_schedule_prewarm_reap(void);

- (void)menuNeedsUpdate:(NSMenu *)menu {
    (void)menu;
    bs_sync_theme_menu_items();
}

- (void)menuWillOpen:(NSMenu *)menu {
    (void)menu;
    if (g_is_daemon_mode) {
        // Flush session state and prewarm the settings UI while the user scans the menu (~350-700ms).
        bs_push_hotkey_event(306);
        bs_prewarm_settings_helper();
    }
}

- (void)menuDidClose:(NSMenu *)menu {
    (void)menu;
    if (g_is_daemon_mode) {
        bs_schedule_prewarm_reap();
    }
}

- (void)onSelectThemeMode:(NSMenuItem *)sender {
    NSInteger tag = sender.tag;
    if (tag >= 0 && tag <= 2) {
        bs_push_hotkey_event((int32_t)(303 + tag));
    }
}

- (void)onOpenApp:(id)sender {
    (void)sender;
    bs_push_hotkey_event(301);
    if (!g_is_daemon_mode) {
        bs_apply_controls_window_style(YES);
    }
}

- (void)onQuitApp:(id)sender {
    (void)sender;
    bs_push_hotkey_event(302);
}

@end

@protocol BSUpdateActions
- (void)attach:(NSMenu *)menu flush:(void (^)(void))flush;
- (void)check:(id)sender;
- (void)resumeInstallation;
@end
static id<BSUpdateActions> g_updater;

static void bs_attach_updater(NSMenu *menu) {
    NSBundle *bundle = NSBundle.mainBundle;
    if (!g_is_daemon_mode || ![bundle objectForInfoDictionaryKey:@"SUFeedURL"]) return;
    NSString *path = [bundle.privateFrameworksPath stringByAppendingPathComponent:@"Updater.dylib"];
    if (!dlopen(path.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL)) {
        NSLog(@"Updater unavailable: %s", dlerror());
        return;
    }
    g_updater = [NSClassFromString(@"BSUpdater") new];
    [g_updater attach:menu flush:^{ bs_push_hotkey_event(308); }];
}

void bs_update_check(int32_t restart) {
    // Settings may still be showing the previous label while a download completes.
    BOOL ready = [[NSUserDefaults.standardUserDefaults stringForKey:@"BSUpdateLabel"] isEqualToString:@"Restart to Update"];
    if (ready == (restart != 0)) [g_updater check:nil];
}
void bs_update_resume(void) { [g_updater resumeInstallation]; }

int32_t bs_update_label(uint8_t *buf, int32_t cap) {
    @autoreleasepool {
        if (![NSBundle.mainBundle objectForInfoDictionaryKey:@"SUFeedURL"]) return 0;
        NSString *title = [NSUserDefaults.standardUserDefaults stringForKey:@"BSUpdateLabel"];
        if (!title || cap <= 0 || ![title getCString:(char *)buf maxLength:cap encoding:NSUTF8StringEncoding]) return 0;
        return (int32_t)strlen((char *)buf);
    }
}

static id g_command_monitor;
static NSStatusItem *g_status_item = nil;
static BSMenuTarget *g_menu_target = nil;
static NSMutableArray<NSMenuItem *> *g_ws_menu_items = nil;
static NSMenuItem *g_ws_separator_item = nil;
static int32_t g_last_menubar_ws = -1;
static uint64_t g_last_menubar_mask = UINT64_MAX;
static NSString *g_last_menubar_tray = nil;

typedef struct {
    uint64_t handle;
    double x;
    double y;
    double w;
    double h;
} BSParkedRecord;

static BSParkedRecord g_parked[BS_MAX_WINDOWS];
static int32_t g_parked_count = 0;
static int32_t g_exit_hooks_installed = 0;

static void bs_record_pre_park(uint64_t handle, double x, double y, double w, double h) {
    for (int32_t i = 0; i < g_parked_count; i++) {
        if (g_parked[i].handle == handle) {
            return; // already recorded pre-park frame
        }
    }
    if (g_parked_count < BS_MAX_WINDOWS) {
        g_parked[g_parked_count].handle = handle;
        g_parked[g_parked_count].x = x;
        g_parked[g_parked_count].y = y;
        g_parked[g_parked_count].w = w;
        g_parked[g_parked_count].h = h;
        g_parked_count++;
    }
}

static int32_t bs_take_pre_park(uint64_t handle, double *x, double *y, double *w, double *h) {
    for (int32_t i = 0; i < g_parked_count; i++) {
        if (g_parked[i].handle == handle) {
            if (x) *x = g_parked[i].x;
            if (y) *y = g_parked[i].y;
            if (w) *w = g_parked[i].w;
            if (h) *h = g_parked[i].h;
            g_parked[i] = g_parked[g_parked_count - 1];
            g_parked_count--;
            return 1;
        }
    }
    return 0;
}

static void bs_clear_pre_park(uint64_t handle) {
    double dx, dy, dw, dh;
    (void)bs_take_pre_park(handle, &dx, &dy, &dw, &dh);
}

static int32_t bs_has_pre_park(uint64_t handle) {
    for (int32_t i = 0; i < g_parked_count; i++) {
        if (g_parked[i].handle == handle) {
            return 1;
        }
    }
    return 0;
}

static void bs_push_hotkey_event(int32_t code) {
    pthread_mutex_lock(&g_queue_lock);
    int32_t next_tail = (g_queue_tail + 1) % BS_HOTKEY_QUEUE_CAP;
    if (next_tail != g_queue_head) {
        g_hotkey_queue[g_queue_tail] = code;
        g_queue_tail = next_tail;
    }
    pthread_mutex_unlock(&g_queue_lock);
    bs_signal_wake();
}

static void bs_clear_snapshot(void) {
    for (int32_t i = 0; i < g_window_count; i++) {
        if (g_windows[i].ax_win != NULL) {
            CFRelease(g_windows[i].ax_win);
            g_windows[i].ax_win = NULL;
        }
    }
    g_window_count = 0;
}

static void bs_copy_cstr(char *dst, size_t cap, NSString *src) {
    if (cap == 0) return;
    if (src == nil) {
        dst[0] = '\0';
        return;
    }
    const char *utf8 = [src UTF8String];
    if (utf8 == NULL) {
        dst[0] = '\0';
        return;
    }
    strlcpy(dst, utf8, cap);
}

static int32_t bs_write_utf8(const char *src, uint8_t *buf, int32_t cap) {
    if (buf == NULL || cap <= 0 || src == NULL) return 0;
    size_t len = strlen(src);
    if ((int32_t)len > cap) {
        len = (size_t)cap;
    }
    if (len > 0) {
        memcpy(buf, src, len);
    }
    return (int32_t)len;
}

int32_t bs_is_trusted(void) {
    return AXIsProcessTrusted() ? 1 : 0;
}

int32_t bs_request_trust(void) {
    @autoreleasepool {
        bs_set_controls_window_floating(NO);
        NSDictionary *opts = @{ (__bridge id)kAXTrustedCheckOptionPrompt : @YES };
        Boolean trusted = AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)opts);
        if (!trusted) {
            bs_open_system_settings(@"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility");
        }
        return trusted ? 1 : 0;
    }
}

void bs_get_screen_bounds(int32_t full_bleed, double *out_x, double *out_y, double *out_w, double *out_h) {
    @autoreleasepool {
        NSArray<NSScreen *> *screens = [NSScreen screens];
        if (screens.count == 0) {
            if (out_x) *out_x = 0.0;
            if (out_y) *out_y = 25.0;
            if (out_w) *out_w = 1440.0;
            if (out_h) *out_h = 875.0;
            return;
        }
        NSScreen *primary = screens[0];
        NSRect full = primary.frame;
        if (full_bleed != 0) {
            if (out_x) *out_x = 0.0;
            if (out_y) *out_y = 0.0;
            if (out_w) *out_w = full.size.width;
            if (out_h) *out_h = full.size.height;
        } else {
            NSRect vis = primary.visibleFrame;
            double ax_x = vis.origin.x - full.origin.x;
            double ax_y = (full.origin.y + full.size.height) - (vis.origin.y + vis.size.height);
            if (out_x) *out_x = ax_x;
            if (out_y) *out_y = ax_y;
            if (out_w) *out_w = vis.size.width;
            if (out_h) *out_h = vis.size.height;
        }
    }
}

void bs_get_parking_point(double *out_x, double *out_y) {
    double x = 0.0, y = 0.0, w = 1440.0, h = 900.0;
    bs_get_screen_bounds(1, &x, &y, &w, &h);
    // Park windows at the bottom-right corner (AeroSpace style: 1-2px on screen so macOS doesn't snap back)
    if (out_x) *out_x = w - 2.0;
    if (out_y) *out_y = h - 2.0;
}

static uint64_t bs_get_handle_for_window(pid_t pid, AXUIElementRef win, int32_t fallback_idx) {
    CGWindowID wid = 0;
    if (_AXUIElementGetWindow != NULL) {
        if (_AXUIElementGetWindow(win, &wid) == kAXErrorSuccess && wid != 0) {
            return ((uint64_t)(uint32_t)pid << 32) | (uint64_t)wid;
        }
    }
    return ((uint64_t)(uint32_t)pid << 32) | (uint64_t)(0x80000000u | (uint32_t)fallback_idx);
}

static int32_t bs_get_window_rect(AXUIElementRef win, double *x, double *y, double *w, double *h) {
    CFTypeRef pos_ref = NULL;
    CFTypeRef size_ref = NULL;
    CGPoint pt = CGPointZero;
    CGSize sz = CGSizeZero;

    if (AXUIElementCopyAttributeValue(win, kAXPositionAttribute, &pos_ref) == kAXErrorSuccess && pos_ref != NULL) {
        AXValueGetValue((AXValueRef)pos_ref, kAXValueCGPointType, &pt);
        CFRelease(pos_ref);
    }
    if (AXUIElementCopyAttributeValue(win, kAXSizeAttribute, &size_ref) == kAXErrorSuccess && size_ref != NULL) {
        AXValueGetValue((AXValueRef)size_ref, kAXValueCGSizeType, &sz);
        CFRelease(size_ref);
    }
    if (x) *x = pt.x;
    if (y) *y = pt.y;
    if (w) *w = sz.width;
    if (h) *h = sz.height;
    return 1;
}

static int32_t bs_collect_visible_window_ids(CGWindowID *out_ids, NSMutableSet<NSNumber *> *owners, int32_t cap, int32_t *out_has_list) {
    int32_t n = 0;
    if (out_has_list) *out_has_list = 0;
    CFArrayRef info = CGWindowListCopyWindowInfo(
        kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements,
        kCGNullWindowID
    );
    if (info == NULL) return 0;
    if (out_has_list) *out_has_list = 1;
    CFIndex count = CFArrayGetCount(info);
    for (CFIndex i = 0; i < count && n < cap; i++) {
        CFDictionaryRef dict = (CFDictionaryRef)CFArrayGetValueAtIndex(info, i);
        if (dict == NULL) continue;
        CFNumberRef layer_ref = (CFNumberRef)CFDictionaryGetValue(dict, kCGWindowLayer);
        int layer = -1;
        if (layer_ref != NULL) {
            CFNumberGetValue(layer_ref, kCFNumberIntType, &layer);
        }
        if (layer != 0) continue;
        CFNumberRef wid_ref = (CFNumberRef)CFDictionaryGetValue(dict, kCGWindowNumber);
        if (wid_ref != NULL) {
            int64_t raw_wid = 0;
            if (CFNumberGetValue(wid_ref, kCFNumberSInt64Type, &raw_wid) && raw_wid > 0) {
                out_ids[n++] = (CGWindowID)raw_wid;
                NSNumber *owner = (__bridge NSNumber *)CFDictionaryGetValue(dict, kCGWindowOwnerPID);
                if (owner) [owners addObject:owner];
            }
        }
    }
    CFRelease(info);
    return n;
}

static int32_t bs_contains_wid(const CGWindowID *ids, int32_t count, CGWindowID target) {
    for (int32_t i = 0; i < count; i++) {
        if (ids[i] == target) return 1;
    }
    return 0;
}

// AX and workspace callbacks run on the main run loop. Coalesce bursts
// (launch, activation, first window) before entering the Blood layout engine.
static bool g_windows_dirty;
static uint64_t g_retry_generation;
// Activation can precede both the first onscreen window and its AX object.
static pid_t g_launch_pid;
static char g_launch_name[128];
static bool g_preview_available;
static double g_launch_width;
static double g_launch_start;
static dispatch_source_t g_launch_timer;

#define BS_MAX_OBSERVERS 64
typedef struct {
    pid_t pid;
    AXObserverRef observer;
} BSAppObserver;
static BSAppObserver g_observers[BS_MAX_OBSERVERS];
static int32_t g_observer_count = 0;

static void bs_schedule_retry(double delay_sec) {
    uint64_t gen = ++g_retry_generation;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay_sec * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (gen != g_retry_generation) return;
        g_windows_dirty = true;
        bs_signal_wake();
    });
}

static void bs_stop_launch_probe(void) {
    if (g_launch_timer != nil) {
        dispatch_source_cancel(g_launch_timer);
        g_launch_timer = nil;
    }
}

static void bs_start_launch_probe(void) {
    bs_stop_launch_probe();
    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, 32 * NSEC_PER_MSEC),
                              32 * NSEC_PER_MSEC, 8 * NSEC_PER_MSEC);
    dispatch_source_set_event_handler(timer, ^{
        if (!g_launch_pid || CACurrentMediaTime() - g_launch_start > 4.0) {
            g_launch_pid = 0;
            bs_stop_launch_probe();
            bs_signal_wake();
            return;
        }
        CGWindowID ids[1024];
        NSMutableSet *owners = [NSMutableSet set];
        bs_collect_visible_window_ids(ids, owners, 1024, NULL);
        if ([owners containsObject:@(g_launch_pid)]) {
            g_windows_dirty = true;
            bs_stop_launch_probe();
            bs_signal_wake();
        }
    });
    g_launch_timer = timer;
    dispatch_resume(timer);
}

static void bs_window_changed(AXObserverRef observer, AXUIElementRef element,
                              CFStringRef notification, void *context) {
    (void)observer;
    (void)element;
    (void)context;
    g_windows_dirty = true;
    bs_signal_wake();
    // AX can announce creation before WindowServer lists the window.
    if (CFEqual(notification, kAXWindowCreatedNotification))
        bs_schedule_retry(0.08);
}

static atomic_bool g_recording_shortcut = false;
static pid_t g_settings_pid = 0;

static bool bs_is_own_pid(pid_t pid) {
    if (pid <= 0) return true;
    if (pid == getpid()) return true;
    if (g_settings_pid > 0 && pid == g_settings_pid) return true;
    return false;
}

static bool bs_is_own_app(NSRunningApplication *app) {
    if (app == nil) return true;
    if (bs_is_own_pid(app.processIdentifier)) return true;
    NSString *bid = app.bundleIdentifier;
    if (bid != nil && [bid isEqualToString:@"com.bloodslides.app"]) return true;
    return false;
}

static void bs_observe_app(pid_t pid) {
    if (bs_is_own_pid(pid)) return;
    for (int32_t i = 0; i < g_observer_count; i++) {
        if (g_observers[i].pid == pid) return;
    }
    if (g_observer_count >= BS_MAX_OBSERVERS) return;
    AXObserverRef observer = NULL;
    if (AXObserverCreate(pid, bs_window_changed, &observer) != kAXErrorSuccess) return;
    AXUIElementRef app = AXUIElementCreateApplication(pid);
    AXError result = AXObserverAddNotification(observer, app, kAXWindowCreatedNotification, NULL);
    AXObserverAddNotification(observer, app, kAXUIElementDestroyedNotification, NULL);
    AXObserverAddNotification(observer, app, kAXFocusedWindowChangedNotification, NULL);
    CFRelease(app);
    if (result == kAXErrorCannotComplete || result == kAXErrorInvalidUIElement) {
        CFRelease(observer);
        return;
    }
    g_observers[g_observer_count].pid = pid;
    g_observers[g_observer_count].observer = observer;
    g_observer_count++;
    CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), kCFRunLoopCommonModes);
}

static void bs_unobserve_app(pid_t pid) {
    for (int32_t i = 0; i < g_observer_count; i++) {
        if (g_observers[i].pid == pid) {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(g_observers[i].observer),
                                  kCFRunLoopCommonModes);
            CFRelease(g_observers[i].observer);
            g_observers[i] = g_observers[g_observer_count - 1];
            g_observer_count--;
            return;
        }
    }
}

static void bs_unobserve_all(void) {
    for (int32_t i = 0; i < g_observer_count; i++) {
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(g_observers[i].observer),
                              kCFRunLoopCommonModes);
        CFRelease(g_observers[i].observer);
    }
    g_observer_count = 0;
}

static void bs_prune_observers(NSSet<NSNumber *> *active_pids) {
    int32_t i = 0;
    while (i < g_observer_count) {
        if (![active_pids containsObject:@(g_observers[i].pid)]) {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(g_observers[i].observer),
                                  kCFRunLoopCommonModes);
            CFRelease(g_observers[i].observer);
            g_observers[i] = g_observers[g_observer_count - 1];
            g_observer_count--;
        } else {
            i++;
        }
    }
}

// A positive result is a one-shot preview. A negative result cancels
// a preview whose app exited or never produced a managed window.
int32_t bs_poll_launch(uint8_t *name, int32_t cap, double *width) {
    if (!g_launch_pid || CACurrentMediaTime() - g_launch_start > 4.0) return -1;
    if (!g_preview_available) return 0;
    g_preview_available = false;
    *width = g_launch_width;
    return bs_write_utf8(g_launch_name, name, cap);
}

int32_t bs_poll_window_changes(void) {
    bool dirty = g_windows_dirty;
    g_windows_dirty = false;
    return dirty;
}

int32_t bs_refresh_windows(void) {
    @autoreleasepool {
        double scan_start = CACurrentMediaTime();
        uint64_t previous[BS_MAX_WINDOWS];
        int previous_count = g_window_count;
        for (int i = 0; i < previous_count; i++) previous[i] = g_windows[i].handle;
        bs_clear_snapshot();
        if (!AXIsProcessTrusted()) {
            return 0;
        }

        CGWindowID visible_wids[1024];
        int32_t has_cg_list = 0;
        NSMutableSet *owners = [NSMutableSet set];
        int32_t visible_wid_count = bs_collect_visible_window_ids(visible_wids, owners, 1024, &has_cg_list);
        bool filter_owners = has_cg_list && owners.count && visible_wid_count < 1024;

        pid_t self_pid = getpid();
        NSWorkspace *ws = [NSWorkspace sharedWorkspace];
        NSRunningApplication *front_app = [ws frontmostApplication];
        pid_t front_pid = front_app ? front_app.processIdentifier : -1;

        // Avoid blocking on AX while an application is still launching.
        if (filter_owners && ![owners containsObject:@(front_pid)]) front_pid = -1;
        bs_observe_app(front_pid);
        uint64_t focused_handle = 0;
        if (front_pid > 0 && !bs_is_own_pid(front_pid)) {
            AXUIElementRef front_ax = AXUIElementCreateApplication(front_pid);
            if (front_ax != NULL) {
                CFTypeRef focused_win = NULL;
                if (AXUIElementCopyAttributeValue(front_ax, kAXFocusedWindowAttribute, &focused_win) != kAXErrorSuccess || focused_win == NULL) {
                    focused_win = NULL;
                    AXUIElementCopyAttributeValue(front_ax, kAXMainWindowAttribute, &focused_win);
                }
                if (focused_win != NULL) {
                    focused_handle = bs_get_handle_for_window(front_pid, (AXUIElementRef)focused_win, 0);
                    CFRelease(focused_win);
                }
                CFRelease(front_ax);
            }
        }

        static NSArray *s_ax_keys = nil;
        static dispatch_once_t s_keys_once;
        dispatch_once(&s_keys_once, ^{
            s_ax_keys = @[(__bridge NSString *)kAXMinimizedAttribute,
                          (__bridge NSString *)kAXRoleAttribute,
                          (__bridge NSString *)kAXSubroleAttribute,
                          (__bridge NSString *)kAXPositionAttribute,
                          (__bridge NSString *)kAXSizeAttribute,
                          (__bridge NSString *)kAXTitleAttribute];
        });

        NSMutableSet<NSNumber *> *observed_pids = [NSMutableSet set];
        if (front_pid > 0 && !bs_is_own_pid(front_pid)) [observed_pids addObject:@(front_pid)];

        NSArray<NSRunningApplication *> *apps = [ws runningApplications];
        for (NSRunningApplication *app in apps) {
            if (g_window_count >= BS_MAX_WINDOWS) break;
            // Filter by PID & visible window ownership FIRST to avoid LaunchServices XPC
            // round-trips (_LSCopyApplicationInformation) on hundreds of background daemons.
            pid_t pid = app.processIdentifier;
            if (bs_is_own_pid(pid)) continue;
            if (filter_owners && ![owners containsObject:@(pid)]) continue;
            if (bs_is_own_app(app)) continue;
            if (app.activationPolicy != NSApplicationActivationPolicyRegular) continue;
            if (app.isHidden) continue;

            AXUIElementRef app_ax = AXUIElementCreateApplication(pid);
            if (app_ax == NULL) continue;

            CFTypeRef windows_ref = NULL;
            AXError err = AXUIElementCopyAttributeValue(app_ax, kAXWindowsAttribute, &windows_ref);
            CFRelease(app_ax);
            if (err != kAXErrorSuccess || windows_ref == NULL) continue;

            bs_observe_app(pid);
            [observed_pids addObject:@(pid)];

            CFArrayRef win_array = (CFArrayRef)windows_ref;
            CFIndex count = CFArrayGetCount(win_array);
            for (CFIndex i = 0; i < count; i++) {
                if (g_window_count >= BS_MAX_WINDOWS) break;
                AXUIElementRef win = (AXUIElementRef)CFArrayGetValueAtIndex(win_array, i);
                if (win == NULL) continue;

                // Skip phantom, off-screen, or non-normal-layer windows (e.g. Finder desktop/hidden helper windows)
                if (_AXUIElementGetWindow != NULL) {
                    CGWindowID wid = 0;
                    if (_AXUIElementGetWindow(win, &wid) != kAXErrorSuccess || wid == 0) {
                        continue;
                    }
                    if (has_cg_list && !bs_contains_wid(visible_wids, visible_wid_count, wid)) {
                        continue;
                    }
                }

                // Read each window in one IPC round trip. Some accessibility
                // providers only implement individual attribute requests.
                CFArrayRef values = NULL;
                AXError read = AXUIElementCopyMultipleAttributeValues(win, (__bridge CFArrayRef)s_ax_keys, 0, &values);
                NSArray *attrs = CFBridgingRelease(values);
                double wx = 0, wy = 0, ww = 0, wh = 0;
                NSString *title = nil;
                if (read != kAXErrorSuccess || attrs.count != s_ax_keys.count) {
                    NSMutableArray *fallback = [NSMutableArray array];
                    for (NSString *key in s_ax_keys) {
                        CFTypeRef value = NULL;
                        AXUIElementCopyAttributeValue(win, (__bridge CFStringRef)key, &value);
                        [fallback addObject:CFBridgingRelease(value) ?: NSNull.null];
                    }
                    attrs = fallback;
                }
                if ([attrs[0] isEqual:@YES] || ![attrs[1] isEqual:(__bridge NSString *)kAXWindowRole] ||
                    ![attrs[2] isEqual:(__bridge NSString *)kAXStandardWindowSubrole]) continue;
                CGPoint pt = CGPointZero;
                CGSize sz = CGSizeZero;
                if (CFGetTypeID((__bridge CFTypeRef)attrs[3]) != AXValueGetTypeID() ||
                    CFGetTypeID((__bridge CFTypeRef)attrs[4]) != AXValueGetTypeID() ||
                    !AXValueGetValue((__bridge AXValueRef)attrs[3], kAXValueCGPointType, &pt) ||
                    !AXValueGetValue((__bridge AXValueRef)attrs[4], kAXValueCGSizeType, &sz)) continue;
                wx = pt.x; wy = pt.y; ww = sz.width; wh = sz.height;
                if ([attrs[5] isKindOfClass:NSString.class]) title = attrs[5];
                if (ww < 50.0 || wh < 50.0) continue;

                uint64_t handle = bs_get_handle_for_window(pid, win, (int32_t)i);

                BSWindowEntry *entry = &g_windows[g_window_count];
                memset(entry, 0, sizeof(*entry));
                entry->handle = handle;
                if ([app.bundleIdentifier isEqualToString:@"com.apple.systempreferences"]) entry->fixed_width = ww;
                entry->newly_visible = true;
                for (int j = 0; j < previous_count; j++) {
                    if (previous[j] == handle) {
                        entry->newly_visible = false;
                        break;
                    }
                }
                entry->pid = pid;
                if (focused_handle == 0 && front_pid > 0 && pid == front_pid) {
                    focused_handle = handle;
                }
                entry->is_focused = (focused_handle != 0 && handle == focused_handle) ? 1 : 0;
                entry->x = wx;
                entry->y = wy;
                entry->w = ww;
                entry->h = wh;
                bs_copy_cstr(entry->app_name, sizeof(entry->app_name), app.localizedName ?: @"App");

                if (title) bs_copy_cstr(entry->title, sizeof(entry->title), title);
                if (entry->title[0] == '\0') {
                    strlcpy(entry->title, entry->app_name, sizeof(entry->title));
                }

                CFRetain(win);
                entry->ax_win = win;
                g_window_count++;
                if (g_launch_pid == pid) {
                    os_log_info(OS_LOG_DEFAULT, "Bloodslides discovered pid=%d after %.1f ms",
                                pid, (CACurrentMediaTime() - g_launch_start) * 1000);
                    g_launch_pid = 0;
                    bs_stop_launch_probe();
                }
            }
            CFRelease(windows_ref);
        }
        bs_prune_observers(observed_pids);

        double scan_ms = (CACurrentMediaTime() - scan_start) * 1000;
        if (scan_ms > 30 || previous_count != g_window_count)
            os_log_info(OS_LOG_DEFAULT, "Bloodslides scan %.1f ms windows=%d", scan_ms, g_window_count);
        bs_warm_shareable_content();
        return g_window_count;
    }
}

uint64_t bs_window_id(int32_t idx) {
    if (idx < 0 || idx >= g_window_count) return 0;
    return g_windows[idx].handle;
}

int32_t bs_window_pid(int32_t idx) {
    if (idx < 0 || idx >= g_window_count) return 0;
    return (int32_t)g_windows[idx].pid;
}

int32_t bs_window_is_focused(int32_t idx) {
    if (idx < 0 || idx >= g_window_count) return 0;
    return g_windows[idx].is_focused;
}

int32_t bs_window_app_name(int32_t idx, uint8_t *buf, int32_t cap) {
    if (idx < 0 || idx >= g_window_count) return 0;
    return bs_write_utf8(g_windows[idx].app_name, buf, cap);
}

int32_t bs_window_title(int32_t idx, uint8_t *buf, int32_t cap) {
    if (idx < 0 || idx >= g_window_count) return 0;
    return bs_write_utf8(g_windows[idx].title, buf, cap);
}

void bs_window_frame(int32_t idx, double *x, double *y, double *w, double *h) {
    if (idx < 0 || idx >= g_window_count) {
        if (x) *x = 0;
        if (y) *y = 0;
        if (w) *w = 0;
        if (h) *h = 0;
        return;
    }
    if (x) *x = g_windows[idx].x;
    if (y) *y = g_windows[idx].y;
    if (w) *w = g_windows[idx].w;
    if (h) *h = g_windows[idx].h;
}

static BSWindowEntry *bs_find_entry(uint64_t handle) {
    for (int32_t i = 0; i < g_window_count; i++) {
        if (g_windows[i].handle == handle) {
            return &g_windows[i];
        }
    }
    return NULL;
}

static Boolean bs_disable_enhanced_ui(pid_t pid, AXUIElementRef *out_app_ax) {
    AXUIElementRef app_ax = AXUIElementCreateApplication(pid);
    if (out_app_ax) *out_app_ax = app_ax;
    if (app_ax == NULL) return false;

    CFTypeRef val = NULL;
    Boolean was_enabled = false;
    if (AXUIElementCopyAttributeValue(app_ax, CFSTR("AXEnhancedUserInterface"), &val) == kAXErrorSuccess && val != NULL) {
        if (CFGetTypeID(val) == CFBooleanGetTypeID() && val == kCFBooleanTrue) {
            was_enabled = true;
            AXUIElementSetAttributeValue(app_ax, CFSTR("AXEnhancedUserInterface"), kCFBooleanFalse);
        }
        CFRelease(val);
    }
    return was_enabled;
}

static void bs_restore_enhanced_ui(AXUIElementRef app_ax, Boolean was_enabled) {
    if (app_ax == NULL) return;
    if (was_enabled) {
        AXUIElementSetAttributeValue(app_ax, CFSTR("AXEnhancedUserInterface"), kCFBooleanTrue);
    }
    CFRelease(app_ax);
}


static const double BS_ANIM_EPS = 1.5;

typedef struct {
    uint64_t handle;
    BSRect target;
} BSStagedFrame;

typedef struct {
    uint64_t handle;
    pid_t pid;
    AXUIElementRef ax_win;
    BSRect start;
    BSRect current;
    BSRect target;
    int32_t active;
    bool place_once;
} BSAnimItem;

#import "snapshot.h"

typedef struct {
    pid_t pid;
    AXUIElementRef app_ax;
    Boolean was_enhanced;
} BSAnimAppEnhanced;

static BSStagedFrame g_staged_frames[BS_MAX_WINDOWS];
static int32_t g_staged_count = 0;

static pthread_mutex_t g_anim_lock = PTHREAD_MUTEX_INITIALIZER;
static dispatch_queue_t g_anim_queue = nil;
static BSAnimItem g_anim_items[BS_MAX_WINDOWS];
static int32_t g_anim_count = 0;
static BSAnimAppEnhanced g_anim_apps[BS_MAX_WINDOWS];
static int32_t g_anim_app_count = 0;
static uint64_t g_anim_generation = 0;
static int32_t g_anim_done_pending = 0;

static void bs_ensure_anim_queue(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        dispatch_queue_attr_t attr = dispatch_queue_attr_make_with_qos_class(
            DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0);
        g_anim_queue = dispatch_queue_create("com.bloodslides.frame-anim", attr);
    });
}

// Only called on g_anim_queue.
static void bs_anim_restore_apps_on_queue(void) {
    for (int32_t i = 0; i < g_anim_app_count; i++) {
        bs_restore_enhanced_ui(g_anim_apps[i].app_ax, g_anim_apps[i].was_enhanced);
        g_anim_apps[i].app_ax = NULL;
    }
    g_anim_app_count = 0;
}

static void bs_deactivate_anim_handle(uint64_t handle) {
    pthread_mutex_lock(&g_anim_lock);
    for (int32_t i = 0; i < g_anim_count; i++) {
        if (g_anim_items[i].handle == handle) {
            g_anim_items[i].active = 0;
        }
    }
    pthread_mutex_unlock(&g_anim_lock);
}

static void bs_stop_animations_sync(void) {
    bs_clear_overlay();
    pthread_mutex_lock(&g_anim_lock);
    g_anim_generation++;
    for (int32_t i = 0; i < g_anim_count; i++) {
        if (g_anim_items[i].ax_win != NULL) {
            CFRelease(g_anim_items[i].ax_win);
            g_anim_items[i].ax_win = NULL;
        }
    }
    g_anim_count = 0;
    g_anim_done_pending = 0;
    pthread_mutex_unlock(&g_anim_lock);

    if (g_anim_queue != nil) {
        dispatch_sync(g_anim_queue, ^{
            bs_anim_restore_apps_on_queue();
        });
    }
}

static void bs_apply_ax_frame_step(AXUIElementRef ax_win, BSRect prev, BSRect next, bool final_step) {
    if (ax_win == NULL) return;
    CGPoint pt = CGPointMake(next.x, next.y);
    CGSize sz = CGSizeMake(next.w, next.h);
    AXValueRef pos_val = AXValueCreate(kAXValueCGPointType, &pt);
    AXValueRef size_val = AXValueCreate(kAXValueCGSizeType, &sz);

    bool move = final_step || fabs(next.x - prev.x) > 0.5 || fabs(next.y - prev.y) > 0.5;
    bool resize = final_step || fabs(next.w - prev.w) > 0.5 || fabs(next.h - prev.h) > 0.5;
    BSAxOrder order = bs_ax_frame_order(prev, next);
    if (resize && order != BS_AX_ORDER_POS_THEN_SIZE)
        AXUIElementSetAttributeValue(ax_win, kAXSizeAttribute, size_val);
    if (move) AXUIElementSetAttributeValue(ax_win, kAXPositionAttribute, pos_val);
    if (resize && order != BS_AX_ORDER_SIZE_THEN_POS)
        AXUIElementSetAttributeValue(ax_win, kAXSizeAttribute, size_val);

    if (pos_val) CFRelease(pos_val);
    if (size_val) CFRelease(size_val);
}

static int32_t bs_apply_instant_frame(AXUIElementRef ax_win, BSRect target, bool unparking) {
    if (ax_win == NULL) return 0;
    CGPoint pt = CGPointMake(target.x, target.y);
    CGSize sz = CGSizeMake(target.w, target.h);
    AXValueRef pos_val = AXValueCreate(kAXValueCGPointType, &pt);
    AXValueRef size_val = AXValueCreate(kAXValueCGSizeType, &sz);

    AXError e1 = AXUIElementSetAttributeValue(ax_win, kAXPositionAttribute, pos_val);
    AXError e2 = AXUIElementSetAttributeValue(ax_win, kAXSizeAttribute, size_val);
    if (unparking) {
        // Re-apply once when restoring from the parking corner in case macOS clamped the first move.
        AXUIElementSetAttributeValue(ax_win, kAXPositionAttribute, pos_val);
        AXUIElementSetAttributeValue(ax_win, kAXSizeAttribute, size_val);
    }

    if (pos_val) CFRelease(pos_val);
    if (size_val) CFRelease(size_val);
    return (e1 == kAXErrorSuccess || e2 == kAXErrorSuccess) ? 1 : 0;
}

int32_t bs_set_window_frame(uint64_t handle, double x, double y, double w, double h) {
    bs_deactivate_anim_handle(handle);
    BSWindowEntry *entry = bs_find_entry(handle);
    if (entry == NULL || entry->ax_win == NULL) return 0;

    bool unparking = bs_has_pre_park(handle) != 0;
    AXUIElementRef app_ax = NULL;
    Boolean enhanced = bs_disable_enhanced_ui(entry->pid, &app_ax);
    int32_t ok = bs_apply_instant_frame(entry->ax_win, (BSRect){x, y, w, h}, unparking);
    bs_restore_enhanced_ui(app_ax, enhanced);

    entry->x = x;
    entry->y = y;
    entry->w = w;
    entry->h = h;
    bs_clear_pre_park(handle);
    return ok;
}

void bs_begin_frame_batch(void) {
    g_staged_count = 0;
}

void bs_stage_window_frame(uint64_t handle, double x, double y, double w, double h) {
    for (int32_t i = 0; i < g_staged_count; i++) {
        if (g_staged_frames[i].handle == handle) {
            g_staged_frames[i].target = (BSRect){x, y, w, h};
            return;
        }
    }
    if (g_staged_count < BS_MAX_WINDOWS) {
        g_staged_frames[g_staged_count].handle = handle;
        g_staged_frames[g_staged_count].target = (BSRect){x, y, w, h};
        g_staged_count++;
    }
}

int32_t bs_poll_animation_done(void) {
    int32_t done = 0;
    pthread_mutex_lock(&g_anim_lock);
    if (g_anim_done_pending) {
        done = 1;
        g_anim_done_pending = 0;
    }
    pthread_mutex_unlock(&g_anim_lock);
    return done;
}

static uint64_t g_deferred_raises[BS_MAX_WINDOWS];
static int32_t g_deferred_raise_count = 0;
static uint64_t g_deferred_focus_handle = 0;

static int32_t bs_raise_window_now(uint64_t handle);
static int32_t bs_focus_window_now(uint64_t handle);

static void bs_flush_deferred_focus(void) {
    int32_t raise_count = g_deferred_raise_count;
    uint64_t raises[BS_MAX_WINDOWS];
    for (int32_t i = 0; i < raise_count; i++) raises[i] = g_deferred_raises[i];
    uint64_t focus_h = g_deferred_focus_handle;
    g_deferred_raise_count = 0;
    g_deferred_focus_handle = 0;
    for (int32_t i = 0; i < raise_count; i++) {
        bs_raise_window_now(raises[i]);
    }
    if (focus_h != 0) {
        bs_focus_window_now(focus_h);
    }
}

// Each window advances on its own clock against a common start time.
// Neither a busy AppKit main loop nor a sibling blocked in AX can hold
// the next frame hostage. Skip missed deadlines instead of queueing writes.
static void bs_run_window(uint64_t generation, int index, double start, double interval) {
    double progress = 0, worst = 0;
    int writes = 0;
    pid_t pid = 0;
    for (;;) {
        double now = CACurrentMediaTime();
        double deadline = start + (floor((now - start) / interval) + 1) * interval;
        if (deadline > now) bs_sleep_until(deadline);
        now = CACurrentMediaTime();
        progress = bs_anim_progress(now - start, progress, BS_ANIM_DURATION);
        bool done = progress >= 1;
        pthread_mutex_lock(&g_anim_lock);
        BSAnimItem *item = &g_anim_items[index];
        if (generation != g_anim_generation || !item->active) {
            pthread_mutex_unlock(&g_anim_lock);
            return;
        }
        if (item->place_once) {
            done = true;
            progress = 1;
        }
        pid = item->pid;
        BSRect prev = item->current;
        BSRect next = bs_lerp_rect(item->start, item->target, progress);
        item->current = next;
        AXUIElementRef win = item->ax_win;
        CFRetain(win);
        pthread_mutex_unlock(&g_anim_lock);

        if (done || !bs_rect_approx_equal(prev, next, 0)) {
            bs_apply_ax_frame_step(win, prev, next, done);
            worst = fmax(worst, CACurrentMediaTime() - now);
            writes++;
        }
        CFRelease(win);
        if (done) break;
    }
    os_log_info(OS_LOG_DEFAULT, "Bloodslides pid=%d frames=%d elapsed=%.1f ms slowest AX=%.1f ms",
                pid, writes, (CACurrentMediaTime() - start) * 1000, worst * 1000);
}

// System Settings has a fixed column width. Reserve its measured width
// before the first frame, so the other column doesn't reverse direction.
static void bs_fit_settings_column(void) {
    BSStagedFrame *left = &g_staged_frames[0], *right = &g_staged_frames[1];
    if (left->target.x > right->target.x) {
        BSStagedFrame *tmp = left; left = right; right = tmp;
    }
    BSWindowEntry *a = bs_find_entry(left->handle), *b = bs_find_entry(right->handle);
    if (!a || !b) return;
    bs_fit_columns(&left->target, &right->target, a->fixed_width, b->fixed_width);
}

int32_t bs_commit_frame_batch(int32_t animate) {
    @autoreleasepool {
        int32_t count = g_staged_count;
        g_staged_count = 0;
        if (count <= 0) return 0;

        if (count == 2) bs_fit_settings_column();
        double top = 0;
        bs_get_screen_bounds(0, NULL, &top, NULL, NULL);
        bool allow_anim = (animate != 0) && !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
        double px = 0.0, py = 0.0;
        bs_get_parking_point(&px, &py);

        bs_clear_overlay();
        // Freeze the old pass before sampling any windows. Otherwise a slow
        // AX read can let earlier windows run ahead of their new start frame.
        pthread_mutex_lock(&g_anim_lock);
        uint64_t my_gen = ++g_anim_generation;
        pthread_mutex_unlock(&g_anim_lock);

        BSAnimItem next_items[BS_MAX_WINDOWS];
        int32_t next_count = 0;

        typedef struct {
            uint64_t handle;
            pid_t pid;
            AXUIElementRef ax_win;
            BSRect target;
            bool unparking;
        } BSInstantItem;
        BSInstantItem instant_items[BS_MAX_WINDOWS];
        int32_t instant_count = 0;

        for (int32_t i = 0; i < count; i++) {
            uint64_t handle = g_staged_frames[i].handle;
            BSRect target = g_staged_frames[i].target;
            BSWindowEntry *entry = bs_find_entry(handle);
            if (entry == NULL || entry->ax_win == NULL) continue;

            // Place a new window once on its own worker. Launch-time AX
            // delays must not postpone the existing window's first frame.
            bool place_once = entry->newly_visible;
            entry->newly_visible = false;
            // Retarget seamlessly from the current interpolated frame if already animating.
            bool found_running = false;
            BSRect cur = {entry->x, entry->y, entry->w, entry->h};
            pthread_mutex_lock(&g_anim_lock);
            for (int32_t j = 0; j < g_anim_count; j++) {
                if (g_anim_items[j].handle == handle && g_anim_items[j].active) {
                    cur = g_anim_items[j].current;
                    found_running = true;
                    break;
                }
            }
            pthread_mutex_unlock(&g_anim_lock);

            // Fast-path parked or non-animated windows without redundant AX reads.
            bool is_parked = bs_has_pre_park(handle) != 0 || bs_is_near_parking(cur, px, py);
            if (!allow_anim || is_parked || cur.w < 50.0 || cur.h < 50.0) {
                bs_deactivate_anim_handle(handle);
                CFRetain(entry->ax_win);
                instant_items[instant_count].handle = handle;
                instant_items[instant_count].pid = entry->pid;
                instant_items[instant_count].ax_win = entry->ax_win;
                instant_items[instant_count].target = target;
                instant_items[instant_count].unparking = is_parked;
                instant_count++;
                entry->x = target.x;
                entry->y = target.y;
                entry->w = target.w;
                entry->h = target.h;
                bs_clear_pre_park(handle);
                continue;
            }

            if (!found_running && !place_once) {
                double cx = entry->x, cy = entry->y, cw = entry->w, ch = entry->h;
                bs_get_window_rect(entry->ax_win, &cx, &cy, &cw, &ch);
                cur = (BSRect){cx, cy, cw > 0.0 ? cw : entry->w, ch > 0.0 ? ch : entry->h};
            }

            // macOS clamps standard windows below the menu bar. Preserve accepted
            // bounds instead of re-capturing and zooming an already-placed tile.
            if (!place_once) {
                target = bs_clamp_target_to_menubar(cur, target, top, BS_ANIM_EPS);
            }
            if (bs_rect_approx_equal(cur, target, BS_ANIM_EPS)) {
                bs_deactivate_anim_handle(handle);
                entry->x = cur.x;
                entry->y = cur.y;
                entry->w = cur.w;
                entry->h = cur.h;
                bs_clear_pre_park(handle);
                continue;
            }

            CFRetain(entry->ax_win);
            next_items[next_count].handle = handle;
            next_items[next_count].pid = entry->pid;
            next_items[next_count].ax_win = entry->ax_win;
            next_items[next_count].start = cur;
            next_items[next_count].current = cur;
            next_items[next_count].target = target;
            next_items[next_count].active = 1;
            next_items[next_count].place_once = place_once;
            next_count++;

            entry->x = target.x;
            entry->y = target.y;
            entry->w = target.w;
            entry->h = target.h;
            bs_clear_pre_park(handle);
        }

        // Execute instant/unparked snaps in parallel across PIDs (toggling AXEnhancedUserInterface once per PID).
        if (instant_count > 0) {
            pid_t unique_pids[BS_MAX_WINDOWS];
            int32_t unique_pid_count = 0;
            for (int32_t i = 0; i < instant_count; i++) {
                pid_t p = instant_items[i].pid;
                bool seen = false;
                for (int32_t j = 0; j < unique_pid_count; j++) {
                    if (unique_pids[j] == p) { seen = true; break; }
                }
                if (!seen) unique_pids[unique_pid_count++] = p;
            }
            BSInstantItem *items_ptr = instant_items;
            pid_t *pids_ptr = unique_pids;
            dispatch_apply((size_t)unique_pid_count, DISPATCH_APPLY_AUTO, ^(size_t pid_idx) {
                pid_t p = pids_ptr[pid_idx];
                AXUIElementRef app_ax = NULL;
                Boolean enhanced = bs_disable_enhanced_ui(p, &app_ax);
                for (int32_t i = 0; i < instant_count; i++) {
                    if (items_ptr[i].pid == p) {
                        bs_apply_instant_frame(items_ptr[i].ax_win, items_ptr[i].target, items_ptr[i].unparking);
                    }
                }
                bs_restore_enhanced_ui(app_ax, enhanced);
            });
            for (int32_t i = 0; i < instant_count; i++) {
                CFRelease(instant_items[i].ax_win);
            }
        }

        double interval = 1.0 / MAX(60, NSScreen.screens.firstObject.maximumFramesPerSecond);
        bs_ensure_anim_queue();

        pthread_mutex_lock(&g_anim_lock);
        for (int32_t i = 0; i < g_anim_count; i++) {
            if (g_anim_items[i].ax_win != NULL) {
                CFRelease(g_anim_items[i].ax_win);
                g_anim_items[i].ax_win = NULL;
            }
        }
        g_anim_count = next_count;
        for (int32_t i = 0; i < next_count; i++) {
            g_anim_items[i] = next_items[i];
        }

        g_anim_done_pending = 0;
        pthread_mutex_unlock(&g_anim_lock);

        if (next_count == 0) {
            dispatch_async(g_anim_queue, ^{
                bs_anim_restore_apps_on_queue();
            });
            return 0;
        }

        uint64_t focused_handle = 0;
        for (int32_t i = 0; i < g_window_count; i++) {
            if (g_windows[i].is_focused) { focused_handle = g_windows[i].handle; break; }
        }
        g_deferred_raise_count = 0;
        g_deferred_focus_handle = 0;

        bs_prepare_overlay(next_items, next_count, focused_handle, ^(BOOL snapshot) {
          double presented = CACurrentMediaTime();
          if (snapshot) {
              os_log_info(OS_LOG_DEFAULT, "Bloodslides snapshot transition windows=%d", next_count);
              uint64_t token = bs_overlay_generation;
              dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 450 * NSEC_PER_MSEC),
                             dispatch_get_main_queue(), ^{
                  if (token == bs_overlay_generation) bs_clear_overlay();
              });
          }
          // Flush any raise/focus calls deferred while capturing so z-order never flashes pre-split.
          bs_flush_deferred_focus();
          dispatch_async(g_anim_queue, ^{
            bs_anim_restore_apps_on_queue();

            pid_t pids[BS_MAX_WINDOWS];
            int32_t pid_count = 0;
            pthread_mutex_lock(&g_anim_lock);
            if (g_anim_generation != my_gen || g_anim_count == 0) {
                pthread_mutex_unlock(&g_anim_lock);
                return;
            }
            for (int32_t i = 0; i < g_anim_count; i++) {
                pid_t p = g_anim_items[i].pid;
                bool seen = false;
                for (int32_t j = 0; j < pid_count; j++) {
                    if (pids[j] == p) { seen = true; break; }
                }
                if (!seen && pid_count < BS_MAX_WINDOWS) {
                    pids[pid_count++] = p;
                }
            }
            pthread_mutex_unlock(&g_anim_lock);

            // Disable AXEnhancedUserInterface in parallel across PIDs.
            BSAnimAppEnhanced enhanced_buf[BS_MAX_WINDOWS];
            pid_t *pids_ptr = pids;
            BSAnimAppEnhanced *enh_ptr = enhanced_buf;
            dispatch_apply((size_t)pid_count, DISPATCH_APPLY_AUTO, ^(size_t pi) {
                AXUIElementRef app_ax = NULL;
                Boolean was_enh = bs_disable_enhanced_ui(pids_ptr[pi], &app_ax);
                enh_ptr[pi].pid = pids_ptr[pi];
                enh_ptr[pi].app_ax = app_ax;
                enh_ptr[pi].was_enhanced = was_enh;
            });
            for (int32_t i = 0; i < pid_count; i++) {
                if (enhanced_buf[i].app_ax != NULL && g_anim_app_count < BS_MAX_WINDOWS) {
                    g_anim_apps[g_anim_app_count++] = enhanced_buf[i];
                }
            }

            double start = CACurrentMediaTime();
            dispatch_apply(next_count, DISPATCH_APPLY_AUTO, ^(size_t index) {
                if (!snapshot) {
                    bs_run_window(my_gen, (int)index, start, interval);
                    return;
                }
                pthread_mutex_lock(&g_anim_lock);
                BSAnimItem tile = g_anim_items[index];
                bool valid = my_gen == g_anim_generation && tile.active;
                if (valid) CFRetain(tile.ax_win);
                pthread_mutex_unlock(&g_anim_lock);
                if (!valid) return;
                // With the fast-out curve, the expanding clip covers >85% of the destination
                // by 38%, giving heavy apps ~85ms to finish reflowing before the fade begins.
                if (!tile.place_once && tile.target.w * tile.target.h > tile.start.w * tile.start.h) {
                    bs_sleep_until(presented + BS_SNAPSHOT_DURATION * 0.38);
                }
                pthread_mutex_lock(&g_anim_lock);
                valid = my_gen == g_anim_generation && g_anim_items[index].active;
                if (valid) g_anim_items[index].current = tile.target;
                pthread_mutex_unlock(&g_anim_lock);
                if (valid) bs_apply_ax_frame_step(tile.ax_win, tile.start, tile.target, true);
                CFRelease(tile.ax_win);
            });
            bs_anim_restore_apps_on_queue();
            if (snapshot) {
                bs_sleep_until(presented + BS_SNAPSHOT_DURATION);
            }
            pthread_mutex_lock(&g_anim_lock);
            if (my_gen == g_anim_generation) {
                for (int i = 0; i < g_anim_count; i++) {
                    CFRelease(g_anim_items[i].ax_win);
                    g_anim_items[i].ax_win = NULL;
                }
                g_anim_count = 0;
                if (snapshot) dispatch_async(dispatch_get_main_queue(), ^{
                    if (my_gen == g_anim_generation) bs_clear_overlay();
                });
                g_anim_done_pending = 1;
                bs_signal_wake();
            }
            pthread_mutex_unlock(&g_anim_lock);
          });
        });

        return 1;
    }
}

int32_t bs_get_window_frame_by_handle(uint64_t handle, double *x, double *y, double *w, double *h) {
    BSWindowEntry *entry = bs_find_entry(handle);
    if (entry == NULL) {
        if (x) *x = 0.0;
        if (y) *y = 0.0;
        if (w) *w = 0.0;
        if (h) *h = 0.0;
        return 0;
    }
    if (entry->ax_win != NULL) {
        double ax = entry->x, ay = entry->y, aw = entry->w, ah = entry->h;
        bs_get_window_rect(entry->ax_win, &ax, &ay, &aw, &ah);
        entry->x = ax;
        entry->y = ay;
        if (aw > 0.0) entry->w = aw;
        if (ah > 0.0) entry->h = ah;
    }
    if (x) *x = entry->x;
    if (y) *y = entry->y;
    if (w) *w = entry->w;
    if (h) *h = entry->h;
    return 1;
}

static int32_t bs_raise_window_now(uint64_t handle) {
    BSWindowEntry *entry = bs_find_entry(handle);
    return entry && entry->ax_win &&
        AXUIElementPerformAction(entry->ax_win, kAXRaiseAction) == kAXErrorSuccess;
}

int32_t bs_raise_window(uint64_t handle) {
    if (bs_overlay_capturing) {
        if (g_deferred_raise_count < BS_MAX_WINDOWS) {
            g_deferred_raises[g_deferred_raise_count++] = handle;
        }
        return 1;
    }
    return bs_raise_window_now(handle);
}

static int32_t bs_focus_window_now(uint64_t handle) {
    @autoreleasepool {
        BSWindowEntry *entry = bs_find_entry(handle);
        if (entry == NULL || entry->ax_win == NULL) return 0;

        NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:entry->pid];
        if (app != nil) {
            if (app.isHidden) {
                [app unhide];
            }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
            [app activateWithOptions:(NSApplicationActivateAllWindows | NSApplicationActivateIgnoringOtherApps)];
#pragma clang diagnostic pop
        }

        AXUIElementRef app_ax = AXUIElementCreateApplication(entry->pid);
        if (app_ax != NULL) {
            AXUIElementSetAttributeValue(app_ax, kAXFrontmostAttribute, kCFBooleanTrue);
            CFRelease(app_ax);
        }

        AXUIElementSetAttributeValue(entry->ax_win, kAXMainAttribute, kCFBooleanTrue);
        AXUIElementSetAttributeValue(entry->ax_win, kAXFocusedAttribute, kCFBooleanTrue);
        AXUIElementPerformAction(entry->ax_win, kAXRaiseAction);
        return 1;
    }
}

int32_t bs_focus_window(uint64_t handle) {
    if (bs_overlay_capturing) {
        g_deferred_focus_handle = handle;
        return 1;
    }
    return bs_focus_window_now(handle);
}

int32_t bs_park_window(uint64_t handle) {
    bs_deactivate_anim_handle(handle);
    BSWindowEntry *entry = bs_find_entry(handle);
    if (entry == NULL || entry->ax_win == NULL) return 0;

    double px = 0.0, py = 0.0;
    bs_get_parking_point(&px, &py);
    // Already parked windows don't need another round trip during a split.
    if (bs_has_pre_park(handle) && entry->x >= px - 2.0 && entry->y >= py - 2.0) return 1;
    // Only record pre-park position if window isn't already sitting in the parking corner
    if (entry->x < px - 40.0 || entry->y < py - 40.0) {
        bs_record_pre_park(handle, entry->x, entry->y, entry->w, entry->h);
    }

    AXUIElementRef app_ax = NULL;
    Boolean enhanced = bs_disable_enhanced_ui(entry->pid, &app_ax);

    CGPoint pt = CGPointMake(px, py);
    AXValueRef pos_val = AXValueCreate(kAXValueCGPointType, &pt);
    AXError e = AXUIElementSetAttributeValue(entry->ax_win, kAXPositionAttribute, pos_val);
    if (pos_val) CFRelease(pos_val);
    bs_restore_enhanced_ui(app_ax, enhanced);
    if (e == kAXErrorSuccess) {
        entry->x = px;
        entry->y = py;
    }
    return (e == kAXErrorSuccess) ? 1 : 0;
}

static uint64_t g_staged_parks[BS_MAX_WINDOWS];
static int32_t g_staged_park_count = 0;

void bs_stage_park_window(uint64_t handle) {
    for (int32_t i = 0; i < g_staged_park_count; i++) {
        if (g_staged_parks[i] == handle) return;
    }
    if (g_staged_park_count < BS_MAX_WINDOWS) {
        g_staged_parks[g_staged_park_count++] = handle;
    }
}

int32_t bs_commit_park_batch(void) {
    int32_t count = g_staged_park_count;
    g_staged_park_count = 0;
    if (count <= 0) return 0;

    double px = 0.0, py = 0.0;
    bs_get_parking_point(&px, &py);

    typedef struct {
        BSWindowEntry *entry;
        pid_t pid;
        AXUIElementRef ax_win;
    } BSParkTask;
    BSParkTask tasks[BS_MAX_WINDOWS];
    int32_t task_count = 0;

    for (int32_t i = 0; i < count; i++) {
        uint64_t handle = g_staged_parks[i];
        bs_deactivate_anim_handle(handle);
        BSWindowEntry *entry = bs_find_entry(handle);
        if (entry == NULL || entry->ax_win == NULL) continue;
        if (bs_has_pre_park(handle) && entry->x >= px - 2.0 && entry->y >= py - 2.0) continue;
        if (entry->x < px - 40.0 || entry->y < py - 40.0) {
            bs_record_pre_park(handle, entry->x, entry->y, entry->w, entry->h);
        }
        CFRetain(entry->ax_win);
        tasks[task_count].entry = entry;
        tasks[task_count].pid = entry->pid;
        tasks[task_count].ax_win = entry->ax_win;
        task_count++;
    }
    if (task_count == 0) return 0;

    pid_t unique_pids[BS_MAX_WINDOWS];
    int32_t unique_pid_count = 0;
    for (int32_t i = 0; i < task_count; i++) {
        pid_t p = tasks[i].pid;
        bool seen = false;
        for (int32_t j = 0; j < unique_pid_count; j++) {
            if (unique_pids[j] == p) { seen = true; break; }
        }
        if (!seen) unique_pids[unique_pid_count++] = p;
    }

    BSParkTask *tasks_ptr = tasks;
    pid_t *pids_ptr = unique_pids;
    dispatch_apply((size_t)unique_pid_count, DISPATCH_APPLY_AUTO, ^(size_t pid_idx) {
        pid_t p = pids_ptr[pid_idx];
        AXUIElementRef app_ax = NULL;
        Boolean enhanced = bs_disable_enhanced_ui(p, &app_ax);
        CGPoint pt = CGPointMake(px, py);
        AXValueRef pos_val = AXValueCreate(kAXValueCGPointType, &pt);
        for (int32_t i = 0; i < task_count; i++) {
            if (tasks_ptr[i].pid == p) {
                AXError e = AXUIElementSetAttributeValue(tasks_ptr[i].ax_win, kAXPositionAttribute, pos_val);
                if (e == kAXErrorSuccess) {
                    tasks_ptr[i].entry->x = px;
                    tasks_ptr[i].entry->y = py;
                }
            }
        }
        if (pos_val) CFRelease(pos_val);
        bs_restore_enhanced_ui(app_ax, enhanced);
    });

    for (int32_t i = 0; i < task_count; i++) {
        CFRelease(tasks[i].ax_win);
    }
    return task_count;
}

void bs_restore_all_parked(void) {
    @autoreleasepool {
        bs_stop_animations_sync();
        if (!AXIsProcessTrusted()) return;
        bs_refresh_windows();

        double vx = 0.0, vy = 25.0, vw = 1440.0, vh = 875.0;
        bs_get_screen_bounds(0, &vx, &vy, &vw, &vh);
        double px = 0.0, py = 0.0;
        bs_get_parking_point(&px, &py);

        for (int32_t i = 0; i < g_window_count; i++) {
            uint64_t h = g_windows[i].handle;
            double rx = vx, ry = vy, rw = vw, rh = vh;
            int32_t had_record = bs_take_pre_park(h, &rx, &ry, &rw, &rh);
            int32_t near_corner = (g_windows[i].x >= px - 60.0 && g_windows[i].y >= py - 60.0);
            if (!had_record && !near_corner) continue;

            if (!had_record || rw < 100.0 || rh < 100.0 || rx >= px - 60.0 || ry >= py - 60.0) {
                rx = vx;
                ry = vy;
                rw = g_windows[i].w >= 100.0 ? g_windows[i].w : vw;
                rh = g_windows[i].h >= 100.0 ? g_windows[i].h : vh;
                if (rw > vw) rw = vw;
                if (rh > vh) rh = vh;
            }
            bs_set_window_frame(h, rx, ry, rw, rh);
        }
        g_parked_count = 0;
    }
}

static uint32_t bs_cgevent_mod_mask(CGEventFlags flags) {
    uint32_t out = 0;
    if (flags & kCGEventFlagMaskControl)   out |= 1u;
    if (flags & kCGEventFlagMaskAlternate) out |= 2u;
    if (flags & kCGEventFlagMaskShift)     out |= 4u;
    if (flags & kCGEventFlagMaskCommand)   out |= 8u;
    return out;
}

static CGEventRef bs_event_tap_callback(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *refcon) {
    (void)proxy;
    (void)refcon;
    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        if (g_event_tap != NULL) {
            CGEventTapEnable(g_event_tap, true);
        }
        return event;
    }
    if (atomic_load(&g_recording_shortcut)) return event;
    if (type == kCGEventFlagsChanged) {
        uint32_t kc = (uint32_t)CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode);
        uint32_t mods = bs_cgevent_mod_mask(CGEventGetFlags(event));
        pthread_mutex_lock(&g_shortcut_lock);
        uint32_t slide_mask = g_slide_mod_mask;
        pthread_mutex_unlock(&g_shortcut_lock);
        bool hit = false;
        if ((slide_mask & 1u) && (kc == kVK_Control || kc == kVK_RightControl) && (mods & 1u)) hit = true;
        if ((slide_mask & 2u) && (kc == kVK_Option || kc == kVK_RightOption) && (mods & 2u)) hit = true;
        if ((slide_mask & 4u) && (kc == kVK_Shift || kc == kVK_RightShift) && (mods & 4u)) hit = true;
        if ((slide_mask & 8u) && (kc == kVK_Command || kc == kVK_RightCommand) && (mods & 8u)) hit = true;
        if (hit) {
            bs_request_slide_audio(BSPrewarm);
        }
        return event;
    }
    if (type != kCGEventKeyDown) {
        return event;
    }

    uint32_t mods = bs_cgevent_mod_mask(CGEventGetFlags(event));
    if (mods == 0) {
        return event;
    }
    uint32_t kc = (uint32_t)CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode);
    uint32_t matched_id = 0;

    pthread_mutex_lock(&g_shortcut_lock);
    for (int32_t i = 0; i < g_shortcut_count; i++) {
        if (g_shortcuts[i].keycode == kc && g_shortcuts[i].mod_mask == mods) {
            matched_id = g_shortcuts[i].event_id;
            break;
        }
    }
    pthread_mutex_unlock(&g_shortcut_lock);

    if (matched_id != 0) {
        int64_t autorepeat = CGEventGetIntegerValueField(event, kCGKeyboardEventAutorepeat);
        if (autorepeat == 0) {
            bs_push_hotkey_event((int32_t)matched_id);
        }
        return NULL;
    }
    return event;
}

static void *bs_tap_thread_main(void *arg) {
    CFMachPortRef tap = (CFMachPortRef)arg;
    CFRunLoopSourceRef source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0);
    CFRunLoopRef rl = CFRunLoopGetCurrent();
    CFRunLoopAddSource(rl, source, kCFRunLoopCommonModes);
    CGEventTapEnable(tap, true);

    pthread_mutex_lock(&g_tap_lock);
    g_tap_runloop = (CFRunLoopRef)CFRetain(rl);
    pthread_cond_signal(&g_tap_cond);
    pthread_mutex_unlock(&g_tap_lock);

    CFRunLoopRun();

    CFRunLoopRemoveSource(rl, source, kCFRunLoopCommonModes);
    CFRelease(source);
    return NULL;
}

static int32_t bs_start_event_tap(void) {
    pthread_mutex_lock(&g_tap_lock);
    if (g_tap_running) {
        if (g_event_tap != NULL && !CGEventTapIsEnabled(g_event_tap)) {
            CGEventTapEnable(g_event_tap, true);
        }
        pthread_mutex_unlock(&g_tap_lock);
        return 1;
    }
    CGEventMask mask = CGEventMaskBit(kCGEventKeyDown) | CGEventMaskBit(kCGEventFlagsChanged);
    CFMachPortRef tap = CGEventTapCreate(
        kCGSessionEventTap,
        kCGHeadInsertEventTap,
        kCGEventTapOptionDefault,
        mask,
        bs_event_tap_callback,
        NULL
    );
    if (tap == NULL) {
        pthread_mutex_unlock(&g_tap_lock);
        return 0;
    }
    g_event_tap = tap;
    g_tap_runloop = NULL;
    if (pthread_create(&g_tap_thread, NULL, bs_tap_thread_main, (void *)tap) != 0) {
        CFMachPortInvalidate(tap);
        CFRelease(tap);
        g_event_tap = NULL;
        pthread_mutex_unlock(&g_tap_lock);
        return 0;
    }
    while (g_tap_runloop == NULL) {
        pthread_cond_wait(&g_tap_cond, &g_tap_lock);
    }
    g_tap_running = 1;
    pthread_mutex_unlock(&g_tap_lock);
    return 1;
}

static void bs_stop_event_tap(void) {
    pthread_mutex_lock(&g_tap_lock);
    if (!g_tap_running) {
        pthread_mutex_unlock(&g_tap_lock);
        return;
    }
    CFRunLoopRef rl = g_tap_runloop;
    CFMachPortRef tap = g_event_tap;
    pthread_t th = g_tap_thread;
    g_tap_running = 0;
    g_tap_runloop = NULL;
    g_event_tap = NULL;
    pthread_mutex_unlock(&g_tap_lock);

    if (tap != NULL) {
        CGEventTapEnable(tap, false);
    }
    if (rl != NULL) {
        CFRunLoopStop(rl);
    }
    pthread_join(th, NULL);
    if (rl != NULL) {
        CFRelease(rl);
    }
    if (tap != NULL) {
        CFMachPortInvalidate(tap);
        CFRelease(tap);
    }
}

// Load the private framework optionally so keyboard switching stays available
// if macOS removes the API. Callbacks can run off the main thread.
typedef int (*BSFrameCallback)(void *, BSContact *, int, double, int);
static CFArrayRef g_devices;
static BSSwipe *g_swipes;
static pthread_mutex_t g_swipe_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_mutex_t g_swipe_ctrl_lock = PTHREAD_MUTEX_INITIALIZER;
static void (*bs_unregister_frame)(void *, BSFrameCallback);
static void (*bs_stop_device)(void *);
static int32_t g_swipes_enabled = 0;
static uint64_t g_swipe_gen = 0;
static int32_t g_swipe_observers_installed = 0;
static IONotificationPortRef g_mt_notify_port = NULL;
static io_iterator_t g_mt_matched_iter = IO_OBJECT_NULL;
static io_iterator_t g_mt_terminated_iter = IO_OBJECT_NULL;

static int bs_contact_frame(void *device, BSContact *contacts, int count, double now, int frame) {
    (void)frame;
    pthread_mutex_lock(&g_swipe_lock);
    if (g_devices) {
        CFIndex i = CFArrayGetFirstIndexOfValue(g_devices, CFRangeMake(0, CFArrayGetCount(g_devices)), device);
        if (i != kCFNotFound) {
            bool tracking = g_swipes[i].tracking;
            int code = bs_swipe_frame(&g_swipes[i], contacts, count, now);
            if (!tracking && g_swipes[i].tracking) bs_request_slide_audio(BSPrewarm);
            if (code) bs_push_hotkey_event(code);
        }
    }
    pthread_mutex_unlock(&g_swipe_lock);
    return 0;
}

static void bs_stop_swipes_locked(void) {
    pthread_mutex_lock(&g_swipe_lock);
    CFArrayRef devices = g_devices;
    g_devices = NULL;
    free(g_swipes);
    g_swipes = NULL;
    pthread_mutex_unlock(&g_swipe_lock);
    if (!devices) return;
    for (CFIndex i = 0; i < CFArrayGetCount(devices); i++) {
        void *device = (void *)CFArrayGetValueAtIndex(devices, i);
        bs_unregister_frame(device, bs_contact_frame);
        bs_stop_device(device);
    }
    CFRelease(devices);
}

static CFIndex bs_start_swipes_locked(void) {
    bs_stop_swipes_locked();

    static void *lib;
    if (!lib) lib = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_LAZY | RTLD_LOCAL);
    if (!lib) return 0;
    CFArrayRef (*list)(void) = dlsym(lib, "MTDeviceCreateList");
    void (*register_frame)(void *, BSFrameCallback) = dlsym(lib, "MTRegisterContactFrameCallback");
    void (*start)(void *, int) = dlsym(lib, "MTDeviceStart");
    bs_unregister_frame = dlsym(lib, "MTUnregisterContactFrameCallback");
    bs_stop_device = dlsym(lib, "MTDeviceStop");
    if (!list || !register_frame || !start || !bs_unregister_frame || !bs_stop_device) return 0;

    CFArrayRef devices = list();
    if (!devices) return 0;
    CFIndex count = CFArrayGetCount(devices);
    if (count <= 0) {
        CFRelease(devices);
        return 0;
    }
    BSSwipe *states = calloc((size_t)count, sizeof(BSSwipe));
    if (!states) {
        CFRelease(devices);
        return 0;
    }
    pthread_mutex_lock(&g_swipe_lock);
    g_devices = devices;
    g_swipes = states;
    pthread_mutex_unlock(&g_swipe_lock);
    for (CFIndex i = 0; i < count; i++) {
        void *device = (void *)CFArrayGetValueAtIndex(devices, i);
        register_frame(device, bs_contact_frame);
        start(device, 0);
    }
    return count;
}

static void bs_schedule_swipe_restart(double delay_sec, bool allow_retry) {
    pthread_mutex_lock(&g_swipe_ctrl_lock);
    if (!g_swipes_enabled) {
        pthread_mutex_unlock(&g_swipe_ctrl_lock);
        return;
    }
    uint64_t gen = ++g_swipe_gen;
    pthread_mutex_unlock(&g_swipe_ctrl_lock);

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay_sec * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        pthread_mutex_lock(&g_swipe_ctrl_lock);
        if (gen != g_swipe_gen || !g_swipes_enabled) {
            pthread_mutex_unlock(&g_swipe_ctrl_lock);
            return;
        }
        CFIndex count = bs_start_swipes_locked();
        pthread_mutex_unlock(&g_swipe_ctrl_lock);
        if (count == 0 && allow_retry) {
            bs_schedule_swipe_restart(1.5, false);
        }
    });
}

static void bs_drain_io_iterator(io_iterator_t iterator) {
    io_service_t service;
    while ((service = IOIteratorNext(iterator)) != IO_OBJECT_NULL) {
        IOObjectRelease(service);
    }
}

static void bs_mt_device_changed(void *refcon, io_iterator_t iterator) {
    (void)refcon;
    bs_drain_io_iterator(iterator);
    bs_schedule_swipe_restart(0.5, true);
}

static void bs_install_swipe_observers_locked(void) {
    if (g_swipe_observers_installed) return;
    g_swipe_observers_installed = 1;

    NSNotificationCenter *wsCenter = NSWorkspace.sharedWorkspace.notificationCenter;
    [wsCenter addObserverForName:NSWorkspaceWillSleepNotification
                          object:nil
                           queue:NSOperationQueue.mainQueue
                      usingBlock:^(NSNotification *note) {
        (void)note;
        pthread_mutex_lock(&g_swipe_ctrl_lock);
        g_swipe_gen++;
        bs_stop_swipes_locked();
        pthread_mutex_unlock(&g_swipe_ctrl_lock);
    }];

    for (NSString *name in @[NSWorkspaceDidWakeNotification,
                             NSWorkspaceScreensDidWakeNotification,
                             NSWorkspaceSessionDidBecomeActiveNotification]) {
        [wsCenter addObserverForName:name
                              object:nil
                               queue:NSOperationQueue.mainQueue
                          usingBlock:^(NSNotification *note) {
            (void)note;
            bs_schedule_swipe_restart(0.5, true);
        }];
    }

    [NSDistributedNotificationCenter.defaultCenter
        addObserverForName:@"com.apple.screenIsUnlocked"
                    object:nil
                     queue:NSOperationQueue.mainQueue
                usingBlock:^(NSNotification *note) {
        (void)note;
        bs_schedule_swipe_restart(0.5, true);
    }];

    g_mt_notify_port = IONotificationPortCreate(kIOMainPortDefault);
    if (g_mt_notify_port) {
        IONotificationPortSetDispatchQueue(g_mt_notify_port, dispatch_get_main_queue());
        if (IOServiceAddMatchingNotification(
                g_mt_notify_port,
                kIOMatchedNotification,
                IOServiceMatching("AppleMultitouchDevice"),
                bs_mt_device_changed,
                NULL,
                &g_mt_matched_iter) == KERN_SUCCESS) {
            bs_drain_io_iterator(g_mt_matched_iter);
        }
        if (IOServiceAddMatchingNotification(
                g_mt_notify_port,
                kIOTerminatedNotification,
                IOServiceMatching("AppleMultitouchDevice"),
                bs_mt_device_changed,
                NULL,
                &g_mt_terminated_iter) == KERN_SUCCESS) {
            bs_drain_io_iterator(g_mt_terminated_iter);
        }
    }
}

void bs_clear_hotkeys(void) {
    pthread_mutex_lock(&g_shortcut_lock);
    g_shortcut_count = 0;
    pthread_mutex_unlock(&g_shortcut_lock);
}

int32_t bs_bind_hotkey(uint32_t event_id, uint32_t keycode, uint32_t mod_mask) {
    uint32_t clean_mods = mod_mask & 15u;
    if (clean_mods == 0) return 0;
    bs_start_event_tap();
    pthread_mutex_lock(&g_shortcut_lock);
    int32_t ok = 0;
    if (g_shortcut_count < BS_MAX_HOTKEYS) {
        g_shortcuts[g_shortcut_count++] = (BSShortcutEntry){
            .event_id = event_id,
            .keycode = keycode,
            .mod_mask = clean_mods,
        };
        ok = 1;
    }
    pthread_mutex_unlock(&g_shortcut_lock);
    return ok;
}

void bs_set_slide_modifier_mask(uint32_t mod_mask) {
    pthread_mutex_lock(&g_shortcut_lock);
    g_slide_mod_mask = (mod_mask & 15u) ? (mod_mask & 15u) : 2u;
    pthread_mutex_unlock(&g_shortcut_lock);
}

void bs_set_trackpad_swipe_enabled(int32_t enabled) {
    int32_t want = enabled ? 1 : 0;
    pthread_mutex_lock(&g_swipe_ctrl_lock);
    if (want == g_swipes_enabled) {
        pthread_mutex_unlock(&g_swipe_ctrl_lock);
        return;
    }
    g_swipes_enabled = want;
    g_swipe_gen++;
    CFIndex count = 0;
    if (want) {
        bs_install_swipe_observers_locked();
        count = bs_start_swipes_locked();
    } else {
        bs_stop_swipes_locked();
    }
    pthread_mutex_unlock(&g_swipe_ctrl_lock);
    if (want && count == 0) {
        bs_schedule_swipe_restart(1.0, false);
    }
}

static int32_t bs_read_pref_int(CFStringRef domain, CFStringRef key) {
    CFPropertyListRef val = CFPreferencesCopyAppValue(key, domain);
    if (!val) return 0;
    int32_t out = 0;
    if (CFGetTypeID(val) == CFNumberGetTypeID()) {
        CFNumberGetValue((CFNumberRef)val, kCFNumberSInt32Type, &out);
    } else if (CFGetTypeID(val) == CFBooleanGetTypeID()) {
        out = CFBooleanGetValue((CFBooleanRef)val) ? 1 : 0;
    }
    CFRelease(val);
    return out;
}

int32_t bs_trackpad_conflict_state(void) {
    CFStringRef domains[2] = {
        CFSTR("com.apple.AppleMultitouchTrackpad"),
        CFSTR("com.apple.driver.AppleBluetoothMultitouch.trackpad")
    };
    int32_t flags = 0;
    for (int i = 0; i < 2; i++) {
        CFPreferencesAppSynchronize(domains[i]);
        int32_t horiz = bs_read_pref_int(domains[i], CFSTR("TrackpadThreeFingerHorizSwipeGesture"));
        if (horiz == 2) flags |= 1; // Swipe between full-screen apps / Spaces
        if (horiz == 1) flags |= 2; // Swipe between pages
        int32_t drag = bs_read_pref_int(domains[i], CFSTR("TrackpadThreeFingerDrag"));
        if (drag == 1) flags |= 4;  // Three-finger drag
    }
    return flags;
}

void bs_open_trackpad_settings(void) {
    bs_open_system_settings(@"x-apple.systempreferences:com.apple.Trackpad-Settings.extension");
}

int32_t bs_register_hotkeys(void) {
    bs_start_event_tap();
    if (g_hotkeys_registered) {
        return g_shortcut_count;
    }
    g_hotkeys_registered = 1;
    if (!g_exit_hooks_installed) {
        g_exit_hooks_installed = 1;
        atexit(bs_restore_all_parked);
        NSNotificationCenter *center = NSWorkspace.sharedWorkspace.notificationCenter;
        for (NSString *name in @[NSWorkspaceWillLaunchApplicationNotification,
                                 NSWorkspaceDidLaunchApplicationNotification,
                                 NSWorkspaceDidActivateApplicationNotification,
                                 NSWorkspaceDidTerminateApplicationNotification,
                                 NSWorkspaceDidUnhideApplicationNotification]) {
            [center addObserverForName:name object:nil queue:NSOperationQueue.mainQueue
                            usingBlock:^(NSNotification *note) {
                NSRunningApplication *app = note.userInfo[NSWorkspaceApplicationKey];
                if ([note.name isEqual:NSWorkspaceDidTerminateApplicationNotification]) {
                    bs_unobserve_app(app.processIdentifier);
                    if (app.processIdentifier == g_launch_pid) {
                        g_launch_pid = 0;
                        bs_stop_launch_probe();
                    }
                }
                if (g_paused || bs_is_own_app(app) ||
                    app.activationPolicy != NSApplicationActivationPolicyRegular) return;
                if ([note.name isEqual:NSWorkspaceWillLaunchApplicationNotification] ||
                    [note.name isEqual:NSWorkspaceDidLaunchApplicationNotification] ||
                    [note.name isEqual:NSWorkspaceDidActivateApplicationNotification]) {
                    pid_t pid = app.processIdentifier;
                    bool tracked = false;
                    for (int i = 0; i < g_window_count; i++)
                        if (g_windows[i].pid == pid) tracked = true;
                    if (!tracked && pid > 0 && g_launch_pid != pid) {
                        g_preview_available = ![note.name isEqual:NSWorkspaceDidActivateApplicationNotification];
                        bs_copy_cstr(g_launch_name, sizeof(g_launch_name), app.localizedName ?: @"");
                        // The final layout uses AX measurements. This initial
                        // estimate avoids an equal split followed by a nudge.
                        g_launch_width = [app.bundleIdentifier isEqualToString:@"com.apple.systempreferences"] ? 740 : 0;
                        g_launch_pid = pid;
                        g_launch_start = CACurrentMediaTime();
                        bs_start_launch_probe();
                    }
                }
                g_windows_dirty = true;
                bs_signal_wake();
                bs_schedule_retry(0.08);
            }];
        }
        [[NSDistributedNotificationCenter defaultCenter]
            addObserverForName:@"com.apple.accessibility.api"
                        object:nil
                         queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification * _Nonnull note) {
                        (void)note;
                        if (g_paused) return;
                        // TCC updates AXIsProcessTrusted() asynchronously after this notification.
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)),
                                       dispatch_get_main_queue(), ^{
                            if (g_paused) return;
                            g_windows_dirty = true;
                            bs_signal_wake();
                        });
                    }];
        [[NSNotificationCenter defaultCenter]
            addObserverForName:NSApplicationWillTerminateNotification
                        object:nil
                         queue:nil
                    usingBlock:^(NSNotification * _Nonnull note) {
                        (void)note;
                        if (g_is_daemon_mode) {
                            bs_daemon_shutdown();
                            bs_unregister_hotkeys();
                        }
                        bs_restore_all_parked();
                    }];
    }
    return g_shortcut_count;
}

int32_t bs_poll_hotkey(void) {
    int32_t code = 0;
    pthread_mutex_lock(&g_queue_lock);
    if (g_queue_head != g_queue_tail) {
        code = g_hotkey_queue[g_queue_head];
        g_queue_head = (g_queue_head + 1) % BS_HOTKEY_QUEUE_CAP;
    }
    pthread_mutex_unlock(&g_queue_lock);
    return code;
}

void bs_set_paused(int32_t paused) {
    g_paused = paused != 0;
    if (g_paused) {
        bs_stop_event_tap();
        bs_set_trackpad_swipe_enabled(0);
        bs_stop_launch_probe();
        g_launch_pid = 0;
        g_preview_available = false;
        bs_restore_all_parked();
        bs_unobserve_all();
    }
    g_status_item.button.title = g_paused ? @" Off" :
        [NSString stringWithFormat:@" %@", bs_slide_label(g_last_menubar_ws)];
}

void bs_unregister_hotkeys(void) {
    bs_stop_event_tap();
    bs_set_trackpad_swipe_enabled(0);
    bs_stop_slide_audio();
    bs_stop_animations_sync();
    bs_stop_launch_probe();
    bs_unobserve_all();
    bs_restore_all_parked();
    bs_clear_hotkeys();
    g_hotkeys_registered = 0;
    if (g_hud_panel != nil) {
        [g_hud_panel orderOut:nil];
        g_hud_panel = nil;
        g_hud_view = nil;
    }
    if (g_status_item != nil) {
        if (g_command_monitor) [NSEvent removeMonitor:g_command_monitor];
        g_command_monitor = nil;
        [[NSStatusBar systemStatusBar] removeStatusItem:g_status_item];
        g_status_item = nil;
        g_menu_target = nil;
        g_last_menubar_ws = -1;
        g_last_menubar_mask = UINT64_MAX;
        g_last_menubar_tray = nil;
        [g_ws_menu_items removeAllObjects];
        g_ws_menu_items = nil;
        g_ws_separator_item = nil;
        for (int i = 0; i < 3; i++) {
            g_theme_menu_items[i] = nil;
        }
    }
    bs_clear_snapshot();
}

static NSImage *bs_menubar_icon(BOOL isHex) {
    static const CGFloat kMenuBarIconSize = 18.0;
    if (!isHex) {
        NSImage *bundled = [[NSBundle mainBundle] imageForResource:@"bloodslides"];
        if (bundled != nil) {
            NSImage *icon = [bundled copy];
            icon.size = NSMakeSize(kMenuBarIconSize, kMenuBarIconSize);
            icon.accessibilityDescription = @"bloodslides";
            [icon setTemplate:NO];
            return icon;
        }
    }

    // Matches assets/icon.svg (viewBox 0 0 128 128).
    // In Hex theme, renders as a monochrome black-and-white icon inspired by Hex.
    NSImage *icon = [NSImage imageWithSize:NSMakeSize(kMenuBarIconSize, kMenuBarIconSize)
                                   flipped:YES
                            drawingHandler:^BOOL(NSRect dstRect) {
        CGContextRef ctx = [[NSGraphicsContext currentContext] CGContext];
        if (ctx == NULL) return NO;

        CGContextSaveGState(ctx);
        CGContextScaleCTM(ctx, dstRect.size.width / 128.0, dstRect.size.height / 128.0);

        NSBezierPath *base = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(10, 10, 108, 108)
                                                             xRadius:25
                                                             yRadius:25];
        NSGradient *grad = isHex
            ? [[NSGradient alloc]
                initWithStartingColor:[NSColor colorWithSRGBRed:0x2c / 255.0 green:0x2d / 255.0 blue:0x31 / 255.0 alpha:1.0]
                          endingColor:[NSColor colorWithSRGBRed:0x0b / 255.0 green:0x0c / 255.0 blue:0x0e / 255.0 alpha:1.0]]
            : [[NSGradient alloc]
                initWithStartingColor:[NSColor colorWithSRGBRed:0x32 / 255.0 green:0x19 / 255.0 blue:0x21 / 255.0 alpha:1.0]
                          endingColor:[NSColor colorWithSRGBRed:0x10 / 255.0 green:0x0d / 255.0 blue:0x10 / 255.0 alpha:1.0]];
        [grad drawInBezierPath:base angle:90.0];

        if (isHex) {
            [[NSColor colorWithSRGBRed:1.0 green:1.0 blue:1.0 alpha:0.22] setStroke];
            base.lineWidth = 3.0;
            [base stroke];
            [[NSColor colorWithSRGBRed:0xf5 / 255.0 green:0xf6 / 255.0 blue:0xf8 / 255.0 alpha:1.0] setFill];
        } else {
            [[NSColor colorWithSRGBRed:1.0 green:0.0 blue:0x0f / 255.0 alpha:1.0] setFill];
        }

        CGMutablePathRef top = CGPathCreateMutable();
        CGPathMoveToPoint(top, NULL, 43, 44);
        CGPathAddQuadCurveToPoint(top, NULL, 43, 39, 49, 39);
        CGPathAddLineToPoint(top, NULL, 79, 39);
        CGPathAddQuadCurveToPoint(top, NULL, 85, 39, 85, 44);
        CGPathCloseSubpath(top);
        CGContextAddPath(ctx, top);
        CGContextFillPath(ctx);
        CGPathRelease(top);

        CGMutablePathRef mid = CGPathCreateMutable();
        CGPathMoveToPoint(mid, NULL, 37, 54);
        CGPathAddQuadCurveToPoint(mid, NULL, 37, 48, 44, 48);
        CGPathAddLineToPoint(mid, NULL, 84, 48);
        CGPathAddQuadCurveToPoint(mid, NULL, 91, 48, 91, 54);
        CGPathCloseSubpath(mid);
        CGContextAddPath(ctx, mid);
        CGContextFillPath(ctx);
        CGPathRelease(mid);

        NSBezierPath *front = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(31, 58, 66, 33)
                                                              xRadius:10
                                                              yRadius:10];
        [front fill];

        CGContextRestoreGState(ctx);
        return YES;
    }];
    icon.accessibilityDescription = @"bloodslides";
    [icon setTemplate:NO];
    return icon;
}

int32_t bs_local_hour(void) {
    @autoreleasepool {
        NSInteger hour = [NSCalendar.autoupdatingCurrentCalendar component:NSCalendarUnitHour
                                                                  fromDate:NSDate.date];
        return (int32_t)hour;
    }
}

void bs_set_slide_muted(int32_t muted) {
    g_slide_muted = muted != 0;
    if (g_slide_muted) bs_stop_slide_audio();
}

void bs_set_theme(int32_t is_hex, int32_t mode_code) {
    dispatch_async(dispatch_get_main_queue(), ^{
        @autoreleasepool {
            BOOL nextHex = (is_hex != 0);
            BOOL iconChanged = (g_theme_is_hex != nextHex);
            g_theme_is_hex = nextHex;
            g_theme_mode_code = mode_code;
            if (g_status_item != nil && g_status_item.button != nil && (iconChanged || g_status_item.button.image == nil)) {
                g_status_item.button.image = bs_menubar_icon(g_theme_is_hex);
            }
            bs_sync_theme_menu_items();
        }
    });
}

void bs_update_menubar(int32_t active_ws, uint64_t occupied_mask, const uint8_t *tray_csv, int32_t tray_len) {
    NSArray<NSNumber *> *tray = bs_parse_tray_csv(tray_csv, tray_len, active_ws);
    NSString *trayKey = [tray componentsJoinedByString:@","];
    if (g_status_item != nil && active_ws == g_last_menubar_ws && occupied_mask == g_last_menubar_mask && [trayKey isEqualToString:g_last_menubar_tray]) {
        return;
    }
    BOOL switched = g_last_menubar_ws > 0 && active_ws != g_last_menubar_ws;
    if (switched) bs_request_slide_audio(BSSlide);
    g_last_menubar_ws = active_ws;
    g_last_menubar_mask = occupied_mask;
    g_last_menubar_tray = trayKey;
    dispatch_async(dispatch_get_main_queue(), ^{
        @autoreleasepool {
            if (g_status_item == nil) {
                // The UI host can promote the app to a regular Dock application.
                [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
                g_menu_target = [[BSMenuTarget alloc] init];
                g_status_item = [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
                g_ws_menu_items = [NSMutableArray array];

                NSStatusBarButton *btn = g_status_item.button;
                if (btn != nil) {
                    NSImage *icon = bs_menubar_icon(g_theme_is_hex);
                    if (icon != nil) {
                        btn.image = icon;
                        btn.imagePosition = NSImageLeft;
                    }
                    btn.font = [NSFont monospacedDigitSystemFontOfSize:12.5 weight:NSFontWeightSemibold];
                }

                NSMenu *menu = [[NSMenu alloc] initWithTitle:@"bloodslides"];
                menu.delegate = g_menu_target;
                g_ws_separator_item = [NSMenuItem separatorItem];
                [menu addItem:g_ws_separator_item];

                NSMenuItem *themeRoot = [[NSMenuItem alloc] initWithTitle:@"Theme" action:nil keyEquivalent:@""];
                NSMenu *themeMenu = [[NSMenu alloc] initWithTitle:@"Theme"];
                NSArray<NSString *> *themeTitles = @[ @"Blood", @"Clean", @"Auto (Schedule)" ];
                for (int i = 0; i < 3; i++) {
                    NSMenuItem *ti = [[NSMenuItem alloc] initWithTitle:themeTitles[i]
                                                                action:@selector(onSelectThemeMode:)
                                                         keyEquivalent:@""];
                    ti.target = g_menu_target;
                    ti.tag = i;
                    [themeMenu addItem:ti];
                    g_theme_menu_items[i] = ti;
                }
                themeRoot.submenu = themeMenu;
                [menu addItem:themeRoot];
                bs_sync_theme_menu_items();

                NSMenuItem *openItem = [[NSMenuItem alloc] initWithTitle:@"Open bloodslides" action:@selector(onOpenApp:) keyEquivalent:@""];
                openItem.target = g_menu_target;
                [menu addItem:openItem];

                NSMenuItem *toggle = [[NSMenuItem alloc] initWithTitle:@"Disable bloodslides"
                    action:@selector(onToggleManagement:) keyEquivalent:@""];
                toggle.target = g_menu_target;
                [menu addItem:toggle];

                [menu addItem:[NSMenuItem separatorItem]];

                bs_attach_updater(menu);
                NSMenuItem *quitItem = [[NSMenuItem alloc] initWithTitle:@"Quit bloodslides" action:@selector(onQuitApp:) keyEquivalent:@"q"];
                quitItem.target = g_menu_target;
                [menu addItem:quitItem];

                g_status_item.menu = menu;
                // Accessory apps have no standard app menu. Blood also routes
                // application termination and window close to the same message.
                g_command_monitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown
                    handler:^NSEvent *(NSEvent *event) {
                        if ((event.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask) != NSEventModifierFlagCommand)
                            return event;
                        if ([event.charactersIgnoringModifiers isEqual:@"q"]) {
                            [g_menu_target onQuitApp:nil];
                            return nil;
                        }
                        if ([event.charactersIgnoringModifiers isEqual:@"w"] &&
                            [NSApp.keyWindow.title isEqual:@"bloodslides"]) {
                            [NSApp.keyWindow performClose:nil];
                            return nil;
                        }
                        return event;
                    }];

            }

            if (g_status_item.button != nil) {
                g_status_item.button.title = g_paused ? @" Off" : [NSString stringWithFormat:@" %@", bs_slide_label(active_ws)];
            }

            NSMenu *menu = g_status_item.menu;
            if (menu != nil && g_ws_menu_items != nil) {
                for (NSMenuItem *oldItem in g_ws_menu_items) {
                    [menu removeItem:oldItem];
                }
                [g_ws_menu_items removeAllObjects];
                NSInteger insertIdx = 0;
                for (NSNumber *wsNum in tray) {
                    int32_t ws = wsNum.intValue;
                    BOOL occupied = (ws >= 1 && ws <= 63) && ((occupied_mask & (1ULL << (uint64_t)(ws - 1))) != 0);
                    NSString *lbl = bs_slide_label(ws);
                    NSString *title = occupied
                        ? [NSString stringWithFormat:@"Slide %@  •", lbl]
                        : [NSString stringWithFormat:@"Slide %@", lbl];
                    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:@selector(onSelectWorkspace:) keyEquivalent:@""];
                    item.target = g_menu_target;
                    item.tag = ws;
                    item.state = (ws == active_ws) ? NSControlStateValueOn : NSControlStateValueOff;
                    [menu insertItem:item atIndex:insertIdx++];
                    [g_ws_menu_items addObject:item];
                }
            }
        }
    });
}

void bs_show_workspace_hud(int32_t active_ws, uint64_t occupied_mask, const uint8_t *tray_csv, int32_t tray_len, const uint8_t *subtitle, int32_t subtitle_len, int32_t theme_change) {
    NSArray<NSNumber *> *tray = bs_parse_tray_csv(tray_csv, tray_len, active_ws);
    NSString *subStr = @"";
    if (subtitle != NULL && subtitle_len > 0) {
        NSString *decoded = [[NSString alloc] initWithBytes:subtitle length:(NSUInteger)subtitle_len encoding:NSUTF8StringEncoding];
        if (decoded != nil) {
            subStr = decoded;
        }
    }

    dispatch_async(dispatch_get_main_queue(), ^{
        @autoreleasepool {
            NSInteger count = (NSInteger)tray.count;
            if (count < 1) count = 1;
            const CGFloat headroom = theme_change ? 20 : 0;
            const CGFloat hudH = headroom + BSHudHeight + BSHudLift + 2 * BSHudPadding;
            const CGFloat hudW = BSHudWidth + (CGFloat)(count - 1) * BSHudStep + 2 * BSHudPadding;

            NSScreen *screen = [NSScreen mainScreen] ?: [NSScreen screens].firstObject;
            NSRect vis = screen ? screen.visibleFrame : NSMakeRect(0, 0, 1440, 900);
            CGFloat x = NSMidX(vis) - hudW * 0.5;
            CGFloat y = NSMaxY(vis) - hudH - 20.0 + headroom;
            NSRect frame = NSMakeRect(x, y, hudW, hudH);

            if (g_hud_panel == nil) {
                NSPanel *panel = [[NSPanel alloc]
                    initWithContentRect:frame
                              styleMask:(NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel)
                                backing:NSBackingStoreBuffered
                                  defer:NO];
                [panel setOpaque:NO];
                [panel setBackgroundColor:[NSColor clearColor]];
                [panel setHasShadow:NO];
                [panel setLevel:NSStatusWindowLevel];
                [panel setIgnoresMouseEvents:YES];
                [panel setHidesOnDeactivate:NO];
                [panel setCollectionBehavior:(NSWindowCollectionBehaviorCanJoinAllSpaces |
                                              NSWindowCollectionBehaviorTransient |
                                              NSWindowCollectionBehaviorFullScreenAuxiliary)];

                NSRect localBounds = NSMakeRect(0, 0, hudW, hudH);
                BSHudView *view = [[BSHudView alloc] initWithFrame:localBounds];
                view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;

                panel.contentView = view;

                g_hud_panel = panel;
                g_hud_view = view;
            } else {
                [g_hud_panel setFrame:frame display:NO];
                [g_hud_view setFrame:NSMakeRect(0, 0, hudW, hudH)];
            }

            [g_hud_view showWorkspace:active_ws occupiedMask:occupied_mask tray:tray];
            [g_hud_panel setAccessibilityLabel:subStr];

            g_hud_generation++;
            uint64_t my_gen = g_hud_generation;

            if (theme_change && !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) {
                [g_hud_view animateTheme:g_theme_is_hex generation:my_gen];
            }

            [g_hud_panel setAlphaValue:1.0];
            [g_hud_panel orderFrontRegardless];

            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.9 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if (g_hud_generation != my_gen || g_hud_panel == nil) return;
                [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
                    ctx.duration = 0.22;
                    [[g_hud_panel animator] setAlphaValue:0.0];
                } completionHandler:^{
                    if (g_hud_generation == my_gen && g_hud_panel != nil) {
                        [g_hud_panel orderOut:nil];
                    }
                }];
            });
        }
    });
}

int32_t bs_launch_at_login_state(void) {
    @autoreleasepool {
        if (@available(macOS 13.0, *)) {
            SMAppServiceStatus st = [SMAppService mainAppService].status;
            return (st == SMAppServiceStatusEnabled) ? 1 : 0;
        }
        return 0;
    }
}

int32_t bs_set_launch_at_login(int32_t enabled) {
    @autoreleasepool {
        if (@available(macOS 13.0, *)) {
            SMAppService *svc = [SMAppService mainAppService];
            NSError *err = nil;
            BOOL ok = enabled ? [svc registerAndReturnError:&err] : [svc unregisterAndReturnError:&err];
            if (!ok && err != nil) {
                os_log_error(OS_LOG_DEFAULT, "Bloodslides launch-at-login (%d) failed: %{public}@", enabled, err.localizedDescription);
            }
            return (svc.status == SMAppServiceStatusEnabled) ? 1 : 0;
        }
        return 0;
    }
}

// ============================================================================
// Headless Daemon Event Loop, Unix Socket IPC, and Prewarmed Settings Helper
// ============================================================================

#define BS_IPC_QUEUE_CAP 32
#define BS_IPC_CMD_MAX 256

static pthread_mutex_t g_ipc_lock = PTHREAD_MUTEX_INITIALIZER;
static char g_ipc_queue[BS_IPC_QUEUE_CAP][BS_IPC_CMD_MAX];
static int32_t g_ipc_head = 0;
static int32_t g_ipc_tail = 0;

static int g_ipc_server_fd = -1;
static dispatch_source_t g_ipc_accept_src = nil;
static char g_ipc_sock_path[256] = {0};

static BOOL g_settings_visible = NO;
static uint64_t g_prewarm_reap_gen = 0;
static dispatch_source_t g_settings_proc_src = nil;

static atomic_int g_settings_show_req = 0;
static atomic_int g_settings_quit_req = 0;
static dispatch_source_t g_sigusr1_src = nil;
static dispatch_source_t g_sigterm_src = nil;
static id g_settings_cmd_monitor = nil;

static void bs_get_socket_path(char *out, size_t cap) {
    const char *home = getenv("HOME");
    if (home && home[0] != '\0') {
        snprintf(out, cap, "%s/Library/Caches/com.bloodslides.daemon.sock", home);
    } else {
        snprintf(out, cap, "/tmp/bloodslides-%u.sock", (unsigned)getuid());
    }
}

static void bs_ipc_push_cmd(const char *cmd, size_t len) {
    while (len > 0 && (cmd[len - 1] == '\n' || cmd[len - 1] == '\r')) len--;
    if (len == 0) return;
    if (len == 8 && memcmp(cmd, "capture", 7) == 0) {
        atomic_store(&g_recording_shortcut, g_settings_pid > 0 && cmd[7] == '1');
        return;
    }
    if (len >= BS_IPC_CMD_MAX) len = BS_IPC_CMD_MAX - 1;
    pthread_mutex_lock(&g_ipc_lock);
    int32_t next_tail = (g_ipc_tail + 1) % BS_IPC_QUEUE_CAP;
    if (next_tail != g_ipc_head) {
        memcpy(g_ipc_queue[g_ipc_tail], cmd, len);
        g_ipc_queue[g_ipc_tail][len] = '\0';
        g_ipc_tail = next_tail;
    }
    pthread_mutex_unlock(&g_ipc_lock);
    bs_signal_wake();
}

int32_t bs_ipc_poll_cmd(uint8_t *buf, int32_t cap) {
    if (buf == NULL || cap <= 0) return 0;
    char tmp[BS_IPC_CMD_MAX];
    int32_t len = 0;
    pthread_mutex_lock(&g_ipc_lock);
    if (g_ipc_head != g_ipc_tail) {
        size_t slen = strlen(g_ipc_queue[g_ipc_head]);
        if ((int32_t)slen > cap) slen = (size_t)cap;
        memcpy(tmp, g_ipc_queue[g_ipc_head], slen);
        len = (int32_t)slen;
        g_ipc_head = (g_ipc_head + 1) % BS_IPC_QUEUE_CAP;
    }
    pthread_mutex_unlock(&g_ipc_lock);
    if (len > 0) memcpy(buf, tmp, (size_t)len);
    return len;
}

int32_t bs_ipc_send_cmd(const uint8_t *cmd, int32_t len) {
    if (cmd == NULL || len <= 0) return 0;
    char path[256];
    bs_get_socket_path(path, sizeof(path));
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return 0;
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    strlcpy(addr.sun_path, path, sizeof(addr.sun_path));
    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        close(fd);
        return 0;
    }
    (void)write(fd, cmd, (size_t)len);
    uint8_t nl = '\n';
    (void)write(fd, &nl, 1);
    close(fd);
    return 1;
}

static void bs_cleanup_dead_helper(void) {
    if (g_settings_pid <= 0) return;
    int status = 0;
    pid_t r = waitpid(g_settings_pid, &status, WNOHANG);
    if (r == g_settings_pid || (r < 0 && errno == ECHILD)) {
        atomic_store(&g_recording_shortcut, false);
        g_settings_pid = 0;
        g_settings_visible = NO;
        if (g_settings_proc_src != nil) {
            dispatch_source_cancel(g_settings_proc_src);
            g_settings_proc_src = nil;
        }
    }
}

static void bs_spawn_settings_helper(BOOL prewarm) {
    bs_cleanup_dead_helper();
    g_prewarm_reap_gen++;

    if (g_settings_pid > 0 && kill(g_settings_pid, 0) == 0) {
        if (!prewarm) {
            g_settings_visible = YES;
            kill(g_settings_pid, SIGUSR1);
        }
        return;
    }

    char exe_path[4096];
    uint32_t exe_size = (uint32_t)sizeof(exe_path);
    if (_NSGetExecutablePath(exe_path, &exe_size) != 0) return;

    char *argv_prewarm[] = { exe_path, (char *)"--settings", (char *)"--prewarm", NULL };
    char *argv_show[]    = { exe_path, (char *)"--settings", NULL };
    char **argv = prewarm ? argv_prewarm : argv_show;

    pid_t pid = 0;
    int rc = posix_spawn(&pid, exe_path, NULL, NULL, argv, environ);
    if (rc != 0 || pid <= 0) {
        os_log_error(OS_LOG_DEFAULT, "Bloodslides failed to spawn settings helper: %d", rc);
        return;
    }
    g_settings_pid = pid;
    g_settings_visible = !prewarm;

    if (g_settings_proc_src != nil) {
        dispatch_source_cancel(g_settings_proc_src);
        g_settings_proc_src = nil;
    }
    dispatch_source_t src = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, (uintptr_t)pid,
                                                   DISPATCH_PROC_EXIT, dispatch_get_main_queue());
    dispatch_source_set_event_handler(src, ^{
        bs_cleanup_dead_helper();
    });
    g_settings_proc_src = src;
    dispatch_resume(src);
}

static void bs_prewarm_settings_helper(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        bs_spawn_settings_helper(YES);
    });
}

static void bs_schedule_prewarm_reap(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        bs_cleanup_dead_helper();
        if (g_settings_pid <= 0 || g_settings_visible) return;
        uint64_t gen = ++g_prewarm_reap_gen;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if (gen != g_prewarm_reap_gen) return;
            bs_cleanup_dead_helper();
            if (g_settings_pid > 0 && !g_settings_visible) {
                kill(g_settings_pid, SIGTERM);
            }
        });
    });
}

void bs_open_settings_helper(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        bs_spawn_settings_helper(NO);
    });
}

static void bs_start_ipc_server(void) {
    bs_get_socket_path(g_ipc_sock_path, sizeof(g_ipc_sock_path));
    unlink(g_ipc_sock_path);

    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return;
    int flags = fcntl(fd, F_GETFL, 0);
    if (flags >= 0) fcntl(fd, F_SETFL, flags | O_NONBLOCK);
    fcntl(fd, F_SETFD, FD_CLOEXEC);

    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    strlcpy(addr.sun_path, g_ipc_sock_path, sizeof(addr.sun_path));
    if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0 || listen(fd, 16) != 0) {
        close(fd);
        return;
    }
    chmod(g_ipc_sock_path, 0600);
    g_ipc_server_fd = fd;

    dispatch_source_t src = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)fd, 0,
                                                   dispatch_get_main_queue());
    dispatch_source_set_event_handler(src, ^{
        for (;;) {
            int cfd = accept(g_ipc_server_fd, NULL, NULL);
            if (cfd < 0) break;
            char buf[BS_IPC_CMD_MAX];
            ssize_t n = read(cfd, buf, sizeof(buf) - 1);
            close(cfd);
            if (n > 0) {
                buf[n] = '\0';
                bs_ipc_push_cmd(buf, (size_t)n);
            }
        }
    });
    g_ipc_accept_src = src;
    dispatch_resume(src);
}

void bs_daemon_init(void) {
    @autoreleasepool {
        g_is_daemon_mode = true;
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        [NSApp finishLaunching];
        bs_start_ipc_server();
    }
}

int32_t bs_daemon_wait(int32_t timeout_ms) {
    @autoreleasepool {
        if (atomic_exchange(&g_daemon_wake, 0) != 0) {
            return 1;
        }
        NSDate *deadline = (timeout_ms <= 0)
            ? [NSDate distantPast]
            : [NSDate dateWithTimeIntervalSinceNow:(double)timeout_ms / 1000.0];
        for (;;) {
            NSEvent *ev = [NSApp nextEventMatchingMask:NSEventMaskAny
                                             untilDate:deadline
                                                inMode:NSDefaultRunLoopMode
                                               dequeue:YES];
            if (ev != nil) {
                if (!(ev.type == NSEventTypeApplicationDefined && ev.subtype == 0x4253)) {
                    [NSApp sendEvent:ev];
                }
                if (atomic_exchange(&g_daemon_wake, 0) != 0) {
                    return 1;
                }
                // Drain any remaining queued events immediately without blocking.
                deadline = [NSDate distantPast];
                continue;
            }
            if (atomic_exchange(&g_daemon_wake, 0) != 0) {
                return 1;
            }
            return 0;
        }
    }
}

void bs_daemon_shutdown(void) {
    g_prewarm_reap_gen++;
    if (g_settings_proc_src != nil) {
        dispatch_source_cancel(g_settings_proc_src);
        g_settings_proc_src = nil;
    }
    if (g_settings_pid > 0) {
        kill(g_settings_pid, SIGTERM);
        int status = 0;
        (void)waitpid(g_settings_pid, &status, WNOHANG);
        atomic_store(&g_recording_shortcut, false);
        g_settings_pid = 0;
        g_settings_visible = NO;
    }
    if (g_ipc_accept_src != nil) {
        dispatch_source_cancel(g_ipc_accept_src);
        g_ipc_accept_src = nil;
    }
    if (g_ipc_server_fd >= 0) {
        close(g_ipc_server_fd);
        g_ipc_server_fd = -1;
    }
    if (g_ipc_sock_path[0] != '\0') {
        unlink(g_ipc_sock_path);
        g_ipc_sock_path[0] = '\0';
    }
}

// Settings runs on the AppKit thread. Only capture events delivered to this app.
static bool g_capture_active;
static int32_t g_capture_result;

void bs_capture_shortcut(int32_t enabled) {
    g_capture_result = 0;
    if (g_capture_active == (enabled != 0)) return;
    g_capture_active = enabled != 0;
    bs_ipc_send_cmd((const uint8_t *)(enabled ? "capture1" : "capture0"), 8);
}

int32_t bs_take_shortcut(void) {
    int32_t result = g_capture_result;
    g_capture_result = 0;
    return result;
}

static void bs_finish_capture(int32_t result) {
    bs_capture_shortcut(0);
    g_capture_result = result;
    bs_signal_wake();
}

// Blood dequeues keyboard events itself and normally never calls sendEvent:
// for them. Intercept only dequeued key-downs in the settings process.
@interface BSSettingsApplication : NSApplication
@end

@implementation BSSettingsApplication
- (NSEvent *)nextEventMatchingMask:(NSEventMask)mask untilDate:(NSDate *)date
                            inMode:(NSRunLoopMode)mode dequeue:(BOOL)dequeue {
    NSEvent *event = [super nextEventMatchingMask:mask untilDate:date inMode:mode dequeue:dequeue];
    if (!dequeue || !g_capture_active || event.type != NSEventTypeKeyDown) return event;
    if (event.isARepeat) return nil;

    uint32_t mods = bs_cgevent_mod_mask((CGEventFlags)event.modifierFlags);
    if (event.keyCode == kVK_Escape) {
        bs_finish_capture(-1);
    } else if ((mods == 0 || mods == 4) && event.keyCode == kVK_Tab) {
        bs_finish_capture(-1);
        return event;
    } else {
        // Offset by one because the physical A key is keycode zero.
        bs_finish_capture(1 + (int32_t)(mods * 256 + event.keyCode));
    }
    return nil;
}
@end

void bs_settings_init(void) {
    @autoreleasepool {
        [BSSettingsApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        signal(SIGUSR1, SIG_IGN);
        signal(SIGTERM, SIG_IGN);

        if (g_sigusr1_src == nil) {
            dispatch_source_t s1 = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGUSR1, 0,
                                                          dispatch_get_main_queue());
            dispatch_source_set_event_handler(s1, ^{
                atomic_store(&g_settings_show_req, 1);
                bs_signal_wake();
            });
            g_sigusr1_src = s1;
            dispatch_resume(s1);
        }
        if (g_sigterm_src == nil) {
            dispatch_source_t st = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGTERM, 0,
                                                          dispatch_get_main_queue());
            dispatch_source_set_event_handler(st, ^{
                atomic_store(&g_settings_quit_req, 1);
                bs_signal_wake();
            });
            g_sigterm_src = st;
            dispatch_resume(st);
        }
        if (g_settings_cmd_monitor == nil) {
            [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidResignActiveNotification
                object:NSApp queue:nil usingBlock:^(NSNotification *note) {
                    if (g_capture_active) bs_finish_capture(-1);
                }];
            [[NSWorkspace sharedWorkspace].notificationCenter
                addObserverForName:NSWorkspaceDidActivateApplicationNotification
                            object:nil
                             queue:NSOperationQueue.mainQueue
                        usingBlock:^(NSNotification *note) {
                NSRunningApplication *app = note.userInfo[NSWorkspaceApplicationKey];
                if ([app.bundleIdentifier isEqualToString:@"com.apple.systempreferences"]) {
                    bs_set_controls_window_floating(NO);
                }
            }];
            g_settings_cmd_monitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown
                handler:^NSEvent *(NSEvent *event) {
                    if ((event.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask) != NSEventModifierFlagCommand)
                        return event;
                    if ([event.charactersIgnoringModifiers isEqual:@"w"] ||
                        [event.charactersIgnoringModifiers isEqual:@"q"]) {
                        atomic_store(&g_settings_quit_req, 1);
                        bs_signal_wake();
                        return nil;
                    }
                    return event;
                }];
        }
    }
}

int32_t bs_settings_poll_event(void) {
    if (atomic_exchange(&g_settings_quit_req, 0) != 0) return 2;
    if (atomic_exchange(&g_settings_show_req, 0) != 0) return 1;
    return 0;
}
