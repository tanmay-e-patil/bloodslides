// Run in a disposable copy of the packaged app, without starting the WM.
#import <Cocoa/Cocoa.h>
#import <dlfcn.h>
#import <assert.h>

@protocol TestUpdater
- (void)attach:(NSMenu *)menu flush:(void (^)(void))flush;
- (void)check:(id)sender;
- (BOOL)updater:(id)u willInstallUpdateOnQuit:(id)item immediateInstallationBlock:(void (^)(void))install;
- (BOOL)updater:(id)u shouldPostponeRelaunchForUpdate:(id)item untilInvokingBlock:(void (^)(void))install;
- (void)resumeInstallation;
@end

int main(void) {
    @autoreleasepool {
        assert([[NSBundle.mainBundle objectForInfoDictionaryKey:@"SUVerifyUpdateBeforeExtraction"] boolValue]);
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        [NSApp finishLaunching];
        NSString *path = [NSBundle.mainBundle.privateFrameworksPath stringByAppendingPathComponent:@"Updater.dylib"];
        if (!dlopen(path.fileSystemRepresentation, RTLD_LOCAL | RTLD_NOW)) {
            fprintf(stderr, "%s\n", dlerror());
            return 1;
        }
        id<TestUpdater> updater = [NSClassFromString(@"BSUpdater") new];
        NSMenu *menu = [NSMenu new];
        __block int phase = 0;
        [updater attach:menu flush:^{ assert(phase == 1); phase++; }];
        assert(menu.numberOfItems == 1);
        assert([[menu itemAtIndex:0].title hasPrefix:@"Check"]);
        assert([updater updater:nil willInstallUpdateOnQuit:nil immediateInstallationBlock:^{ phase++; }]);
        assert([[menu itemAtIndex:0].title hasPrefix:@"Restart"]);
        [updater check:nil];
        assert(phase == 1);
        assert([updater updater:nil shouldPostponeRelaunchForUpdate:nil untilInvokingBlock:^{ phase++; }]);
        assert(phase == 2);
        [updater resumeInstallation];
        [updater resumeInstallation];
        assert(phase == 3);
        puts("Updater loaded, staged restart and session flush passed.");
    }
}
