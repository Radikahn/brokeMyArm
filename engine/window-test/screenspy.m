// Loaded into Wine by screens-test.sh. Brings the test program to the front and says
// each time this changes:
//
//   SPY main=<captured|free> other=<captured|free> window=<seen|hidden>
//
// A captured display is black, except for the windows above its shield.
#import <Cocoa/Cocoa.h>
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

static NSString *state(NSWindow *window) {
    CGDirectDisplayID displays[8];
    uint32_t count = 0;
    BOOL main = NO, other = NO;
    CGGetOnlineDisplayList(8, displays, &count);
    for (uint32_t i = 0; i < count; i++) {
        BOOL captured = CGDisplayIsCaptured(displays[i]);
        if (CGDisplayIsMain(displays[i])) main = captured; else other |= captured;
    }
    BOOL seen = !main || window.level > CGShieldingWindowLevel();
    return [NSString stringWithFormat:@"SPY main=%s other=%s window=%s",
            main ? "captured" : "free", other ? "captured" : "free", seen ? "seen" : "hidden"];
}

__attribute__((constructor)) static void start(void) {
    static dispatch_source_t timer;
    static NSString *last;
    timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC, 0);
    dispatch_source_set_event_handler(timer, ^{
        for (NSWindow *window in NSApp.windows) {
            if (![window.title isEqual:@"TEST-do-not-play"] || !window.visible) continue;
            if (!last) [NSApp activateIgnoringOtherApps:YES];
            NSString *now = state(window);
            if (![now isEqual:last]) { fprintf(stderr, "%s\n", now.UTF8String); last = now; }
        }
    });
    dispatch_resume(timer);
}
