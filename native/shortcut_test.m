// Standalone AppKit test. Synthetic events stay in this process.
#import "macos_wm.m"
#import <assert.h>
static void checkKey(unsigned short code, NSEventModifierFlags flags, int expected) {
    bs_capture_shortcut(1);
    NSEvent *event = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint
        modifierFlags:flags timestamp:0 windowNumber:0 context:nil characters:@"a"
        charactersIgnoringModifiers:@"a" isARepeat:NO keyCode:code];
    [NSApp postEvent:event atStart:YES];
    // A peek must leave the capture armed. Blood then dequeues without sendEvent:.
    assert([NSApp nextEventMatchingMask:NSEventMaskKeyDown untilDate:NSDate.distantPast
                                 inMode:NSDefaultRunLoopMode dequeue:NO] != nil);
    assert(bs_take_shortcut() == 0);
    NSEvent *remaining = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:NSDate.distantPast
                                             inMode:NSDefaultRunLoopMode dequeue:YES];
    assert((remaining != nil) == (code == kVK_Tab && flags == 0));
    assert(bs_take_shortcut() == expected);
    assert(bs_take_shortcut() == 0);
}
int main(void) {
    @autoreleasepool {
        // Keep capture notifications away from any running daemon.
        setenv("HOME", "/dev/null", 1);
        g_settings_pid = getpid();
        bs_ipc_push_cmd("capture1", 8);
        assert(atomic_load(&g_recording_shortcut));
        bs_ipc_push_cmd("capture0", 8);
        assert(!atomic_load(&g_recording_shortcut));
        g_settings_pid = 0;
        bs_settings_init();
        checkKey(kVK_ANSI_A, NSEventModifierFlagControl, 257);
        checkKey(kVK_RightArrow, NSEventModifierFlagOption, 1 + 2 * 256 + kVK_RightArrow);
        checkKey(kVK_Escape, 0, -1);
        checkKey(kVK_Tab, 0, -1);
        checkKey(kVK_Tab, NSEventModifierFlagOption, 1 + 2 * 256 + kVK_Tab);
        bs_capture_shortcut(1);
        [NSNotificationCenter.defaultCenter postNotificationName:NSApplicationDidResignActiveNotification object:NSApp];
        assert(bs_take_shortcut() == -1);
        puts("capture OK");
    }
}
