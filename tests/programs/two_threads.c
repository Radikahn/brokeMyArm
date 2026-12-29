// A game that opens its window in a second thread and looks at the keyboard in the first one,
// as Need for Speed: Hot Pursuit Remastered does.
//
//   two_threads.exe                  prints which desktop its threads are on, and what the first
//                                    one notices of the second one's window and keys
//   two_threads.exe start PROGRAM    starts PROGRAM as a launcher does, from a desktop
//
// It has a third thread, which it starts before it loads user32. Until then, Windows hasn't
// connected a program to a desktop.
#include <windows.h>
#include <stdio.h>
#include <string.h>

static HMODULE user32;
#define U(name) ((__typeof__(name) *)GetProcAddress(user32, #name))

static HANDLE opened, press, pressed, done;
static HWND window;

static DWORD WINAPI wait_for_end(void *unused) { return WaitForSingleObject(done, INFINITE); }

static void send_key(DWORD flags)
{
    INPUT input = { .type = INPUT_KEYBOARD, .ki = { .wVk = VK_F13, .dwFlags = flags } };
    U(SendInput)(1, &input, sizeof input);
}

static DWORD WINAPI show_window(void *unused)
{
    MSG message;
    // A class that every program has.
    window = U(CreateWindowExA)(0, "Static", "TEST-do-not-play", WS_POPUP | WS_VISIBLE, 10, 10, 100, 100, NULL, NULL, NULL, NULL);
    U(SetForegroundWindow)(window);
    // As when someone turns to the window on the Mac: keys go to one desktop only.
    U(SwitchDesktop)(U(GetThreadDesktop)(GetCurrentThreadId()));
    SetEvent(opened);
    // The first thread's calls need this one to handle its messages.
    while (U(MsgWaitForMultipleObjects)(1, &press, FALSE, 10000, QS_ALLINPUT) == WAIT_OBJECT_0 + 1)
        while (U(PeekMessageA)(&message, NULL, 0, 0, PM_REMOVE)) U(DispatchMessageA)(&message);
    send_key(0);
    SetEvent(pressed);
    WaitForSingleObject(done, 10000);
    send_key(KEYEVENTF_KEYUP);
    U(DestroyWindow)(window);
    return 0;
}

static const char *desktop_of(DWORD thread, char *name)
{
    if (!U(GetUserObjectInformationA)(U(GetThreadDesktop)(thread), UOI_NAME, name, 64, NULL)) strcpy(name, "none");
    return name;
}

static int start(char *program)
{
    STARTUPINFOA startup = { sizeof startup };
    PROCESS_INFORMATION process;
    DWORD code = 1;
    U(GetDesktopWindow)();
    if (!CreateProcessA(program, NULL, NULL, NULL, FALSE, 0, NULL, NULL, &startup, &process)) return printf("couldn't start %s\n", program), 1;
    WaitForSingleObject(process.hProcess, 60000);
    GetExitCodeProcess(process.hProcess, &code);
    return code;
}

int main(int argc, char **argv)
{
    char first[64], second[64], early[64];
    DWORD second_id, early_id;
    HANDLE threads[2];
    opened = CreateEventA(NULL, FALSE, FALSE, NULL);
    press = CreateEventA(NULL, FALSE, FALSE, NULL);
    pressed = CreateEventA(NULL, FALSE, FALSE, NULL);
    done = CreateEventA(NULL, TRUE, FALSE, NULL);
    threads[0] = CreateThread(NULL, 0, wait_for_end, NULL, 0, &early_id);
    user32 = LoadLibraryA("user32.dll");
    if (argc == 3 && !strcmp(argv[1], "start")) return start(argv[2]);

    threads[1] = CreateThread(NULL, 0, show_window, NULL, 0, &second_id);
    WaitForSingleObject(opened, 20000);
    int front = window && U(GetForegroundWindow)() == window;
    int attached = U(AttachThreadInput)(GetCurrentThreadId(), second_id, TRUE);
    SetEvent(press);
    WaitForSingleObject(pressed, 20000);
    int key = 0;
    for (int tries = 0; tries < 50 && !key; tries++, Sleep(20)) key = U(GetAsyncKeyState)(VK_F13) >> 15 & 1;
    printf("first=%s second=%s early=%s attached=%d front=%d key=%d\n", desktop_of(GetCurrentThreadId(), first), desktop_of(second_id, second),
           desktop_of(early_id, early), attached, front, key);
    fflush(stdout);
    SetEvent(done);
    WaitForMultipleObjects(2, threads, TRUE, 10000);
    return 0;
}
