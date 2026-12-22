// Loaded into Wine by flash-test.sh. Says each time Wine takes away a view or layer
// with a picture, however short, which looks like a flash:
//
//   SPY hide <class>    it was hidden, or taken out of its window
//   SPY shown <class>   ten times a second, for each one that is visible
//
// It watches the calls and not the screen, so it also works with the display off.
#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

static BOOL ours(NSWindow *window) { return [window.title isEqual:@"TEST-do-not-play"]; }

// What draws the picture: a Metal layer, OpenGL, or a layer of another process.
static NSString *picture_in(NSView *view) {
    if ([view isKindOfClass:NSClassFromString(@"WineMetalView")]) return @"WineMetalView";
    for (CALayer *layer in view.layer.sublayers)
        if ([layer isKindOfClass:NSClassFromString(@"CALayerHost")] && !layer.hidden) return @"CALayerHost";
    if ([view isKindOfClass:NSClassFromString(@"WineContentView")] && [[view valueForKey:@"glContexts"] count]) return @"OpenGL";
    for (NSView *sub in view.subviews) {
        NSString *found = sub.hidden ? nil : picture_in(sub);
        if (found) return found;
    }
    return nil;
}

static void gone(NSView *view) {
    if (!ours(view.window) || view.hiddenOrHasHiddenAncestor) return;
    NSString *picture = picture_in(view);
    if (picture) fprintf(stderr, "SPY hide %s\n", picture.UTF8String);
}

@interface NSView (BMAFlashSpy)
@end
@implementation NSView (BMAFlashSpy)
- (void)bma_setHidden:(BOOL)hidden {
    if (hidden) gone(self);
    [self bma_setHidden:hidden];
}
- (void)bma_removeFromSuperview {
    gone(self);
    [self bma_removeFromSuperview];
}
@end

static void swap(SEL a, SEL b) {
    method_exchangeImplementations(class_getInstanceMethod(NSView.class, a), class_getInstanceMethod(NSView.class, b));
}

__attribute__((constructor)) static void start(void) {
    static dispatch_source_t timer;
    swap(@selector(setHidden:), @selector(bma_setHidden:));
    swap(@selector(removeFromSuperview), @selector(bma_removeFromSuperview));
    timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC, 0);
    dispatch_source_set_event_handler(timer, ^{
        if (!NSApp) return;
        for (NSWindow *window in NSApp.windows) {
            NSString *picture = ours(window) ? picture_in(window.contentView) : nil;
            if (picture) fprintf(stderr, "SPY shown %s\n", picture.UTF8String);
        }
    });
    dispatch_resume(timer);
}
