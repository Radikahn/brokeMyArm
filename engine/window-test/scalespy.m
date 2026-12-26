// Loaded into Wine by scale-test.sh. Plays the person at the Mac: it resizes the
// game's window, sends it to full screen and moves a pretend pointer over it, and
// writes down where macOS has put every view. Nothing here touches the real
// pointer or needs the display to be on.
//
// SPY_SCRIPT holds the steps, separated by semicolons:
//   wait SECONDS          let the game and AppKit settle
//   dump LABEL            write the window, its views and its layers to SPY_LOG
//   resize WIDTH HEIGHT   give the window's content this size, in points
//   place X Y             move the window's top left corner there
//   fullscreen            what the green button does
//   zoom                  what a double click on the title bar does
//   front                 what macOS tells a window that comes to the front
//   leave                 what macOS tells the app when another one comes to the front
//   back                  what macOS tells it when the person is back in the game
//   minimize, restore
//   click FX FY           a left click at this fraction of the window's content
//   rightclick FX FY      a right click there
//   drag FX FY FX2 FY2    press at the first place, move to the second, let go
//   wheel FX FY           one notch of the wheel there
//   point FX FY           the pretend pointer is there now, and nobody is told
//   keydown CODE, keyup CODE   a key, by its number on the Mac
//   shot NAME             save what macOS shows of the window as SPY_SHOTS/NAME.png
// A plain move can't be tested: the driver asks macOS which window is under
// it, and the test's window may be behind others.
// The window is the one whose title starts with SPY_TITLE.
#import <Cocoa/Cocoa.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <OpenGL/OpenGL.h>

static FILE *out;
static NSArray<NSString *> *steps;
static NSUInteger next_step;
static NSString *title_prefix;

// ---- a pointer of our own -----------------------------------------------------
// The driver asks macOS where the pointer is and moves it with these calls. With
// them answered here, the test has a pointer that nobody sees and that doesn't
// move the real one.

static CGPoint pretend = {-1, -1};
static BOOL have_pretend;

static void say(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
static void say(NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *text = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    fprintf(out, "%s\n", text.UTF8String);
    fflush(out);
}

static CGError spy_warp(CGPoint point) {
    pretend = point;
    have_pretend = YES;
    if (out) say(@"WARP %.2f %.2f", point.x, point.y);
    return kCGErrorSuccess;
}

static CGPoint spy_location(CGEventRef event) {
    if (have_pretend && event && CGEventGetType(event) == kCGEventNull) return pretend;
    return CGEventGetLocation(event);
}

static CGError spy_associate(boolean_t connected) {
    return kCGErrorSuccess;
}

// macOS doesn't give a test's app the front. After "leave" and "back", it believes what they say.
static int pretend_active = -1;

@interface NSApplication (Spy)
@end
@implementation NSApplication (Spy)
- (BOOL)spy_isActive {
    return pretend_active < 0 ? [self spy_isActive] : pretend_active;
}
@end

// An event made from a CGEvent belongs to no window. This gives it one.
static const char window_key;

@interface NSEvent (Spy)
@end
@implementation NSEvent (Spy)
- (NSWindow *)spy_window {
    return objc_getAssociatedObject(self, &window_key) ?: [self spy_window];
}
+ (NSPoint)spy_mouseLocation {
    if (!have_pretend) return [self spy_mouseLocation];
    return NSMakePoint(pretend.x, NSScreen.screens.firstObject.frame.size.height - pretend.y);
}
@end

#define INTERPOSE(new, old) \
    __attribute__((used, section("__DATA,__interpose"))) static struct { const void *n, *o; } \
    interpose_##old = {(const void *)(unsigned long)&new, (const void *)(unsigned long)&old}
INTERPOSE(spy_warp, CGWarpMouseCursorPosition);
INTERPOSE(spy_location, CGEventGetLocation);
INTERPOSE(spy_associate, CGAssociateMouseAndMouseCursorPosition);

static CGFloat primary_height(void) {
    return NSScreen.screens.firstObject.frame.size.height;
}

// Top-left based, like the positions in mouse events.
static CGRect flipped(NSRect rect) {
    rect.origin.y = primary_height() - NSMaxY(rect);
    return NSRectToCGRect(rect);
}

static NSString *text(CGRect r) {
    return [NSString stringWithFormat:@"%.2f %.2f %.2f %.2f", r.origin.x, r.origin.y, r.size.width, r.size.height];
}

static NSWindow *game_window(void) {
    for (NSWindow *window in NSApp.windows)
        if ([window.title hasPrefix:title_prefix] && [window.className isEqual:@"WineWindow"]) return window;
    return nil;
}

// ---- dump -----------------------------------------------------------------------

static void dump_layer(CALayer *layer, CALayer *root, int depth) {
    NSMutableString *line = [NSMutableString stringWithFormat:@"LAYER %*s%@ in-window %@ bounds %@ scale %.2f",
        depth * 2, "", layer.className, text([layer convertRect:layer.bounds toLayer:root]), text(layer.bounds), layer.contentsScale];
    if (layer.hidden) [line appendString:@" hidden"];
    if (!CATransform3DIsIdentity(layer.transform)) [line appendFormat:@" transform %.4f %.4f", layer.transform.m11, layer.transform.m22];
    if (!CATransform3DIsIdentity(layer.sublayerTransform)) [line appendFormat:@" sublayer-transform %.4f %.4f", layer.sublayerTransform.m11, layer.sublayerTransform.m22];
    if ([layer isKindOfClass:CAMetalLayer.class]) {
        CGSize size = ((CAMetalLayer *)layer).drawableSize;
        [line appendFormat:@" drawable %.0f %.0f", size.width, size.height];
    }
    id contents = layer.contents;
    if (contents) {
        [line appendFormat:@" contents %@", [contents className]];
        if ([contents isKindOfClass:IOSurface.class])
            [line appendFormat:@" %ld %ld", (long)[(IOSurface *)contents width], (long)[(IOSurface *)contents height]];
    }
    [line appendFormat:@" filter %@", layer.magnificationFilter];
    if (layer.backgroundColor) [line appendString:@" background"];
    say(@"%@", line);
    for (CALayer *sub in layer.sublayers) dump_layer(sub, root, depth + 1);
}

static void dump_view(NSView *view, int depth) {
    CGRect on_screen = flipped([view.window convertRectToScreen:[view convertRect:view.bounds toView:nil]]);
    say(@"VIEW %*s%@ on-screen %@ frame %@ bounds %@%@%@", depth * 2, "", view.className, text(on_screen),
        text(view.frame), text(view.bounds), view.hidden ? @" hidden" : @"", view.layer ? @"" : @" no-layer");
    // OpenGL draws into a surface of a fixed size, which macOS stretches over the view.
    @try {
        for (NSOpenGLContext *context in [view valueForKey:@"glContexts"]) {
            GLint size[2] = {0, 0}, fixed = 0;
            CGLGetParameter(context.CGLContextObj, kCGLCPSurfaceBackingSize, size);
            CGLIsEnabled(context.CGLContextObj, kCGLCESurfaceBackingSize, &fixed);
            say(@"OPENGL %*ssurface %d %d fixed %d on-screen %@", depth * 2, "", size[0], size[1], fixed, text(on_screen));
        }
    } @catch (NSException *e) {
    }
    for (NSView *sub in view.subviews) dump_view(sub, depth + 1);
}

static void dump(NSString *label) {
    NSWindow *window = game_window();
    say(@"DUMP %@ pid %d", label, getpid());
    for (NSScreen *screen in NSScreen.screens)
        say(@"SCREEN %@ visible %@ scale %.1f", text(flipped(screen.frame)), text(flipped(screen.visibleFrame)), screen.backingScaleFactor);
    for (NSWindow *w in NSApp.windows) {
        if (![w.className isEqual:@"WineWindow"]) continue;
        say(@"WINDOW %@ title \"%@\" frame %@ content %@ style %lx level %ld visible %d key %d mini %d fullscreen %d behavior %lx min %.0f %.0f max %.0f %.0f",
            w == window ? @"game" : @"other", w.title, text(flipped(w.frame)), text(flipped([w contentRectForFrameRect:w.frame])),
            (unsigned long)w.styleMask, (long)w.level, w.visible, w.keyWindow, w.miniaturized,
            (w.styleMask & NSWindowStyleMaskFullScreen) != 0, (unsigned long)w.collectionBehavior,
            w.contentMinSize.width, w.contentMinSize.height, w.contentMaxSize.width, w.contentMaxSize.height);
    }
    if (!window) { say(@"END %@ no game window", label); return; }
    NSView *top = window.contentView;
    dump_view(top, 0);
    if (top.layer) dump_layer(top.layer, top.layer, 0);
    @try {
        id controller = [NSClassFromString(@"WineApplicationController") performSelector:@selector(sharedController)];
        id handler = [controller valueForKey:@"clipCursorHandler"];
        if (handler && [[handler valueForKey:@"clippingCursor"] boolValue])
            say(@"HOLD %@ by %@", text([[handler valueForKey:@"cursorClipRect"] rectValue]), [handler className]);
        else
            say(@"HOLD none");
    } @catch (NSException *e) {
        say(@"HOLD unknown %@", e.reason);
    }
    @try {
        id controller = [NSClassFromString(@"WineApplicationController") performSelector:@selector(sharedController)];
        NSCursor *cursor = [controller valueForKey:@"cursor"];
        say(@"CURSOR %.2f %.2f hot %.2f %.2f", cursor.image.size.width, cursor.image.size.height, cursor.hotSpot.x, cursor.hotSpot.y);
    } @catch (NSException *e) {
        say(@"CURSOR unknown %@", e.reason);
    }
    say(@"END %@", label);
}

// ---- acting like a person -------------------------------------------------------

static NSPoint content_point(NSWindow *window, double fx, double fy) {
    // In the window's own coordinates, with the fraction measured from the top left.
    NSRect content = [window contentRectForFrameRect:window.frame];
    return NSMakePoint(fx * content.size.width, (1 - fy) * content.size.height);
}


// Saves what macOS has composed for the window. With the display off there may
// be nothing; then this says so.
static void shot(NSWindow *window, NSString *name) {
    typedef CGImageRef (*capture_fn)(CGRect, CGWindowListOption, CGWindowID, CGWindowImageOption);
    capture_fn capture = (capture_fn)dlsym(RTLD_DEFAULT, "CGWindowListCreateImage");
    CGImageRef image = capture ? capture(CGRectNull, kCGWindowListOptionIncludingWindow, (CGWindowID)window.windowNumber,
                                         kCGWindowImageBoundsIgnoreFraming | kCGWindowImageNominalResolution) : NULL;
    if (!image) { say(@"SHOT %@ none", name); return; }
    size_t width = CGImageGetWidth(image), height = CGImageGetHeight(image);
    uint32_t *pixels = calloc(width * height, 4);
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(pixels, width, height, 8, width * 4, space,
                                             kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGContextDrawImage(ctx, CGRectMake(0, 0, width, height), image);
    // Look where the content view is, which in a scaled window is not all of the
    // window: orange block, green block, the middle, and just inside two edges.
    NSRect view = [window.contentView convertRect:window.contentView.bounds toView:nil];
    double per_point = width / window.frame.size.width;
    static const double at[][2] = {{0.25, 0.25}, {0.75, 0.75}, {0.5, 0.5}, {0.02, 0.5}, {0.5, 0.02}};
    NSMutableString *line = [NSMutableString stringWithFormat:@"SHOT %@ size %zu %zu view %.0f %.0f colours", name, width, height,
                             view.size.width, view.size.height];
    for (int i = 0; i < 5; i++) {
        size_t x = (view.origin.x + at[i][0] * view.size.width) * per_point;
        size_t y = (window.frame.size.height - NSMaxY(view) + at[i][1] * view.size.height) * per_point;
        [line appendFormat:@" %06x", x < width && y < height ? pixels[y * width + x] & 0xffffff : 0xdead00];
    }
    say(@"%@", line);
    const char *dir = getenv("SPY_SHOTS");
    if (dir) {
        NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithCGImage:image];
        [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}]
            writeToFile:[NSString stringWithFormat:@"%s/%@.png", dir, name] atomically:YES];
    }
    CGContextRelease(ctx);
    CGColorSpaceRelease(space);
    CGImageRelease(image);
    free(pixels);
}

static void send_mouse(NSWindow *window, NSEventType type, double fx, double fy) {
    NSPoint point = content_point(window, fx, fy);
    NSRect on_screen = [window convertRectToScreen:NSMakeRect(point.x, point.y, 0, 0)];
    pretend = CGPointMake(on_screen.origin.x, primary_height() - on_screen.origin.y);
    have_pretend = YES;
    NSEvent *event;
    if (type == NSEventTypeScrollWheel) {
        CGEventRef wheel = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitLine, 1, 1);
        CGEventSetLocation(wheel, pretend);
        CGEventSetIntegerValueField(wheel, kCGMouseEventWindowUnderMousePointer, window.windowNumber);
        CGEventSetIntegerValueField(wheel, kCGMouseEventWindowUnderMousePointerThatCanHandleThisEvent, window.windowNumber);
        event = [NSEvent eventWithCGEvent:wheel];
        objc_setAssociatedObject(event, &window_key, window, OBJC_ASSOCIATION_RETAIN);
        CFRelease(wheel);
    } else if (type == NSEventTypeRightMouseDown || type == NSEventTypeRightMouseUp) {
        // AppKit's own way to make a mouse event always says the left button.
        CGEventRef right = CGEventCreateMouseEvent(NULL, type == NSEventTypeRightMouseDown ? kCGEventRightMouseDown : kCGEventRightMouseUp,
                                                   pretend, kCGMouseButtonRight);
        event = [NSEvent eventWithCGEvent:right];
        objc_setAssociatedObject(event, &window_key, window, OBJC_ASSOCIATION_RETAIN);
        CFRelease(right);
    } else {
        event = [NSEvent mouseEventWithType:type location:point modifierFlags:0
                                  timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:window.windowNumber
                                    context:nil eventNumber:0 clickCount:type == NSEventTypeMouseMoved ? 0 : 1 pressure:0];
    }
    CGPoint carried = CGEventGetLocation(event.CGEvent);
    say(@"SEND %ld at %.2f %.2f carried %.2f %.2f delta %.0f %.0f window %@", (long)type, pretend.x, pretend.y, carried.x, carried.y,
        type == NSEventTypeScrollWheel ? 0 : event.deltaX, type == NSEventTypeScrollWheel ? 0 : event.deltaY,
        event.window == window ? @"game" : event.window ? @"other" : @"none");
    [NSApp sendEvent:event];
}

static void run_step(void);

static void after(double seconds) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ run_step(); });
}

static void run_step(void) {
    if (next_step >= steps.count) { say(@"SCRIPT-DONE"); return; }
    NSString *step = [steps[next_step++] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSArray<NSString *> *words = [step componentsSeparatedByString:@" "];
    NSString *verb = words.firstObject;
    double a = words.count > 1 ? words[1].doubleValue : 0, b = words.count > 2 ? words[2].doubleValue : 0;
    NSWindow *window = game_window();
    double pause = 0.3;

    if (!verb.length) { run_step(); return; }
    say(@"STEP %@", step);
    if ([verb isEqual:@"wait"]) pause = a;
    else if ([verb isEqual:@"dump"]) dump(words.count > 1 ? words[1] : @"");
    else if (!window) say(@"SKIPPED no game window");
    else if ([verb isEqual:@"resize"]) {
        // Ask the window's delegate first, as AppKit does while a person drags an edge.
        NSRect content = [window contentRectForFrameRect:window.frame];
        NSRect frame = [window frameRectForContentRect:NSMakeRect(content.origin.x, NSMaxY(content) - b, a, b)];
        id<NSWindowDelegate> delegate = window.delegate;
        if ([delegate respondsToSelector:@selector(windowWillResize:toSize:)])
            frame.size = [delegate windowWillResize:window toSize:frame.size];
        frame.origin.y = NSMaxY(window.frame) - frame.size.height;
        say(@"RESIZE asked %.0f %.0f allowed %@ resizable %d", a, b, text(flipped(frame)), (window.styleMask & NSWindowStyleMaskResizable) != 0);
        [window setFrame:frame display:YES];
    } else if ([verb isEqual:@"place"]) {
        [window setFrameTopLeftPoint:NSMakePoint(a, primary_height() - b)];
    } else if ([verb isEqual:@"fullscreen"]) {
        [window toggleFullScreen:nil];
        pause = 2.5;
    } else if ([verb isEqual:@"front"]) {
        // macOS doesn't give a test's app the front, so say what it says to a
        // window that comes to the front.
        [(id<NSWindowDelegate>)window.delegate windowDidBecomeKey:
            [NSNotification notificationWithName:NSWindowDidBecomeKeyNotification object:window]];
        pause = 1.5;
    } else if ([verb isEqual:@"leave"] || [verb isEqual:@"back"]) {
        id<NSApplicationDelegate> app = NSApp.delegate;
        id<NSWindowDelegate> game = window.delegate;
        pretend_active = [verb isEqual:@"back"];
        if (pretend_active) {
            [app applicationDidBecomeActive:[NSNotification notificationWithName:NSApplicationDidBecomeActiveNotification object:NSApp]];
            [game windowDidBecomeKey:[NSNotification notificationWithName:NSWindowDidBecomeKeyNotification object:window]];
        } else {
            [game windowDidResignKey:[NSNotification notificationWithName:NSWindowDidResignKeyNotification object:window]];
            [app applicationDidResignActive:[NSNotification notificationWithName:NSApplicationDidResignActiveNotification object:NSApp]];
        }
        pause = 1;
    } else if ([verb isEqual:@"point"]) {
        NSPoint point = content_point(window, a, b);
        NSRect on_screen = [window convertRectToScreen:NSMakeRect(point.x, point.y, 0, 0)];
        pretend = CGPointMake(on_screen.origin.x, primary_height() - on_screen.origin.y);
        have_pretend = YES;
    } else if ([verb isEqual:@"keydown"] || [verb isEqual:@"keyup"]) {
        CGEventRef key = CGEventCreateKeyboardEvent(NULL, (CGKeyCode)a, [verb isEqual:@"keydown"]);
        CGEventSetFlags(key, 0);
        // Not through NSApp, which gives keys to the window that is in front on the Mac.
        [(id)window performSelector:@selector(postKeyEvent:) withObject:[NSEvent eventWithCGEvent:key]];
        CFRelease(key);
    } else if ([verb isEqual:@"zoom"]) {
        [window performZoom:nil];
        pause = 1;
    } else if ([verb isEqual:@"minimize"]) {
        [window miniaturize:nil];
        pause = 1.5;
    } else if ([verb isEqual:@"restore"]) {
        [window deminiaturize:nil];
        pause = 1.5;
    } else if ([verb isEqual:@"click"]) {
        send_mouse(window, NSEventTypeLeftMouseDown, a, b);
        send_mouse(window, NSEventTypeLeftMouseUp, a, b);
    } else if ([verb isEqual:@"rightclick"]) {
        send_mouse(window, NSEventTypeRightMouseDown, a, b);
        send_mouse(window, NSEventTypeRightMouseUp, a, b);
    } else if ([verb isEqual:@"drag"]) {
        double c = words.count > 3 ? words[3].doubleValue : 0, d = words.count > 4 ? words[4].doubleValue : 0;
        send_mouse(window, NSEventTypeLeftMouseDown, a, b);
        send_mouse(window, NSEventTypeLeftMouseDragged, c, d);
        send_mouse(window, NSEventTypeLeftMouseUp, c, d);
    } else if ([verb isEqual:@"wheel"]) {
        send_mouse(window, NSEventTypeScrollWheel, a, b);
    } else if ([verb isEqual:@"shot"]) {
        shot(window, words.count > 1 ? words[1] : @"shot");
    } else say(@"UNKNOWN %@", verb);
    after(pause);
}

__attribute__((constructor)) static void start(void) {
    const char *script = getenv("SPY_SCRIPT"), *log = getenv("SPY_LOG");
    if (!script || !log) return;
    title_prefix = @(getenv("SPY_TITLE") ?: "TEST-do-not-play");
    method_exchangeImplementations(class_getInstanceMethod(NSEvent.class, @selector(window)),
                                   class_getInstanceMethod(NSEvent.class, @selector(spy_window)));
    method_exchangeImplementations(class_getClassMethod(NSEvent.class, @selector(mouseLocation)),
                                   class_getClassMethod(NSEvent.class, @selector(spy_mouseLocation)));
    method_exchangeImplementations(class_getInstanceMethod(NSApplication.class, @selector(isActive)),
                                   class_getInstanceMethod(NSApplication.class, @selector(spy_isActive)));
    steps = [@(script) componentsSeparatedByString:@";"];
    [NSNotificationCenter.defaultCenter addObserverForName:NSWindowWillEnterFullScreenNotification object:nil queue:nil
                                                usingBlock:^(NSNotification *note) { if (out) say(@"ENTERING-FULLSCREEN"); }];

    // Wait for the game's window, in whichever Wine process makes it.
    static dispatch_source_t timer;
    timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, 200 * NSEC_PER_MSEC, 0);
    dispatch_source_set_event_handler(timer, ^{
        if (!NSApp || !game_window()) return;
        dispatch_source_cancel(timer);
        out = fopen(log, "a");
        if (!out) return;
        say(@"FOUND pid %d", getpid());
        run_step();
    });
    dispatch_resume(timer);
}
