/* The window and frame loop shared by the windowed test programs.
 *
 * Each draws a 320x240 frame: a background, an orange block near the top left
 * and a green one near the bottom right. Orange and green aren't symmetrical,
 * so a flipped picture or swapped colour channels show up.
 *
 *   --seconds N     run for N seconds (default 6), then exit
 *   --switch-at N   change the background after N seconds
 *   --exit-code N   exit with this code
 *   --crash-at N    write through a null pointer after N seconds
 *   --hang-at N     stop presenting and never exit after N seconds
 *   --pause-at N    stand still after N seconds, for as many seconds as --pause-for says. Its
 *                   own time stands still too, like that of a game that loads something
 *   --until-a       exit once A is pressed on a controller. Like many games, it only asks
 *                   for that while its window is in front
 *   --spawn         start a copy of itself without --spawn, then exit
 *   --spawn PATH    start PATH with --seconds only, then exit
 */
#ifndef BMA_TESTWIN_H
#define BMA_TESTWIN_H

#define _WIN32_WINNT 0x0601
#include <windows.h>
#include <xinput.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define WIDTH 320
#define HEIGHT 240
#define BACKGROUND 0x2040c0
#define BACKGROUND2 0x802080
#define ORANGE 0xff8000
#define GREEN 0x00c864
static const RECT orange_rect = {16, 16, 96, 64};
static const RECT green_rect = {224, 176, 304, 224};

static double seconds = 6, switch_at = -1, crash_at = -1, hang_at = -1, pause_at = -1, pause_for;
static int exit_code, spawn;
static HWND window_of_ours;
static DWORD(WINAPI *ask_controller)(DWORD, XINPUT_STATE *);

static int option(int argc, char **argv, const char *name)
{
    for (int i = 1; i < argc; i++)
        if (!strcmp(argv[i], name)) return i;
    return 0;
}

static double number(int argc, char **argv, const char *name, double otherwise)
{
    int i = option(argc, argv, name);
    return i && i + 1 < argc ? atof(argv[i + 1]) : otherwise;
}

/* Starts `other`, or this program again with the same arguments, minus --spawn. */
static int spawn_copy(const char *other)
{
    char cmd[4096];
    if (other) {
        snprintf(cmd, sizeof cmd, "\"%s\" --seconds %g", other, seconds);
    } else {
        snprintf(cmd, sizeof cmd, "%s", GetCommandLineA());
        char *at = strstr(cmd, " --spawn");
        if (at) memmove(at, at + 8, strlen(at + 8) + 1);
    }
    STARTUPINFOA si = {sizeof si};
    PROCESS_INFORMATION pi;
    if (!CreateProcessA(NULL, cmd, NULL, NULL, FALSE, 0, NULL, NULL, &si, &pi)) return 1;
    printf("spawned %lu\n", (unsigned long)pi.dwProcessId);
    return 0;
}

static HWND open_window(int argc, char **argv, const char *title)
{
    seconds = number(argc, argv, "--seconds", seconds);
    switch_at = number(argc, argv, "--switch-at", -1);
    crash_at = number(argc, argv, "--crash-at", -1);
    hang_at = number(argc, argv, "--hang-at", -1);
    pause_at = number(argc, argv, "--pause-at", -1);
    pause_for = number(argc, argv, "--pause-for", 0);
    exit_code = (int)number(argc, argv, "--exit-code", 0);
    spawn = option(argc, argv, "--spawn");
    if (spawn) {
        const char *other = spawn + 1 < argc && argv[spawn + 1][0] != '-' ? argv[spawn + 1] : NULL;
        exit(spawn_copy(other));
    }

    WNDCLASSA wc = {0};
    wc.lpfnWndProc = DefWindowProcA;
    wc.hInstance = GetModuleHandleA(NULL);
    wc.lpszClassName = "bma-test";
    wc.hbrBackground = (HBRUSH)GetStockObject(BLACK_BRUSH);
    RegisterClassA(&wc);
    DWORD style = WS_OVERLAPPED | WS_CAPTION | WS_SYSMENU;
    RECT r = {0, 0, WIDTH, HEIGHT};
    AdjustWindowRect(&r, style, FALSE);
    HWND w = CreateWindowA("bma-test", title, style, 80, 80, r.right - r.left, r.bottom - r.top,
                           NULL, NULL, wc.hInstance, NULL);
    ShowWindow(w, SW_SHOWNOACTIVATE);
    window_of_ours = w;
    if (option(argc, argv, "--until-a"))
        ask_controller = (void *)GetProcAddress(LoadLibraryA("xinput1_3.dll"), "XInputGetState");
    return w;
}

/* Calls frame(background) until the time is up, then returns the exit code. */
static int frame_loop(int (*frame)(DWORD background))
{
    ULONGLONG start = GetTickCount64();
    long count = 0;
    for (;;) {
        MSG msg;
        while (PeekMessageA(&msg, NULL, 0, 0, PM_REMOVE)) {
            TranslateMessage(&msg);
            DispatchMessageA(&msg);
        }
        double t = (GetTickCount64() - start) / 1000.0;
        XINPUT_STATE pad;
        if (t >= seconds) break;
        if (ask_controller && GetForegroundWindow() == window_of_ours && !ask_controller(0, &pad) &&
            pad.Gamepad.wButtons & XINPUT_GAMEPAD_A) break;
        if (crash_at >= 0 && t >= crash_at) {
            printf("crashing\n");
            fflush(stdout);
            *(volatile int *)0 = 1;
        }
        if (hang_at >= 0 && t >= hang_at) {
            printf("hanging\n");
            fflush(stdout);
            for (;;) Sleep(1000);
        }
        if (pause_at >= 0 && t >= pause_at) {
            ULONGLONG since = GetTickCount64();
            Sleep((DWORD)(pause_for * 1000));
            start += GetTickCount64() - since;
            pause_at = -1;
        }
        if (!frame(switch_at >= 0 && t >= switch_at ? BACKGROUND2 : BACKGROUND)) {
            printf("FAIL frame\n");
            return 1;
        }
        count++;
        Sleep(5);
    }
    printf("frames=%ld\n", count);
    fflush(stdout);
    return exit_code;
}

#endif
