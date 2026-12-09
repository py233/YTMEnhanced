// On the Mac every UIWindow a test shows is an AppKit window, and the suite
// runs inside a real UIApplication: each run came to the front over whatever
// the user was working in and took the focus. Here the test app never
// activates, and its windows are see-through, ignore the mouse and stay behind
// every other window. UIKit still has them shown, so layout, display links and
// key-window state run exactly as before.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>

static void YTMUQuiet(id window) {
    ((void (*)(id, SEL, double))objc_msgSend)(window, sel_registerName("setAlphaValue:"), 0.0);
    ((void (*)(id, SEL, BOOL))objc_msgSend)(window, sel_registerName("setIgnoresMouseEvents:"), YES);
}

id YTMUTestAppNapActivity;   // held for the whole run
static IMP YTMUOriginalOrderWindow;
static void YTMUOrderWindow(id self, SEL _cmd, NSInteger place, NSInteger other) {
    if (place != 0) { YTMUQuiet(self); place = -1; other = 0; }   // NSWindowBelow, behind everything
    ((void (*)(id, SEL, NSInteger, NSInteger))YTMUOriginalOrderWindow)(self, _cmd, place, other);
}
static void YTMUOrderFrontRegardless(id self, SEL _cmd) { YTMUOrderWindow(self, sel_registerName("orderWindow:relativeTo:"), 1, 0); }
static void YTMUNoActivate(id self, SEL _cmd, BOOL flag) {}
static void YTMUNoActivateBare(id self, SEL _cmd) {}
static BOOL YTMUNoActivateWithOptions(id self, SEL _cmd, NSUInteger options) { return NO; }

static void YTMUReplace(Class c, const char *name, IMP imp, IMP *original) {
    Method m = c ? class_getInstanceMethod(c, sel_registerName(name)) : NULL;
    if (!m) return;
    IMP old = method_setImplementation(m, imp);
    if (original) *original = old;
}

__attribute__((constructor)) static void YTMUTestQuietWindows(void) {
    // A background app whose windows nobody sees is what App Nap slows down:
    // its timers fire late and the timing tests' waits run out. Opt out.
    YTMUTestAppNapActivity = [NSProcessInfo.processInfo beginActivityWithOptions:NSActivityUserInitiated | NSActivityLatencyCritical
                                                                          reason:@"host tests run in the background"];
    Class window = NSClassFromString(@"NSWindow");
    Class app = NSClassFromString(@"NSApplication");
    Class running = NSClassFromString(@"NSRunningApplication");
    if (!window) { fprintf(stderr, "quiet windows: AppKit not loaded, windows may come to the front\n"); return; }
    YTMUReplace(window, "orderWindow:relativeTo:", (IMP)YTMUOrderWindow, &YTMUOriginalOrderWindow);
    YTMUReplace(window, "orderFrontRegardless", (IMP)YTMUOrderFrontRegardless, NULL);
    YTMUReplace(app, "activateIgnoringOtherApps:", (IMP)YTMUNoActivate, NULL);
    YTMUReplace(app, "activate", (IMP)YTMUNoActivateBare, NULL);
    YTMUReplace(running, "activateWithOptions:", (IMP)YTMUNoActivateWithOptions, NULL);
}
