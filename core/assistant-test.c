/* Pretend games for assistant-test.sh. They have no window. Each is this program with
 * one thing that can go wrong. */
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef ONLINE
#include <winhttp.h>
#endif
#ifdef AUDIO
__declspec(dllimport) int moon_audio(void);
#endif

int main(int argc, char **argv)
{
    int seconds = 60, i;
    setvbuf(stdout, NULL, _IONBF, 0);
#ifdef AUDIO
    moon_audio();
#endif
#ifdef ONLINE
    WinHttpCloseHandle(WinHttpOpen(L"courier", WINHTTP_ACCESS_TYPE_NO_PROXY, NULL, NULL, 0));
#endif
#ifdef NEW_WINE
    /* Stands in for a game that an old Wine can't run. */
    const char *(CDECL *version)(void) = (void *)GetProcAddress(GetModuleHandleA("ntdll"), "wine_get_version");
    if (version && atoi(version()) < 11) *(volatile int *)16 = 1;
#endif
#ifdef OPTIONS
    for (i = 1; i < argc; i++)
        if (!strcmp(argv[i], "-quality") && (i + 1 == argc || strcmp(argv[i + 1], "high"))) {
            printf("golf: bad value for -quality. It can be low, medium or high.\n");
            return 2;
        }
#endif
    printf("ready to play\n");
    for (i = 0; i < seconds; i++) {
        Sleep(1000);
#ifdef TALKS
        printf("robot: step %d, battery at %d%%\n", i + 1, 100 - i);
#endif
    }
    return 0;
}
