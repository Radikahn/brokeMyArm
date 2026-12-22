/* Changes the main display's mode, as many full screen games do, and fills it with a
 * green window for 4 seconds. Then it puts the old mode back. For screens-test.sh. */
#include <windows.h>
#include <stdio.h>

static LRESULT CALLBACK proc(HWND window, UINT message, WPARAM wparam, LPARAM lparam)
{
    PAINTSTRUCT paint;
    RECT rect;

    switch (message) {
    case WM_PAINT:
        BeginPaint(window, &paint);
        GetClientRect(window, &rect);
        FillRect(paint.hdc, &rect, CreateSolidBrush(RGB(0, 160, 0)));
        EndPaint(window, &paint);
        return 0;
    }
    return DefWindowProcA(window, message, wparam, lparam);
}

static void wait(DWORD milliseconds)
{
    DWORD end = GetTickCount() + milliseconds;
    MSG message;

    while ((int)(end - GetTickCount()) > 0) {
        while (PeekMessageA(&message, NULL, 0, 0, PM_REMOVE)) DispatchMessageA(&message);
        MsgWaitForMultipleObjects(0, NULL, FALSE, 50, QS_ALLINPUT);
    }
}

int main(void)
{
    WNDCLASSA class = { .lpfnWndProc = proc, .hInstance = GetModuleHandleA(NULL), .lpszClassName = "test" };
    DEVMODEA mode = { .dmSize = sizeof(mode), .dmPelsWidth = 1280, .dmPelsHeight = 720, .dmFields = DM_PELSWIDTH | DM_PELSHEIGHT };
    HWND window;
    LONG changed, restored;

    RegisterClassA(&class);
    window = CreateWindowExA(WS_EX_TOPMOST, "test", "TEST-do-not-play", WS_POPUP | WS_VISIBLE, 0, 0,
                             GetSystemMetrics(SM_CXSCREEN), GetSystemMetrics(SM_CYSCREEN), NULL, NULL, class.hInstance, NULL);
    SetForegroundWindow(window);
    wait(2500); /* meanwhile screenspy.m brings the program to the front */
    changed = ChangeDisplaySettingsExA(NULL, &mode, NULL, CDS_FULLSCREEN, NULL);
    SetWindowPos(window, HWND_TOPMOST, 0, 0, 1280, 720, SWP_SHOWWINDOW);
    wait(4000);
    restored = ChangeDisplaySettingsExA(NULL, NULL, NULL, 0, NULL);
    wait(1500);
    printf("END changed=%ld restored=%ld\n", changed, restored);
    return 0;
}
