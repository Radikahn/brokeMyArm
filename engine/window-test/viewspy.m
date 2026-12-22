// Loaded into Wine by run.sh. Watches for the windows window.c opens and checks
// what macOS really shows: a process may read its own windows without the screen
// recording permission.
#import <Cocoa/Cocoa.h>
#import <dlfcn.h>

typedef CGImageRef (*capture_fn)(CGRect, CGWindowListOption, CGWindowID, CGWindowImageOption);
static NSMutableDictionary<NSNumber *, NSString *> *seen;
static NSMutableDictionary<NSNumber *, NSDate *> *since;

static void dump(NSView *view, int depth) {
    fprintf(stderr, "      %*s%s %s%s\n", depth * 2, "", view.className.UTF8String,
            NSStringFromRect(view.frame).UTF8String, view.hidden ? " hidden" : "");
    for (NSView *sub in view.subviews) dump(sub, depth + 1);
}

static void check(NSWindow *window) {
    char step[64];
    unsigned want;
    double x, y, w, h;
    if (sscanf(window.title.UTF8String, "BMA %63s %x %lf %lf %lf %lf", step, &want, &x, &y, &w, &h) != 6) return;

    capture_fn capture = (capture_fn)dlsym(RTLD_DEFAULT, "CGWindowListCreateImage");
    CGImageRef image = capture ? capture(CGRectNull, kCGWindowListOptionIncludingWindow, (CGWindowID)window.windowNumber,
                                         kCGWindowImageBoundsIgnoreFraming | kCGWindowImageNominalResolution) : NULL;
    if (!image) {
        fprintf(stderr, "SPY FAIL  %s: macOS gave no picture of the window\n", step);
        dump(window.contentView, 0);
        return;
    }
    size_t width = CGImageGetWidth(image), height = CGImageGetHeight(image);
    uint32_t *pixels = calloc(width * height, 4);
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(pixels, width, height, 8, width * 4, space,
                                             kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGContextDrawImage(ctx, CGRectMake(0, 0, width, height), image);

    // The client area is the bottom of the window. Sample just inside the corners
    // and in the middle of the picture, and to its left when it doesn't fill the window.
    double content_height = window.contentView.frame.size.height;
    double top = height - content_height;
    double points[5][2] = {{x + 12, y + 12}, {x + w - 12, y + 12}, {x + w / 2, y + h / 2}, {x + 12, y + h - 12}, {x + w - 12, y + h - 12}};
    int bad = 0;
    char got[128] = "";
    for (int i = 0; i < 5; i++) {
        size_t px = points[i][0], py = top + points[i][1];
        uint32_t p = px < width && py < height ? pixels[py * width + px] & 0xffffff : 0xdead00;
        sprintf(got + strlen(got), " %06x", p);
        // Colour matching to the display changes the values a little.
        for (int shift = 0; shift < 24; shift += 8)
            if (abs((int)(p >> shift & 255) - (int)(want >> shift & 255)) > 90) { bad++; break; }
    }
    if (x > 12) {
        uint32_t p = pixels[(size_t)(top + y + h / 2) * width + (size_t)(x - 8)] & 0xffffff;
        sprintf(got + strlen(got), " outside %06x", p);
        if (p == want) bad++;
    }
    fprintf(stderr, "SPY %s  %s: want %06x, got%s\n", bad ? "FAIL" : "PASS", step, want, got);
    if (bad || getenv("SPY_VERBOSE")) dump(window.contentView, 0);
    CGContextRelease(ctx);
    CGColorSpaceRelease(space);
    CGImageRelease(image);
    free(pixels);
}

__attribute__((constructor)) static void start(void) {
    static dispatch_source_t timer;
    seen = [NSMutableDictionary new];
    since = [NSMutableDictionary new];
    timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC, 0);
    dispatch_source_set_event_handler(timer, ^{
        if (!NSApp) return;
        for (NSWindow *window in NSApp.windows) {
            NSNumber *key = @(window.windowNumber);
            if (![window.title hasPrefix:@"BMA "]) continue;
            if (![seen[key] isEqual:window.title]) {
                seen[key] = window.title;
                since[key] = NSDate.date;
            } else if (since[key] && -since[key].timeIntervalSinceNow > 1) {
                // Settled for a second, and the program holds each step for two.
                since[key] = nil;
                check(window);
            }
        }
    });
    dispatch_resume(timer);
}
