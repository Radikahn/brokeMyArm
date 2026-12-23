// to_front [PID]: brings a program to the front, for tests that need a game there, and prints
// the ID and the name of the one that was in front before. macOS lets a program in the background ask for this only
// through a function that it doesn't document, so nothing but tests may use it.
#import <Cocoa/Cocoa.h>
#include <dlfcn.h>

int main(int argc, char **argv)
{
    @autoreleasepool {
        NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
        printf("%d %s\n", front.processIdentifier, front.localizedName.UTF8String ?: "");
        if (argc < 2) return 0;
        ProcessSerialNumber program;
        void *skylight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW);
        int (*set_front)(ProcessSerialNumber *, uint32_t, uint32_t) = skylight ? dlsym(skylight, "_SLPSSetFrontProcessWithOptions") : NULL;
        if (!set_front || GetProcessForPID(atoi(argv[1]), &program)) return 1;
        return set_front(&program, 0, 0x200) != 0;
    }
}
