// Loaded into Wine by run.sh and remote-test.sh. Watches for the windows that
// window.c and remote.c open and checks what macOS really shows: a process may
// read its own windows without the screen recording permission. What other
// processes draw into them is missing in that picture.
//
// SPY_PICTURES=0   don't look at the picture, for when the display is off
// SPY_OTHERS=FILE  look at what other processes draw, too. That needs the screen
//                  recording permission. The picture goes into FILE for a moment
// SPY_SCALE=0.5    Mac points per Windows pixel, for Wine's Retina mode
// SPY_SETTLE_MS    how long a title has to stay before its check, 1000 by default
#import <Cocoa/Cocoa.h>
#import <ImageIO/ImageIO.h>
#import <QuartzCore/QuartzCore.h>
#import <dlfcn.h>
#import <spawn.h>
#import <sys/wait.h>

typedef CGImageRef (*capture_fn)(CGRect, CGWindowListOption, CGWindowID, CGWindowImageOption);
static NSMutableDictionary<NSNumber *, NSString *> *seen;
static NSMutableDictionary<NSNumber *, NSDate *> *since;

static void dump(NSView *view, int depth) {
    fprintf(stderr, "      %*s%s %s%s\n", depth * 2, "", view.className.UTF8String,
            NSStringFromRect(view.frame).UTF8String, view.hidden ? " hidden" : "");
    for (NSView *sub in view.subviews) dump(sub, depth + 1);
}

static double number_from(const char *name, double otherwise) {
    const char *value = getenv(name);
    return value ? atof(value) : otherwise;
}

// What other processes draw arrives as CALayerHost layers in views of the window.
// Their pictures can't be read from here, but where they are and whether they are
// hidden can, also while the display is off.
static void find_hosts(NSView *view, NSView *content, NSMutableArray<NSValue *> *visible, NSMutableString *all) {
    for (CALayer *layer in view.layer.sublayers) {
        if (![layer isKindOfClass:NSClassFromString(@"CALayerHost")]) continue;
        BOOL hidden = layer.hidden || view.hiddenOrHasHiddenAncestor;
        BOOL fills = CGRectEqualToRect(layer.frame, view.layer.bounds);
        NSRect rect = [view convertRect:view.bounds toView:content];
        [all appendFormat:@" [%g %g %g %g%s%s%s]", rect.origin.x, rect.origin.y, rect.size.width, rect.size.height,
                          hidden ? " hidden" : "", fills ? "" : " not filling its view", view.layer.masksToBounds ? "" : " not clipped"];
        if (!hidden && fills && view.layer.masksToBounds) [visible addObject:[NSValue valueWithRect:rect]];
    }
    for (NSView *sub in view.subviews) find_hosts(sub, content, visible, all);
}

// What the process itself draws is in WineMetalViews.
static void find_metal(NSView *view, NSView *content, NSMutableArray<NSValue *> *visible, NSMutableString *all) {
    if ([view.className isEqual:@"WineMetalView"]) {
        BOOL hidden = view.hiddenOrHasHiddenAncestor;
        NSRect rect = [view convertRect:view.bounds toView:content];
        [all appendFormat:@" [%g %g %g %g%s]", rect.origin.x, rect.origin.y, rect.size.width, rect.size.height, hidden ? " hidden" : ""];
        if (!hidden) [visible addObject:[NSValue valueWithRect:rect]];
    }
    for (NSView *sub in view.subviews) find_metal(sub, content, visible, all);
}

// kind R: exactly one visible layer of another process covers the area, and no other
// reaches into it. kind N: none does. L and M: the same for the process's own.
static void check_hosts(NSWindow *window, const char *step, char kind, NSRect want) {
    NSMutableArray<NSValue *> *visible = [NSMutableArray new];
    NSMutableString *all = [NSMutableString new];
    int exact = 0, touching = 0;

    BOOL one = kind == 'R' || kind == 'L';
    (kind == 'L' || kind == 'M' ? find_metal : find_hosts)(window.contentView, window.contentView, visible, all);
    for (NSValue *value in visible) {
        NSRect rect = value.rectValue;
        if (NSIsEmptyRect(NSIntersectionRect(rect, want))) continue;
        touching++;
        if (fabs(rect.origin.x - want.origin.x) <= 1 && fabs(rect.origin.y - want.origin.y) <= 1 &&
            fabs(rect.size.width - want.size.width) <= 1 && fabs(rect.size.height - want.size.height) <= 1) exact++;
    }
    BOOL ok = one ? exact == 1 && touching == 1 : touching == 0;
    fprintf(stderr, "SPY %s  %s layers: want %s at %g %g %g %g, got%s\n", ok ? "PASS" : "FAIL", step,
            one ? "one" : "none", want.origin.x, want.origin.y, want.size.width, want.size.height,
            all.length ? all.UTF8String : " none");
    if (!ok || getenv("SPY_VERBOSE")) dump(window.contentView, 0);
}

static CGImageRef picture(NSWindow *window) CF_RETURNS_RETAINED {
    const char *file = getenv("SPY_OTHERS");
    if (!file) {
        capture_fn capture = (capture_fn)dlsym(RTLD_DEFAULT, "CGWindowListCreateImage");
        return capture ? capture(CGRectNull, kCGWindowListOptionIncludingWindow, (CGWindowID)window.windowNumber,
                                 kCGWindowImageBoundsIgnoreFraming | kCGWindowImageNominalResolution) : NULL;
    }
    char number[32];
    snprintf(number, sizeof number, "-l%ld", (long)window.windowNumber);
    char *arguments[] = {"screencapture", "-x", "-o", number, (char *)file, NULL}, *none[] = {NULL};
    pid_t pid;
    unlink(file);
    if (posix_spawn(&pid, "/usr/sbin/screencapture", NULL, NULL, arguments, none)) return NULL;
    waitpid(pid, NULL, 0);
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:@(file)], NULL);
    CGImageRef image = source ? CGImageSourceCreateImageAtIndex(source, 0, NULL) : NULL;
    if (source) CFRelease(source);
    return image;
}

static void check(NSWindow *window) {
    char step[64], kind = 0;
    unsigned want;
    double x, y, w, h, scale = number_from("SPY_SCALE", 1);
    if (sscanf(window.title.UTF8String, "BMA %63s %x %lf %lf %lf %lf %c", step, &want, &x, &y, &w, &h, &kind) < 6) return;
    x *= scale, y *= scale, w *= scale, h *= scale;

    if (kind && strchr("RNLM", kind)) check_hosts(window, step, kind, NSMakeRect(x, y, w, h));
    if (!number_from("SPY_PICTURES", 1)) return;

    CGImageRef image = picture(window);
    if (!image) {
        fprintf(stderr, "SPY FAIL  %s: macOS gave no picture of the window\n", step);
        dump(window.contentView, 0);
        return;
    }
    // In points, also on a Retina display.
    size_t width = window.frame.size.width, height = window.frame.size.height;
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
    // Not when the colour is the window's own: then it is all around, too.
    if (x > 12 && kind != 'N' && kind != 'M' && kind != '?') {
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
            } else if (since[key] && -since[key].timeIntervalSinceNow > number_from("SPY_SETTLE_MS", 1000) / 1000) {
                // Settled for a second, and the program holds each step for two.
                since[key] = nil;
                check(window);
            }
        }
    });
    dispatch_resume(timer);
}
