/* A program that never presents: it shows a message box, the way many games
 * report that they can't start. The box closes itself after --seconds. */
#include "testwin.h"

#define TITLE "BrokeMyArm test: message"

static DWORD WINAPI close_later(void *unused)
{
    (void)unused;
    Sleep((DWORD)(seconds * 1000));
    HWND box = FindWindowA("#32770", TITLE);
    if (box) PostMessageA(box, WM_COMMAND, IDOK, 0);
    return 0;
}

int main(int argc, char **argv)
{
    seconds = number(argc, argv, "--seconds", seconds);
    CloseHandle(CreateThread(NULL, 0, close_later, NULL, 0, NULL));
    MessageBoxA(NULL, "The disc in drive D: is not readable.", TITLE, MB_OK | MB_ICONERROR);
    return (int)number(argc, argv, "--exit-code", 0);
}
