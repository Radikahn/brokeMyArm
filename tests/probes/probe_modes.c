/* Whether a program is offered a display rate on which 60 frames a second can't be even, such
 * as 100 Hz, for a size that also has a better one. Need for Speed: Hot Pursuit Remastered
 * then chooses 100 by itself. Opens no window and changes nothing. */
#include <windows.h>
#include <stdio.h>

static DEVMODEA modes[1024];
static int count, desktop;

/* A multiple of 60, or the desktop's own rate divided by a whole number. Windows cuts off what
 * comes after the point, so 60 can be 60.00 to 60.99, and 23.98 is 23. */
static BOOL is_even(int rate)
{
    if (rate % 60 == 0 || rate % 60 == 59) return TRUE;
    int parts = (desktop + 1) / rate;
    return parts && parts * (rate + 1) >= desktop;
}

static BOOL is_size(const DEVMODEA *a, const DEVMODEA *b)
{
    return a->dmPelsWidth == b->dmPelsWidth && a->dmPelsHeight == b->dmPelsHeight && a->dmBitsPerPel == b->dmBitsPerPel;
}

int main(void)
{
    DEVMODEA now = {.dmSize = sizeof(now)};
    int failed = 0;

    if (!EnumDisplaySettingsA(NULL, ENUM_CURRENT_SETTINGS, &now)) return printf("no display\n"), 1;
    desktop = now.dmDisplayFrequency;
    modes[0].dmSize = sizeof(modes[0]);
    while (count < 1023 && EnumDisplaySettingsA(NULL, count, &modes[count])) modes[++count].dmSize = sizeof(modes[0]);
    printf("the desktop has %lux%lu at %d Hz and offers this size at", now.dmPelsWidth, now.dmPelsHeight, desktop);
    for (int i = 0; i < count; i++)
        if (is_size(&modes[i], &now)) printf(" %lu", modes[i].dmDisplayFrequency);
    printf(" Hz\n");

    for (int i = 0; i < count; i++) {
        if (is_even(modes[i].dmDisplayFrequency)) continue;
        for (int j = 0; j < count; j++) {
            if (!is_size(&modes[i], &modes[j]) || !is_even(modes[j].dmDisplayFrequency) ||
                modes[j].dmDisplayFlags & DM_INTERLACED) continue;
            printf("wrong: %lux%lu has %lu Hz beside %lu\n", modes[i].dmPelsWidth, modes[i].dmPelsHeight,
                   modes[i].dmDisplayFrequency, modes[j].dmDisplayFrequency);
            failed = 1;
            break;
        }
    }
    printf("%s\n", count && !failed ? "PASS" : "FAIL");
    return !count || failed;
}
