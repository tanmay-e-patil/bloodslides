#import "macos_wm.h"
#import "swipe.h"
#import <dlfcn.h>

#import <ApplicationServices/ApplicationServices.h>
#import <Carbon/Carbon.h>
#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#import <pthread.h>
#import <string.h>
#import <unistd.h>

// Private but standard macOS SPI used by AeroSpace/yabai/Hammerspoon to get stable CGWindowIDs.
extern AXError _AXUIElementGetWindow(AXUIElementRef element, CGWindowID *identifier) __attribute__((weak_import));

typedef struct {
    uint64_t handle;
    pid_t pid;
    int32_t is_focused;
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
#define BS_MAX_HOTKEYS 32

static BSWindowEntry g_windows[BS_MAX_WINDOWS];
static int32_t g_window_count = 0;

static EventHotKeyRef g_hotkey_refs[BS_MAX_HOTKEYS];
static int32_t g_hotkey_ref_count = 0;
static EventHandlerRef g_hotkey_handler_ref = NULL;
static int32_t g_hotkeys_registered = 0;

static pthread_mutex_t g_queue_lock = PTHREAD_MUTEX_INITIALIZER;
static int32_t g_hotkey_queue[BS_HOTKEY_QUEUE_CAP];
static int32_t g_queue_head = 0;
static int32_t g_queue_tail = 0;

enum { BSHudCount = 9 };
static int32_t g_initial_workspace = 1;
static const CGFloat BSHudCellSize = 30.0;
static const CGFloat BSHudStep = 34.0;
static const CGFloat BSHudPadding = 6.0;

@interface BSHudView : NSView
- (void)showWorkspace:(int32_t)active occupiedMask:(int32_t)mask;
@end

@implementation BSHudView {
    NSView *_selection;
    NSTextField *_digits[BSHudCount];
}

- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;

    NSRect cell = NSMakeRect(BSHudPadding, BSHudPadding, BSHudCellSize, BSHudCellSize);
    NSRect markerFrame = NSOffsetRect(cell, (g_initial_workspace - 1) * BSHudStep, 0);
    // Keep one glass surface. The moving tint belongs to its foreground content.
    _selection = [[NSView alloc] initWithFrame:markerFrame];
    _selection.wantsLayer = YES;
    _selection.layer.cornerRadius = 4.0;
    _selection.layer.backgroundColor = [NSColor colorWithSRGBRed:1.0 green:0.0 blue:0.06 alpha:0.85].CGColor;
    [self addSubview:_selection];

    for (int i = 0; i < BSHudCount; i++) {
        NSTextField *label = [NSTextField labelWithString:[NSString stringWithFormat:@"%d", i + 1]];
        label.font = [NSFont monospacedDigitSystemFontOfSize:14 weight:NSFontWeightMedium];
        label.alignment = NSTextAlignmentCenter;
        [label sizeToFit];
        CGFloat height = NSHeight(label.frame);
        label.frame = NSMakeRect(NSMinX(cell) + i * BSHudStep, round(NSMidY(cell) - height / 2),
                                 BSHudCellSize, height);
        [self addSubview:label];
        _digits[i] = label;
    }
    return self;
}

- (void)slideSelectionToX:(CGFloat)x {
    if (NSMinX(_selection.frame) == x) return;

    // Retarget from the visible position when another shortcut interrupts a slide.
    CALayer *layer = _selection.layer;
    CGFloat start = (layer.presentationLayer ?: layer).position.x;
    [_selection setFrameOrigin:NSMakePoint(x, BSHudPadding)];
    [layer removeAnimationForKey:@"workspaceSlide"];
    if (NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) return;

    CABasicAnimation *slide = [CABasicAnimation animationWithKeyPath:@"position.x"];
    slide.fromValue = @(start);
    slide.toValue = @(layer.position.x);
    slide.duration = 0.18;
    slide.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    [layer addAnimation:slide forKey:@"workspaceSlide"];
}

- (void)showWorkspace:(int32_t)active occupiedMask:(int32_t)mask {
    _selection.hidden = active < 1 || active > BSHudCount;
    for (int i = 0; i < BSHudCount; i++) {
        NSTextField *label = _digits[i];
        if (i + 1 == active) {
            [self slideSelectionToX:NSMinX(label.frame)];
            label.textColor = NSColor.whiteColor;
        } else {
            label.textColor = (mask & (1 << i)) ? NSColor.labelColor : NSColor.secondaryLabelColor;
        }
    }
}

@end

static NSPanel *g_hud_panel = nil;
static BSHudView *g_hud_view = nil;
static uint64_t g_hud_generation = 0;

@interface BSMenuTarget : NSObject
@end

static void bs_push_hotkey_event(int32_t code);
void bs_restore_all_parked(void);

@implementation BSMenuTarget

- (void)onSelectWorkspace:(NSMenuItem *)sender {
    int32_t ws = (int32_t)sender.tag;
    if (ws >= 1 && ws <= 9) {
        bs_push_hotkey_event(ws);
    }
}

- (void)onToggleLayout:(id)sender {
    (void)sender;
    bs_push_hotkey_event(203);
}

- (void)onSyncLayout:(id)sender {
    (void)sender;
    bs_push_hotkey_event(205);
}

- (void)onOpenApp:(id)sender {
    (void)sender;
    [NSApp activateIgnoringOtherApps:YES];
    for (NSWindow *w in [NSApp windows]) {
        if (w != g_hud_panel) {
            [w makeKeyAndOrderFront:nil];
        }
    }
}

- (void)onRestoreAll:(id)sender {
    (void)sender;
    bs_restore_all_parked();
}

- (void)onQuitApp:(id)sender {
    (void)sender;
    bs_restore_all_parked();
    [NSApp terminate:nil];
}

@end

static NSStatusItem *g_status_item = nil;
static BSMenuTarget *g_menu_target = nil;
static NSMenuItem *g_ws_menu_items[9] = {0};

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

static void bs_push_hotkey_event(int32_t code) {
    pthread_mutex_lock(&g_queue_lock);
    int32_t next_tail = (g_queue_tail + 1) % BS_HOTKEY_QUEUE_CAP;
    if (next_tail != g_queue_head) {
        g_hotkey_queue[g_queue_tail] = code;
        g_queue_tail = next_tail;
    }
    pthread_mutex_unlock(&g_queue_lock);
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
        NSDictionary *opts = @{ (__bridge id)kAXTrustedCheckOptionPrompt : @YES };
        Boolean trusted = AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)opts);
        if (!trusted) {
            NSURL *url = [NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"];
            if (url != nil) {
                [[NSWorkspace sharedWorkspace] openURL:url];
            }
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

static int32_t bs_collect_visible_window_ids(CGWindowID *out_ids, int32_t cap, int32_t *out_has_list) {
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

int32_t bs_refresh_windows(void) {
    @autoreleasepool {
        bs_clear_snapshot();
        if (!AXIsProcessTrusted()) {
            return 0;
        }

        CGWindowID visible_wids[1024];
        int32_t has_cg_list = 0;
        int32_t visible_wid_count = bs_collect_visible_window_ids(visible_wids, 1024, &has_cg_list);

        pid_t self_pid = getpid();
        NSWorkspace *ws = [NSWorkspace sharedWorkspace];
        NSRunningApplication *front_app = [ws frontmostApplication];
        pid_t front_pid = front_app ? front_app.processIdentifier : -1;

        uint64_t focused_handle = 0;
        if (front_pid > 0 && front_pid != self_pid) {
            AXUIElementRef front_ax = AXUIElementCreateApplication(front_pid);
            if (front_ax != NULL) {
                CFTypeRef focused_win = NULL;
                if (AXUIElementCopyAttributeValue(front_ax, kAXFocusedWindowAttribute, &focused_win) == kAXErrorSuccess && focused_win != NULL) {
                    focused_handle = bs_get_handle_for_window(front_pid, (AXUIElementRef)focused_win, 0);
                    CFRelease(focused_win);
                }
                CFRelease(front_ax);
            }
        }

        NSArray<NSRunningApplication *> *apps = [ws runningApplications];
        for (NSRunningApplication *app in apps) {
            if (g_window_count >= BS_MAX_WINDOWS) break;
            if (app.activationPolicy != NSApplicationActivationPolicyRegular) continue;
            pid_t pid = app.processIdentifier;
            if (pid == self_pid || pid <= 0) continue;
            if (app.isHidden) continue;

            AXUIElementRef app_ax = AXUIElementCreateApplication(pid);
            if (app_ax == NULL) continue;

            CFTypeRef windows_ref = NULL;
            AXError err = AXUIElementCopyAttributeValue(app_ax, kAXWindowsAttribute, &windows_ref);
            CFRelease(app_ax);
            if (err != kAXErrorSuccess || windows_ref == NULL) continue;

            CFArrayRef win_array = (CFArrayRef)windows_ref;
            CFIndex count = CFArrayGetCount(win_array);
            for (CFIndex i = 0; i < count; i++) {
                if (g_window_count >= BS_MAX_WINDOWS) break;
                AXUIElementRef win = (AXUIElementRef)CFArrayGetValueAtIndex(win_array, i);
                if (win == NULL) continue;

                // Skip minimized windows
                CFTypeRef min_ref = NULL;
                if (AXUIElementCopyAttributeValue(win, kAXMinimizedAttribute, &min_ref) == kAXErrorSuccess && min_ref != NULL) {
                    Boolean is_min = (min_ref == kCFBooleanTrue);
                    CFRelease(min_ref);
                    if (is_min) continue;
                }

                // Require AXWindow role (skips Finder Desktop AXScrollArea and non-window elements)
                CFTypeRef role_ref = NULL;
                int is_window_role = 0;
                if (AXUIElementCopyAttributeValue(win, kAXRoleAttribute, &role_ref) == kAXErrorSuccess && role_ref != NULL) {
                    if (CFGetTypeID(role_ref) == CFStringGetTypeID()) {
                        is_window_role = (CFStringCompare((CFStringRef)role_ref, kAXWindowRole, 0) == kCFCompareEqualTo);
                    }
                    CFRelease(role_ref);
                }
                if (!is_window_role) continue;

                // Filter to standard windows (skip sheets, popovers, system dialogs, and elements without a subrole)
                CFTypeRef subrole_ref = NULL;
                int is_standard = 0;
                if (AXUIElementCopyAttributeValue(win, kAXSubroleAttribute, &subrole_ref) == kAXErrorSuccess && subrole_ref != NULL) {
                    if (CFGetTypeID(subrole_ref) == CFStringGetTypeID()) {
                        is_standard = (CFStringCompare((CFStringRef)subrole_ref, kAXStandardWindowSubrole, 0) == kCFCompareEqualTo);
                    }
                    CFRelease(subrole_ref);
                }
                if (!is_standard) continue;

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

                double wx = 0, wy = 0, ww = 0, wh = 0;
                bs_get_window_rect(win, &wx, &wy, &ww, &wh);
                if (ww < 50.0 || wh < 50.0) continue;

                uint64_t handle = bs_get_handle_for_window(pid, win, (int32_t)i);

                BSWindowEntry *entry = &g_windows[g_window_count];
                memset(entry, 0, sizeof(*entry));
                entry->handle = handle;
                entry->pid = pid;
                entry->is_focused = (focused_handle != 0 && handle == focused_handle) ? 1 : 0;
                entry->x = wx;
                entry->y = wy;
                entry->w = ww;
                entry->h = wh;
                bs_copy_cstr(entry->app_name, sizeof(entry->app_name), app.localizedName ?: @"App");

                CFTypeRef title_ref = NULL;
                if (AXUIElementCopyAttributeValue(win, kAXTitleAttribute, &title_ref) == kAXErrorSuccess && title_ref != NULL) {
                    if (CFGetTypeID(title_ref) == CFStringGetTypeID()) {
                        bs_copy_cstr(entry->title, sizeof(entry->title), (__bridge NSString *)title_ref);
                    }
                    CFRelease(title_ref);
                }
                if (entry->title[0] == '\0') {
                    strlcpy(entry->title, entry->app_name, sizeof(entry->title));
                }

                CFRetain(win);
                entry->ax_win = win;
                g_window_count++;
            }
            CFRelease(windows_ref);
        }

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

int32_t bs_set_window_frame(uint64_t handle, double x, double y, double w, double h) {
    BSWindowEntry *entry = bs_find_entry(handle);
    if (entry == NULL || entry->ax_win == NULL) return 0;

    AXUIElementRef app_ax = NULL;
    Boolean enhanced = bs_disable_enhanced_ui(entry->pid, &app_ax);

    CGPoint pt = CGPointMake(x, y);
    CGSize sz = CGSizeMake(w, h);
    AXValueRef pos_val = AXValueCreate(kAXValueCGPointType, &pt);
    AXValueRef size_val = AXValueCreate(kAXValueCGSizeType, &sz);

    // Move on-screen first, then resize, then re-apply position & size in case macOS clamped during unparking
    AXError e1 = AXUIElementSetAttributeValue(entry->ax_win, kAXPositionAttribute, pos_val);
    AXError e2 = AXUIElementSetAttributeValue(entry->ax_win, kAXSizeAttribute, size_val);
    AXUIElementSetAttributeValue(entry->ax_win, kAXPositionAttribute, pos_val);
    AXUIElementSetAttributeValue(entry->ax_win, kAXSizeAttribute, size_val);

    if (pos_val) CFRelease(pos_val);
    if (size_val) CFRelease(size_val);
    bs_restore_enhanced_ui(app_ax, enhanced);

    double ax = x, ay = y, aw = w, ah = h;
    bs_get_window_rect(entry->ax_win, &ax, &ay, &aw, &ah);
    entry->x = ax;
    entry->y = ay;
    entry->w = aw > 0.0 ? aw : w;
    entry->h = ah > 0.0 ? ah : h;
    bs_clear_pre_park(handle);
    return (e1 == kAXErrorSuccess || e2 == kAXErrorSuccess) ? 1 : 0;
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
    if (x) *x = entry->x;
    if (y) *y = entry->y;
    if (w) *w = entry->w;
    if (h) *h = entry->h;
    return 1;
}

int32_t bs_focus_window(uint64_t handle) {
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

int32_t bs_park_window(uint64_t handle) {
    BSWindowEntry *entry = bs_find_entry(handle);
    if (entry == NULL || entry->ax_win == NULL) return 0;

    double px = 0.0, py = 0.0;
    bs_get_parking_point(&px, &py);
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

void bs_restore_all_parked(void) {
    @autoreleasepool {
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

static OSStatus bs_hotkey_callback(EventHandlerCallRef next_handler, EventRef event, void *user_data) {
    (void)next_handler;
    (void)user_data;
    EventHotKeyID hk_id;
    OSStatus status = GetEventParameter(
        event,
        kEventParamDirectObject,
        typeEventHotKeyID,
        NULL,
        sizeof(hk_id),
        NULL,
        &hk_id
    );
    if (status == noErr && hk_id.signature == 'BLDS') {
        bs_push_hotkey_event((int32_t)hk_id.id);
    }
    return noErr;
}

static void bs_add_hotkey(uint32_t keycode, uint32_t modifiers, uint32_t event_id) {
    if (g_hotkey_ref_count >= BS_MAX_HOTKEYS) return;
    EventHotKeyID hk_id = { .signature = 'BLDS', .id = event_id };
    EventHotKeyRef ref = NULL;
    OSStatus st = RegisterEventHotKey(keycode, modifiers, hk_id, GetApplicationEventTarget(), 0, &ref);
    if (st == noErr && ref != NULL) {
        g_hotkey_refs[g_hotkey_ref_count++] = ref;
    }
}

// Load the private framework optionally so keyboard switching stays available
// if macOS removes the API. Callbacks can run off the main thread.
typedef int (*BSFrameCallback)(void *, BSContact *, int, double, int);
static CFArrayRef g_devices;
static BSSwipe *g_swipes;
static pthread_mutex_t g_swipe_lock = PTHREAD_MUTEX_INITIALIZER;
static void (*bs_unregister_frame)(void *, BSFrameCallback);
static void (*bs_stop_device)(void *);

static int bs_contact_frame(void *device, BSContact *contacts, int count, double now, int frame) {
    (void)frame;
    pthread_mutex_lock(&g_swipe_lock);
    if (g_devices) {
        CFIndex i = CFArrayGetFirstIndexOfValue(g_devices, CFRangeMake(0, CFArrayGetCount(g_devices)), device);
        if (i != kCFNotFound) {
            int code = bs_swipe_frame(&g_swipes[i], contacts, count, now);
            if (code) bs_push_hotkey_event(code);
        }
    }
    pthread_mutex_unlock(&g_swipe_lock);
    return 0;
}

static void bs_start_swipes(void) {
    static void *lib;
    if (!lib) lib = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_LAZY | RTLD_LOCAL);
    if (!lib) return;
    CFArrayRef (*list)(void) = dlsym(lib, "MTDeviceCreateList");
    void (*register_frame)(void *, BSFrameCallback) = dlsym(lib, "MTRegisterContactFrameCallback");
    void (*start)(void *, int) = dlsym(lib, "MTDeviceStart");
    bs_unregister_frame = dlsym(lib, "MTUnregisterContactFrameCallback");
    bs_stop_device = dlsym(lib, "MTDeviceStop");
    if (!list || !register_frame || !start || !bs_unregister_frame || !bs_stop_device) return;

    CFArrayRef devices = list();
    if (!devices) return;
    CFIndex count = CFArrayGetCount(devices);
    BSSwipe *states = calloc(count, sizeof(BSSwipe));
    if (!states) {
        CFRelease(devices);
        return;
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
}

static void bs_stop_swipes(void) {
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

int32_t bs_register_hotkeys(void) {
    if (g_hotkeys_registered) {
        return g_hotkey_ref_count;
    }
    EventTypeSpec spec = { .eventClass = kEventClassKeyboard, .eventKind = kEventHotKeyPressed };
    OSStatus st = InstallApplicationEventHandler(&bs_hotkey_callback, 1, &spec, NULL, &g_hotkey_handler_ref);
    if (st != noErr) {
        return -1;
    }

    const uint32_t num_keys[9] = {
        kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3,
        kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6,
        kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9
    };

    // Option + 1..9 -> switch workspace 1..9
    for (uint32_t i = 0; i < 9; i++) {
        bs_add_hotkey(num_keys[i], optionKey, i + 1);
    }
    // Option + Shift + 1..9 -> move focused window to workspace 1..9
    for (uint32_t i = 0; i < 9; i++) {
        bs_add_hotkey(num_keys[i], optionKey | shiftKey, 101 + i);
    }
    // Option + J / K -> cycle next / prev window in active workspace (Monocle cycling)
    bs_add_hotkey(kVK_ANSI_J, optionKey, 201);
    bs_add_hotkey(kVK_ANSI_K, optionKey, 202);
    // Option + M -> toggle Monocle <-> Split-Tile layout
    bs_add_hotkey(kVK_ANSI_M, optionKey, 203);
    // Option + F -> toggle focused window Floating <-> Managed
    bs_add_hotkey(kVK_ANSI_F, optionKey, 204);
    // Option + R -> refresh & re-apply layout
    bs_add_hotkey(kVK_ANSI_R, optionKey, 205);
    // Option + Tab -> switch to previous workspace
    bs_add_hotkey(kVK_Tab, optionKey, 208);

    bs_start_swipes();
    g_hotkeys_registered = 1;
    if (!g_exit_hooks_installed) {
        g_exit_hooks_installed = 1;
        atexit(bs_restore_all_parked);
        [[NSNotificationCenter defaultCenter]
            addObserverForName:NSApplicationWillTerminateNotification
                        object:nil
                         queue:nil
                    usingBlock:^(NSNotification * _Nonnull note) {
                        (void)note;
                        bs_restore_all_parked();
                    }];
    }
    return g_hotkey_ref_count;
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

void bs_unregister_hotkeys(void) {
    bs_stop_swipes();
    bs_restore_all_parked();
    for (int32_t i = 0; i < g_hotkey_ref_count; i++) {
        if (g_hotkey_refs[i] != NULL) {
            UnregisterEventHotKey(g_hotkey_refs[i]);
            g_hotkey_refs[i] = NULL;
        }
    }
    g_hotkey_ref_count = 0;
    if (g_hotkey_handler_ref != NULL) {
        RemoveEventHandler(g_hotkey_handler_ref);
        g_hotkey_handler_ref = NULL;
    }
    g_hotkeys_registered = 0;
    if (g_hud_panel != nil) {
        [g_hud_panel orderOut:nil];
        g_hud_panel = nil;
        g_hud_view = nil;
    }
    if (g_status_item != nil) {
        [[NSStatusBar systemStatusBar] removeStatusItem:g_status_item];
        g_status_item = nil;
        g_menu_target = nil;
        for (int i = 0; i < 9; i++) {
            g_ws_menu_items[i] = nil;
        }
    }
    bs_clear_snapshot();
}

void bs_update_menubar(int32_t active_ws, int32_t occupied_mask) {
    dispatch_async(dispatch_get_main_queue(), ^{
        @autoreleasepool {
            if (g_status_item == nil) {
                g_initial_workspace = active_ws;
                g_menu_target = [[BSMenuTarget alloc] init];
                g_status_item = [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];

                NSStatusBarButton *btn = g_status_item.button;
                if (btn != nil) {
                    NSImage *icon = [NSImage imageWithSystemSymbolName:@"rectangle.stack.fill" accessibilityDescription:@"bloodslides"];
                    if (icon != nil) {
                        [icon setTemplate:YES];
                        btn.image = icon;
                        btn.imagePosition = NSImageLeft;
                    }
                    btn.font = [NSFont monospacedDigitSystemFontOfSize:12.5 weight:NSFontWeightSemibold];
                }

                NSMenu *menu = [[NSMenu alloc] initWithTitle:@"bloodslides"];
                for (int i = 1; i <= 9; i++) {
                    NSString *title = [NSString stringWithFormat:@"Workspace %d", i];
                    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:@selector(onSelectWorkspace:) keyEquivalent:@""];
                    item.target = g_menu_target;
                    item.tag = i;
                    [menu addItem:item];
                    g_ws_menu_items[i - 1] = item;
                }

                [menu addItem:[NSMenuItem separatorItem]];

                NSMenuItem *layoutItem = [[NSMenuItem alloc] initWithTitle:@"Cycle Layout" action:@selector(onToggleLayout:) keyEquivalent:@""];
                layoutItem.target = g_menu_target;
                [menu addItem:layoutItem];

                NSMenuItem *syncItem = [[NSMenuItem alloc] initWithTitle:@"Sync Layout" action:@selector(onSyncLayout:) keyEquivalent:@""];
                syncItem.target = g_menu_target;
                [menu addItem:syncItem];

                [menu addItem:[NSMenuItem separatorItem]];

                NSMenuItem *openItem = [[NSMenuItem alloc] initWithTitle:@"Open bloodslides" action:@selector(onOpenApp:) keyEquivalent:@""];
                openItem.target = g_menu_target;
                [menu addItem:openItem];

                NSMenuItem *restoreItem = [[NSMenuItem alloc] initWithTitle:@"Restore All Windows" action:@selector(onRestoreAll:) keyEquivalent:@""];
                restoreItem.target = g_menu_target;
                [menu addItem:restoreItem];

                [menu addItem:[NSMenuItem separatorItem]];

                NSMenuItem *quitItem = [[NSMenuItem alloc] initWithTitle:@"Quit bloodslides" action:@selector(onQuitApp:) keyEquivalent:@"q"];
                quitItem.target = g_menu_target;
                [menu addItem:quitItem];

                g_status_item.menu = menu;
            }

            if (g_status_item.button != nil) {
                g_status_item.button.title = [NSString stringWithFormat:@" %d", active_ws];
            }

            for (int i = 1; i <= 9; i++) {
                NSMenuItem *item = g_ws_menu_items[i - 1];
                if (item == nil) continue;
                BOOL occupied = ((occupied_mask & (1 << (i - 1))) != 0);
                item.state = (i == active_ws) ? NSControlStateValueOn : NSControlStateValueOff;
                item.title = occupied
                    ? [NSString stringWithFormat:@"Workspace %d  •", i]
                    : [NSString stringWithFormat:@"Workspace %d", i];
            }
        }
    });
}

void bs_show_workspace_hud(int32_t active_ws, int32_t occupied_mask, const uint8_t *subtitle, int32_t subtitle_len) {
    NSString *subStr = @"";
    if (subtitle != NULL && subtitle_len > 0) {
        NSString *decoded = [[NSString alloc] initWithBytes:subtitle length:(NSUInteger)subtitle_len encoding:NSUTF8StringEncoding];
        if (decoded != nil) {
            subStr = decoded;
        }
    }

    dispatch_async(dispatch_get_main_queue(), ^{
        @autoreleasepool {
            const CGFloat hudH = BSHudCellSize + 2 * BSHudPadding;
            const CGFloat hudW = hudH + (BSHudCount - 1) * BSHudStep;
            const CGFloat cornerRadius = 6.0;

            NSScreen *screen = [NSScreen mainScreen] ?: [NSScreen screens].firstObject;
            NSRect vis = screen ? screen.visibleFrame : NSMakeRect(0, 0, 1440, 900);
            CGFloat x = NSMidX(vis) - hudW * 0.5;
            CGFloat y = vis.origin.y + 56.0;
            NSRect frame = NSMakeRect(x, y, hudW, hudH);

            if (g_hud_panel == nil) {
                NSPanel *panel = [[NSPanel alloc]
                    initWithContentRect:frame
                              styleMask:(NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel)
                                backing:NSBackingStoreBuffered
                                  defer:NO];
                [panel setOpaque:NO];
                [panel setBackgroundColor:[NSColor clearColor]];
                [panel setHasShadow:YES];
                [panel setLevel:NSStatusWindowLevel];
                [panel setIgnoresMouseEvents:YES];
                [panel setHidesOnDeactivate:NO];
                [panel setCollectionBehavior:(NSWindowCollectionBehaviorCanJoinAllSpaces |
                                              NSWindowCollectionBehaviorTransient |
                                              NSWindowCollectionBehaviorFullScreenAuxiliary)];

                NSRect localBounds = NSMakeRect(0, 0, hudW, hudH);
                BSHudView *view = [[BSHudView alloc] initWithFrame:localBounds];
                view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;

                NSView *rootView = nil;
#if defined(__MAC_26_0)
                if (@available(macOS 26.0, *)) {
                    NSGlassEffectView *glass = [[NSGlassEffectView alloc] initWithFrame:localBounds];
                    glass.cornerRadius = cornerRadius;
                    // AppKit adapts foreground content to the backdrop inside the glass.
                    glass.contentView = view;
                    rootView = glass;
                }
#endif
                if (rootView == nil) {
                    NSVisualEffectView *vev = [[NSVisualEffectView alloc] initWithFrame:localBounds];
                    vev.material = NSVisualEffectMaterialHUDWindow;
                    vev.blendingMode = NSVisualEffectBlendingModeBehindWindow;
                    vev.state = NSVisualEffectStateActive;
                    vev.wantsLayer = YES;
                    vev.layer.cornerRadius = cornerRadius;
                    vev.layer.masksToBounds = YES;
                    [vev addSubview:view];
                    rootView = vev;
                }

                [panel setContentView:rootView];

                g_hud_panel = panel;
                g_hud_view = view;
            } else {
                [g_hud_panel setFrame:frame display:NO];
            }

#if defined(__MAC_26_0)
            if (@available(macOS 26.0, *)) {
                NSGlassEffectView *glass = (NSGlassEffectView *)g_hud_panel.contentView;
                BOOL regular = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceTransparency;
                glass.style = regular ? NSGlassEffectViewStyleRegular : NSGlassEffectViewStyleClear;
            }
#endif
            [g_hud_view showWorkspace:active_ws occupiedMask:occupied_mask];
            [g_hud_panel setAccessibilityLabel:subStr];

            g_hud_generation++;
            uint64_t my_gen = g_hud_generation;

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
