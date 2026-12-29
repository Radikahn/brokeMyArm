/* Makes and deletes OpenGL contexts in several threads at once. When a context ends, Wine's Mac
 * driver has work for the main thread, and could use the context there once more after its end.
 * That ends the whole program. A program that only looks at what 3D this computer has makes and
 * deletes contexts, too, so it could happen to any launcher or game at its start.
 * The windows are never shown. */
#include <windows.h>
#include <stdio.h>

#define THREADS 16
#define ROUNDS 1000

static LONG failed, done;

static DWORD WINAPI work(void *unused)
{
    PIXELFORMATDESCRIPTOR format = {.nSize = sizeof(format), .nVersion = 1, .iPixelType = PFD_TYPE_RGBA, .cColorBits = 32,
                                    .dwFlags = PFD_DRAW_TO_WINDOW | PFD_SUPPORT_OPENGL | PFD_DOUBLEBUFFER};
    HWND window = CreateWindowExA(0, "static", "TEST-do-not-play", WS_POPUP, 0, 0, 64, 64, NULL, NULL, NULL, NULL);
    HDC dc = GetDC(window);

    (void)unused;
    if (!SetPixelFormat(dc, ChoosePixelFormat(dc, &format), &format)) InterlockedIncrement(&failed);
    for (int i = 0; i < ROUNDS; i++) {
        HGLRC context = wglCreateContext(dc);
        /* Every tenth one also gets the window, as in a real program. */
        if (!context || (i % 10 == 0 && !wglMakeCurrent(dc, context))) InterlockedIncrement(&failed);
        wglMakeCurrent(NULL, NULL);
        if (!wglDeleteContext(context)) InterlockedIncrement(&failed);
        InterlockedIncrement(&done);
    }
    ReleaseDC(window, dc);
    DestroyWindow(window);
    return 0;
}

int main(void)
{
    HANDLE threads[THREADS];

    for (int i = 0; i < THREADS; i++) threads[i] = CreateThread(NULL, 0, work, NULL, 0, NULL);
    WaitForMultipleObjects(THREADS, threads, TRUE, INFINITE);
    printf("%ld contexts made and deleted, %ld calls failed\n", done, failed);
    printf("%s\n", failed ? "FAIL" : "PASS");
    return failed != 0;
}
