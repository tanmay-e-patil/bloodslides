#import "macos_wm.m"
#import <WebKit/WebKit.h>
static NSWindow *win;
static WKWebView *web;
static BSHudView *hud;
static SCStream *stream;
static SCRecordingOutput *out;
static int last;
@interface Driver:NSObject<WKScriptMessageHandler,SCRecordingOutputDelegate,WKNavigationDelegate>
@end
@implementation Driver
-(void)userContentController:(WKUserContentController*)u didReceiveScriptMessage:(WKScriptMessage*)msg{
 NSArray<NSNumber*>* a=msg.body;
 int n=a[0].intValue;
 BOOL themeChanged = g_theme_is_hex != a[1].boolValue;
 if(n!=last || themeChanged){
 g_theme_is_hex=a[1].boolValue; last=n;
 ++g_hud_generation;
 [hud showWorkspace:n occupiedMask:15 tray:@[@1,@2,@3,@4]];
 if (themeChanged && !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) {
     [hud animateTheme:g_theme_is_hex generation:g_hud_generation];
 }
 }
 hud.alphaValue=a[2].doubleValue;
 double z=a[5].doubleValue;
 hud.frame=NSMakeRect(a[3].doubleValue-76*z,576-a[4].doubleValue-52*z,152*z,124*z);
 hud.bounds=NSMakeRect(0,0,152,124);
}
-(void)webView:(WKWebView*)view didFinishNavigation:(WKNavigation*)navigation{
 [SCShareableContent getShareableContentWithCompletionHandler:^(SCShareableContent* content,NSError* error){
 for(SCWindow *w in content.windows)if(w.windowID==win.windowNumber){
 SCContentFilter *filter=[[SCContentFilter alloc]initWithDesktopIndependentWindow:w];
 SCStreamConfiguration *config=[SCStreamConfiguration new];
 config.width=2048;config.height=1152;config.showsCursor=NO;config.ignoreShadowsSingleWindow=YES;
 config.minimumFrameInterval=CMTimeMake(1,60);
 stream=[[SCStream alloc]initWithFilter:filter configuration:config delegate:nil];
 SCRecordingOutputConfiguration *r=[SCRecordingOutputConfiguration new];
 r.outputURL=[NSURL fileURLWithPath:NSProcessInfo.processInfo.arguments[1]];r.outputFileType=AVFileTypeQuickTimeMovie;
 out=[[SCRecordingOutput alloc]initWithConfiguration:r delegate:self];
 NSError *err=nil;if(![stream addRecordingOutput:out error:&err]){NSLog(@"%@",err);exit(1);}
 [stream startCaptureWithCompletionHandler:^(NSError *e){if(e){NSLog(@"%@",e);exit(2);}}];return;
 }
 NSLog(@"No demo window %@",error);exit(3);
 }];
}
-(void)recordingOutputDidStartRecording:(SCRecordingOutput*)o{
 dispatch_async(dispatch_get_main_queue(),^{
 [web evaluateJavaScript:@"t=0;run(true)" completionHandler:nil];
 dispatch_after(dispatch_time(DISPATCH_TIME_NOW,28*NSEC_PER_SEC),dispatch_get_main_queue(),^{[stream stopCaptureWithCompletionHandler:nil];});
 });
}
-(void)recordingOutput:(SCRecordingOutput*)o didFailWithError:(NSError*)e{NSLog(@"%@",e);exit(4);}
-(void)recordingOutputDidFinishRecording:(SCRecordingOutput*)o{exit(0);}
@end
int main(){@autoreleasepool{
 [NSApplication sharedApplication];[NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
 Driver *driver=[Driver new];
 WKWebViewConfiguration *conf=[WKWebViewConfiguration new];
 [conf.userContentController addScriptMessageHandler:driver name:@"nativeHUD"];
 NSRect rect=NSMakeRect(0,0,1024,576);
 win=[[NSWindow alloc]initWithContentRect:rect styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
 web=[[WKWebView alloc]initWithFrame:rect configuration:conf];web.navigationDelegate=driver;
 [win.contentView addSubview:web];
 hud=[[BSHudView alloc]initWithFrame:NSMakeRect(0,0,152,124)];[win.contentView addSubview:hud];
 [win center];[win orderFrontRegardless];
 NSURL *file=[NSURL fileURLWithPath:@"scripts/demo/preview.html"];
 [web loadFileURL:file allowingReadAccessToURL:file.URLByDeletingLastPathComponent];
 dispatch_after(dispatch_time(DISPATCH_TIME_NOW,38*NSEC_PER_SEC),dispatch_get_main_queue(),^{exit(5);});
 [NSApp run];
}}
