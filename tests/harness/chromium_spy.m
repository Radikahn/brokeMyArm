// Loaded into every Wine process by tests/chromium-test.sh. When $WINESPY_DIR/ask changes,
// it writes this process's windows, their layers, and what was presented with Metal to
// $WINESPY_DIR/spy-PID.txt. "has-page" marks a picture that has the colours of the test page.
// It reads the pictures inside the process, so it needs no permission to record the screen,
// but it can't see what macOS puts together from them.
#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#import <Metal/Metal.h>
#import <IOSurface/IOSurfaceObjC.h>
#import <objc/runtime.h>
#import <sys/stat.h>
static const char *dir;
static FILE *out(void) { static FILE *f; if (!f) { char p[2000]; snprintf(p, sizeof p, "%s/spy-%d.txt", dir, getpid()); f = fopen(p, "a"); setvbuf(f, 0, _IOLBF, 0); } return f; }
// Whether a BGRA picture is mostly the page's blue and has its green square.
static const char *page_in(const uint8_t *b, size_t w, size_t h, size_t row) {
    size_t blue = 0, green = 0;
    for (size_t y = 0; b && y < h; y++)
        for (size_t x = 0; x < w; x++) {
            const uint8_t *p = b + y * row + x * 4;
            if (abs(p[2] - 0x20) < 30 && abs(p[1] - 0x40) < 30 && abs(p[0] - 0xc0) < 30) blue++;
            if (abs(p[2] - 0x20) < 30 && abs(p[1] - 0xc0) < 30 && abs(p[0] - 0x40) < 30) green++;
        }
    return blue > w * h / 4 && green > 1000 ? " has-page" : "";
}
static const char *page_in_image(CGImageRef i) {
    size_t w = CGImageGetWidth(i), h = CGImageGetHeight(i);
    CGColorSpaceRef s = CGColorSpaceCreateDeviceRGB();
    CGContextRef c = CGBitmapContextCreate(NULL, w, h, 8, w * 4, s, kCGImageAlphaNoneSkipFirst | kCGBitmapByteOrder32Little);
    CGContextDrawImage(c, CGRectMake(0, 0, w, h), i);
    const char *found = page_in(CGBitmapContextGetData(c), w, h, w * 4);
    CGContextRelease(c); CGColorSpaceRelease(s);
    return found;
}
static int serial;
static void layers(CALayer *l, int depth, NSString *step) {
    NSMutableString *more = [NSMutableString new]; id c = l.contents;
    if (c) {
        CFTypeID t = CFGetTypeID((__bridge CFTypeRef)c);
        if (t == CGImageGetTypeID()) [more appendFormat:@" image%s", page_in_image((__bridge CGImageRef)c)];
        else if (t == IOSurfaceGetTypeID()) {
            IOSurfaceRef s = (__bridge IOSurfaceRef)c; IOSurfaceLock(s, kIOSurfaceLockReadOnly, 0);
            [more appendFormat:@" iosurface%s", page_in(IOSurfaceGetBaseAddress(s), IOSurfaceGetWidth(s), IOSurfaceGetHeight(s), IOSurfaceGetBytesPerRow(s))];
            IOSurfaceUnlock(s, kIOSurfaceLockReadOnly, 0);
        }
    }
    if ([l isKindOfClass:NSClassFromString(@"CALayerHost")]) [more appendFormat:@" shows context %@", [l valueForKey:@"contextId"]];
    fprintf(out(), "  %*s%s %s%s%s%s\n", depth * 2, "", object_getClassName(l), NSStringFromRect(l.frame).UTF8String, l.hidden ? " hidden" : "", l.mask ? " masked" : "", more.UTF8String);
    for (CALayer *s in l.sublayers) layers(s, depth + 1, step);
}
// What Metal presented last, per layer.
static NSMutableDictionary<NSValue *, id<MTLTexture>> *last; static unsigned long presents;
static id (*real_next)(id, SEL);
static id my_next(CAMetalLayer *l, SEL s) {
    l.framebufferOnly = NO; id<CAMetalDrawable> d = real_next(l, s);
    @synchronized(last) { presents++; if (d) last[[NSValue valueWithNonretainedObject:l]] = d.texture; }
    return d;
}
static void metal(NSString *step) {
    NSArray *all; unsigned long n; @synchronized(last) { all = last.allValues; n = presents; }
    if (all.count) fprintf(out(), "%s: metal, %lu drawables so far\n", step.UTF8String, n);
    for (id<MTLTexture> t in all) {
        NSUInteger row = t.width * 4; id<MTLBuffer> b = [t.device newBufferWithLength:row * t.height options:MTLResourceStorageModeShared];
        id<MTLCommandBuffer> c = [[t.device newCommandQueue] commandBuffer]; id<MTLBlitCommandEncoder> e = [c blitCommandEncoder];
        [e copyFromTexture:t sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(t.width, t.height, 1) toBuffer:b destinationOffset:0 destinationBytesPerRow:row destinationBytesPerImage:row * t.height];
        [e endEncoding]; [c commit]; [c waitUntilCompleted];
        fprintf(out(), "  drawable %lux%lu%s\n", t.width, t.height, page_in(b.contents, t.width, t.height, row));
    }
}
__attribute__((constructor)) static void start(void) {
    dir = getenv("WINESPY_DIR"); if (!dir) return;
    last = [NSMutableDictionary new];
    Method m = class_getInstanceMethod(CAMetalLayer.class, @selector(nextDrawable));
    real_next = (void *)method_setImplementation(m, (IMP)my_next);
    [NSThread detachNewThreadWithBlock:^{
        time_t done = 0; char p[2000]; snprintf(p, sizeof p, "%s/ask", dir);
        for (;; usleep(200000)) @autoreleasepool {
            struct stat st; if (stat(p, &st) || st.st_mtime == done) continue; done = st.st_mtime;
            NSString *step = [[NSString stringWithContentsOfFile:@(p) encoding:NSUTF8StringEncoding error:nil] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            if (!step.length) continue;
            metal(step);
            if (NSApp) dispatch_async(dispatch_get_main_queue(), ^{
                for (NSWindow *w in NSApp.windows) {
                    if (!w.contentView.layer) continue;
                    fprintf(out(), "%s: window \"%s\" %s%s%s\n", step.UTF8String, w.title.UTF8String, NSStringFromRect(w.frame).UTF8String, w.visible ? " visible" : "", w.keyWindow ? " key" : "");
                    if (w.visible) layers(w.contentView.layer, 0, step);
                }
            });
        }
    }];
}
