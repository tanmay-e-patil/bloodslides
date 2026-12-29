// Built only for update-enabled bundles. The daemon owns the sole updater.
#import <Sparkle/Sparkle.h>
#import <Cocoa/Cocoa.h>

@interface BSUpdater : NSObject <SPUUpdaterDelegate, SPUStandardUserDriverDelegate>
@property SPUStandardUpdaterController *controller;
@property NSMenuItem *action;
@property NSMenuItem *automatic;
@property(copy) void (^restart)(void);
@property(copy) void (^resume)(void);
@property(copy) void (^flush)(void);
@end

@implementation BSUpdater
- (void)show:(NSString *)label {
    self.action.title = label;
    [NSUserDefaults.standardUserDefaults setObject:label forKey:@"BSUpdateLabel"];
}
- (void)idle {
    if (!self.restart) [self show:@"Check for Updates…"];
}
- (void)attach:(NSMenu *)menu flush:(void (^)(void))flush {
    self.flush = flush;
    self.action = [menu addItemWithTitle:@"" action:@selector(check:) keyEquivalent:@""];
    self.action.target = self;
    [self idle];
    NSURL *app = NSBundle.mainBundle.bundleURL;
    if (![NSFileManager.defaultManager isWritableFileAtPath:app.URLByDeletingLastPathComponent.path]
        || [app.path containsString:@"/AppTranslocation/"]) {
        [self show:@"Download Latest Version…"];
        return;
    }
    self.controller = [[SPUStandardUpdaterController alloc] initWithStartingUpdater:NO updaterDelegate:self userDriverDelegate:self];
    [self.controller startUpdater];
    self.automatic = [menu addItemWithTitle:@"Automatically Check for Updates" action:@selector(toggle:) keyEquivalent:@""];
    self.automatic.target = self;
    self.automatic.state = self.controller.updater.automaticallyChecksForUpdates;
    NSMenuItem *notes = [menu addItemWithTitle:@"Release Notes…" action:@selector(notes:) keyEquivalent:@""];
    notes.target = self;
}
- (void)notes:(id)sender {
    [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"https://github.com/tanmay-e-patil/bloodslides/releases/latest"]];
}
- (void)toggle:(id)sender {
    SPUUpdater *u = self.controller.updater;
    u.automaticallyChecksForUpdates = !u.automaticallyChecksForUpdates;
    self.automatic.state = u.automaticallyChecksForUpdates;
}
- (void)check:(id)sender {
    if (!self.controller) { [self notes:nil]; return; }
    if (self.restart) { self.restart(); return; }
    [self.controller checkForUpdates:sender];
}
- (BOOL)supportsGentleScheduledUpdateReminders { return YES; }
- (BOOL)standardUserDriverShouldHandleShowingScheduledUpdate:(SUAppcastItem *)item andInImmediateFocus:(BOOL)focus {
    return NO;
}
- (void)standardUserDriverWillHandleShowingUpdate:(BOOL)handled forUpdate:(SUAppcastItem *)item state:(SPUUserUpdateState *)state {
    if (!handled) [self show:@"Review Update…"];
}
- (void)standardUserDriverWillFinishUpdateSession { [self idle]; }
- (void)updater:(SPUUpdater *)u willDownloadUpdate:(SUAppcastItem *)item withRequest:(NSMutableURLRequest *)request {
    [self show:@"Downloading Update…"];
}
- (BOOL)updater:(SPUUpdater *)u willInstallUpdateOnQuit:(SUAppcastItem *)item immediateInstallationBlock:(void (^)(void))install {
    self.restart = install;
    [self show:@"Restart to Update"];
    return YES;
}
- (void)updater:(SPUUpdater *)u didFinishUpdateCycleForUpdateCheck:(SPUUpdateCheck)check error:(NSError *)error {
    self.restart = nil;
    [self idle];
}
- (BOOL)updater:(SPUUpdater *)u shouldPostponeRelaunchForUpdate:(SUAppcastItem *)item untilInvokingBlock:(void (^)(void))install {
    self.resume = install;
    self.flush();
    return YES;
}
- (void)resumeInstallation {
    void (^install)(void) = self.resume;
    self.resume = nil;
    if (install) install();
}
@end
