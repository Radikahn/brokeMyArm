/* Presses keys for a game that nobody is sitting at. Run it in the same Wine
 * prefix and desktop as the game; it needs no macOS permission, because the
 * key presses never leave Wine.
 *
 *   sendkeys.exe STEP...
 *
 *   tap:KEY[:MS]   press KEY, hold it MS milliseconds (default 80), release
 *   down:KEY       press and keep holding
 *   up:KEY         release
 *   wait:MS        do nothing for MS milliseconds
 *   focus:CLASS    bring the window of this class to the front, e.g.
 *                  focus:CgsGameWindowClass for Most Wanted. Keys go to the
 *                  window in front, so do this first.
 *   list:all       print the visible windows and which one is in front
 *
 * Started through "explorer /desktop=..." it has no console, so what it prints
 * also goes to sendkeys.out in the temp folder (%TEMP%).
 *
 * KEY is ENTER, ESC, SPACE, TAB, BACK, UP, DOWN, LEFT, RIGHT, SHIFT, CTRL, ALT,
 * F1..F12, a letter, a digit, or a virtual-key code such as 0x70.
 */
#include <windows.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "../../tests/harness/keys.h"

static FILE *out;

static void say(const char *format, ...)
{
    va_list args;
    va_start(args, format);
    vfprintf(stderr, format, args);
    va_end(args);
    if (out) {
        va_start(args, format);
        vfprintf(out, format, args);
        va_end(args);
        fflush(out);
    }
}

static BOOL CALLBACK print_window(HWND w, LPARAM front)
{
    char class_name[128] = "", title[128] = "";
    RECT r = {0};
    if (!IsWindowVisible(w)) return TRUE;
    GetClassNameA(w, class_name, sizeof class_name);
    GetWindowTextA(w, title, sizeof title);
    GetWindowRect(w, &r);
    say("%s%p class=%s title=%s %ldx%ld\n", w == (HWND)front ? "front " : "      ", (void *)w, class_name,
        title, r.right - r.left, r.bottom - r.top);
    return TRUE;
}

static int focus(const char *class_name)
{
    HWND w = FindWindowA(class_name, NULL);
    DWORD theirs, mine = GetCurrentThreadId();
    if (!w) { say("sendkeys: no window of class %s\n", class_name); return 0; }
    take_input();
    /* Windows only lets the thread that owns the input queue move the focus. */
    theirs = GetWindowThreadProcessId(w, NULL);
    AttachThreadInput(mine, theirs, TRUE);
    ShowWindow(w, SW_SHOW);
    SetForegroundWindow(w);
    SetActiveWindow(w);
    SetFocus(w);
    AttachThreadInput(mine, theirs, FALSE);
    Sleep(200);
    if (GetForegroundWindow() != w) say("sendkeys: %s did not come to the front\n", class_name);
    return 1;
}

static int unpressed(const char *key)
{
    say("sendkeys: couldn't press %s; is there such a key?\n", key);
    return 1;
}

int main(int argc, char **argv)
{
    int i;
    char path[MAX_PATH];
    DWORD length = GetTempPathA(sizeof path - 16, path);
    if (length && length < sizeof path - 16) {
        strcat(path, "sendkeys.out");
        out = fopen(path, "w");
    }
    for (i = 1; i < argc; i++) {
        char step[64], *what, *key, *ms;
        strncpy(step, argv[i], sizeof step - 1);
        step[sizeof step - 1] = 0;
        what = strtok(step, ":"); key = strtok(NULL, ":"); ms = strtok(NULL, ":");
        if (!what || !key) { say("sendkeys: bad step %s\n", argv[i]); return 64; }
        if (!strcmp(what, "wait")) Sleep(atoi(key));
        else if (!strcmp(what, "focus")) { if (!focus(key)) return 1; }
        else if (!strcmp(what, "list")) { EnumWindows(print_window, (LPARAM)GetForegroundWindow()); }
        else if (!strcmp(what, "down")) { if (!press(key, 0)) return unpressed(key); }
        else if (!strcmp(what, "up")) { if (!press(key, 1)) return unpressed(key); }
        else if (!strcmp(what, "tap")) {
            if (!press(key, 0)) return unpressed(key);
            Sleep(ms ? atoi(ms) : 80);
            if (!press(key, 1)) return unpressed(key);
            Sleep(50);
        } else { say("sendkeys: bad step %s\n", argv[i]); return 64; }
    }
    return 0;
}
