/* Presses keys in the program under test, from inside it. A second program would
 * have to join the first one's desktop and take the focus, and starting it takes
 * time away from what is being measured. */
#include "hook.h"
#include "keys.h"

#define MAX_KEYS 64
static struct { ULONGLONG due_ms; char what[8], key[16]; } steps[MAX_KEYS];
static int nsteps, next_step;

/* A line such as "key=22000 tap ENTER" in config.txt, without its first word. */
void bma_add_key(const char *text)
{
    if (nsteps < MAX_KEYS && sscanf(text, "%llu %7s %15s", &steps[nsteps].due_ms, steps[nsteps].what, steps[nsteps].key) == 3)
        nsteps++;
}

/* Makes it the window that gets the input, as if someone had clicked in it. */
int bma_bring_to_front(HWND w)
{
    take_input();
    if (GetForegroundWindow() == w) return 1;
    /* Windows only lets the thread that owns the input queue move the focus. */
    DWORD theirs = GetWindowThreadProcessId(w, NULL), mine = GetCurrentThreadId();
    AttachThreadInput(mine, theirs, TRUE);
    SetForegroundWindow(w);
    SetActiveWindow(w);
    SetFocus(w);
    AttachThreadInput(mine, theirs, FALSE);
    Sleep(100);
    return GetForegroundWindow() == w;
}

/* Presses what is due. `window` is the program's largest one. */
void bma_press_keys(const wchar_t *session, HWND window)
{
    ULONGLONG at_ms = bma_elapsed(), clock_ms = bma_clock();
    while (next_step < nsteps && clock_ms >= steps[next_step].due_ms) {
        const char *what = steps[next_step].what, *key = steps[next_step].key;
        int front = bma_bring_to_front(window), pressed;
        if (!strcmp(what, "tap")) {
            pressed = press(key, 0);
            Sleep(80);
            pressed = press(key, 1) && pressed;
        } else {
            pressed = press(key, !strcmp(what, "up"));
        }
        bma_event(session, "{\"event\":\"key\",\"what\":\"%s\",\"key\":\"%s\",\"pressed\":%s,\"in_front\":%s,\"at_ms\":%llu,\"clock_ms\":%llu}",
                  what, key, pressed ? "true" : "false", front ? "true" : "false", at_ms, clock_ms);
        next_step++;
    }
}

int bma_has_keys(void) { return next_step < nsteps; }

/* When the next key is due, by bma_clock. */
ULONGLONG bma_next_key(void) { return next_step < nsteps ? steps[next_step].due_ms : ~0ull; }
