// display_rate HZ COMMAND...: runs a command while the main display is at HZ, the same size as
// now. macOS puts the display back when this program ends, however it ends.
#include <CoreGraphics/CoreGraphics.h>
#include <math.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/wait.h>

extern char **environ;

int main(int argc, char **argv)
{
    if (argc < 3) return 64;
    double wanted = atof(argv[1]);
    CGDirectDisplayID display = CGMainDisplayID();
    CGDisplayModeRef now = CGDisplayCopyDisplayMode(display);
    CFArrayRef modes = CGDisplayCopyAllDisplayModes(display, NULL);
    int found = fabs(CGDisplayModeGetRefreshRate(now) - wanted) < 0.5;
    for (CFIndex i = 0; !found && i < CFArrayGetCount(modes); i++) {
        CGDisplayModeRef mode = (CGDisplayModeRef)CFArrayGetValueAtIndex(modes, i);
        if (CGDisplayModeGetPixelWidth(mode) != CGDisplayModeGetPixelWidth(now) || CGDisplayModeGetPixelHeight(mode) != CGDisplayModeGetPixelHeight(now) ||
            CGDisplayModeGetWidth(mode) != CGDisplayModeGetWidth(now) || fabs(CGDisplayModeGetRefreshRate(mode) - wanted) >= 0.5) continue;
        CGDisplayConfigRef change;
        if (CGBeginDisplayConfiguration(&change)) continue;
        CGConfigureDisplayWithDisplayMode(change, display, mode, NULL);
        // Only for as long as this program runs.
        found = CGCompleteDisplayConfiguration(change, kCGConfigureForAppOnly) == kCGErrorSuccess;
    }
    if (!found) {
        fprintf(stderr, "the display has no %.0f Hz\n", wanted);
        return 1;
    }
    pid_t pid;
    int status;
    if (posix_spawnp(&pid, argv[2], NULL, NULL, argv + 2, environ) || waitpid(pid, &status, 0) < 0) return 1;
    return WIFEXITED(status) ? WEXITSTATUS(status) : 1;
}
