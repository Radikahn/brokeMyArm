/* A busy launcher and a game, for tests/step-back-test.sh.
 *
 *   front launcher [X Y]
 *                    works about 40% of a processor core, as Steam's browser does, and
 *                    writes once a second to C:\late.txt how late its 5 ms sleeps end
 *   front game [full]
 *                    a window over the launcher's, or over the whole display
 *   front say WORD   tells them something: "launcher" and "game" bring that window to the
 *                    front, "end-game" and "end" close the game's window or both
 */
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static UINT message;
enum { FRONT_LAUNCHER = 1, FRONT_GAME, END_GAME, END };
static BOOL is_game;

static double now(void)
{
    static LARGE_INTEGER frequency;
    LARGE_INTEGER t;
    if (!frequency.QuadPart) QueryPerformanceFrequency(&frequency);
    QueryPerformanceCounter(&t);
    return t.QuadPart * 1000.0 / frequency.QuadPart;
}

/* Two of these work 2 of every 7 ms or so. */
static DWORD WINAPI work(void *writes)
{
    double late = 0, worst = 0, start = now();
    int count = 0;
    for (;;) {
        double begin = now();
        while (now() - begin < 1.25) ;
        begin = now();
        Sleep(5);
        double by = now() - begin - 5;
        late += by;
        if (by > worst) worst = by;
        count++;
        if (writes && now() - start > 1000) {
            FILE *file = fopen("C:\\late.txt", "w");
            if (file) { fprintf(file, "%.1f %.1f %d\n", late / count, worst, count); fclose(file); }
            late = worst = count = 0;
            start = now();
        }
    }
}

static LRESULT CALLBACK proc(HWND window, UINT msg, WPARAM wp, LPARAM lp)
{
    if (msg == message) {
        if (wp == END || (wp == END_GAME && is_game)) DestroyWindow(window);
        if (wp == (is_game ? FRONT_GAME : FRONT_LAUNCHER)) SetForegroundWindow(window);
        /* Only the program in front may put another one there. */
        if (wp == (is_game ? FRONT_LAUNCHER : FRONT_GAME)) {
            HWND other = FindWindowA(is_game ? "front launcher" : "front game", NULL);
            if (other) SetForegroundWindow(other);
        }
        return 0;
    }
    if (msg == WM_DESTROY) PostQuitMessage(0);
    return DefWindowProcA(window, msg, wp, lp);
}

int main(int argc, char **argv)
{
    static const char *words[] = {"", "launcher", "game", "end-game", "end"};
    message = RegisterWindowMessageA("BrokeMyArm front test");
    if (argc == 3 && !strcmp(argv[1], "say")) {
        for (int i = 1; i < 5; i++) {
            if (strcmp(argv[2], words[i])) continue;
            HWND launcher = FindWindowA("front launcher", NULL), game = FindWindowA("front game", NULL);
            if (launcher) PostMessageA(launcher, message, i, 0);
            if (game) PostMessageA(game, message, i, 0);
            return !launcher && !game;
        }
        return 64;
    }
    if (argc < 2) return 64;
    is_game = !strcmp(argv[1], "game");
    WNDCLASSA class = {.lpfnWndProc = proc, .hInstance = GetModuleHandleA(NULL), .hbrBackground = (HBRUSH)(COLOR_WINDOW + 1),
                       .lpszClassName = is_game ? "front game" : "front launcher"};
    RegisterClassA(&class);
    BOOL full = is_game && argc > 2, moved = !is_game && argc > 3;
    HWND window = CreateWindowA(class.lpszClassName, "TEST-do-not-play", (full ? WS_POPUP : WS_OVERLAPPEDWINDOW) | WS_VISIBLE,
                                full ? 0 : is_game ? 100 : moved ? atoi(argv[2]) : 140, full ? 0 : is_game ? 100 : moved ? atoi(argv[3]) : 140,
                                full ? GetSystemMetrics(SM_CXSCREEN) : is_game ? 480 : 320,
                                full ? GetSystemMetrics(SM_CYSCREEN) : is_game ? 360 : 200, 0, 0, class.hInstance, NULL);
    SetForegroundWindow(window);
    if (!is_game) {
        HANDLE thread = CreateThread(NULL, 0, work, (void *)1, 0, NULL);
        SetThreadPriority(CreateThread(NULL, 0, work, NULL, 0, NULL), THREAD_PRIORITY_TIME_CRITICAL);
        CloseHandle(thread);
    }
    MSG msg;
    while (GetMessageA(&msg, NULL, 0, 0) > 0) { TranslateMessage(&msg); DispatchMessageA(&msg); }
    return 0;
}
