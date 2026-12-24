/* Takes XInput's place in the program under test. If config.txt has steps for a
 * controller, the program finds one, which is made up, and otherwise none. It never
 * finds a real one: whoever plays with that would steer the test, and the test would
 * make it rumble. */
#include "hook.h"
#include <xinput.h>

#define MAX_STEPS 256
#define TAP_MS 100
static struct { ULONGLONG due_ms; char what[8], control[8]; double value; } steps[MAX_STEPS];
static int nsteps, next_step;
static const char *tapped; /* let go at tap_end */
static ULONGLONG tap_end;
static XINPUT_STATE state = {.dwPacketNumber = 1};
static SRWLOCK lock = SRWLOCK_INIT;
static const wchar_t *session;

/* A line such as "pad=22000 tap A 1" in config.txt, without its first word. */
void bma_add_pad(const char *text)
{
    if (nsteps < MAX_STEPS && sscanf(text, "%llu %7s %7s %lf", &steps[nsteps].due_ms, steps[nsteps].what,
                                     steps[nsteps].control, &steps[nsteps].value) == 4)
        nsteps++;
}

static void move(const char *control, double value)
{
    static const struct { const char *name; WORD bit; } buttons[] = {
        {"A", XINPUT_GAMEPAD_A}, {"B", XINPUT_GAMEPAD_B}, {"X", XINPUT_GAMEPAD_X}, {"Y", XINPUT_GAMEPAD_Y},
        {"LB", XINPUT_GAMEPAD_LEFT_SHOULDER}, {"RB", XINPUT_GAMEPAD_RIGHT_SHOULDER},
        {"LS", XINPUT_GAMEPAD_LEFT_THUMB}, {"RS", XINPUT_GAMEPAD_RIGHT_THUMB},
        {"BACK", XINPUT_GAMEPAD_BACK}, {"START", XINPUT_GAMEPAD_START},
        {"UP", XINPUT_GAMEPAD_DPAD_UP}, {"DOWN", XINPUT_GAMEPAD_DPAD_DOWN},
        {"LEFT", XINPUT_GAMEPAD_DPAD_LEFT}, {"RIGHT", XINPUT_GAMEPAD_DPAD_RIGHT},
    };
    XINPUT_GAMEPAD *pad = &state.Gamepad;
    for (size_t i = 0; i < sizeof buttons / sizeof *buttons; i++) {
        if (strcmp(control, buttons[i].name)) continue;
        if (value) pad->wButtons |= buttons[i].bit;
        else pad->wButtons &= ~buttons[i].bit;
    }
    if (!strcmp(control, "LT")) pad->bLeftTrigger = (BYTE)(value * 255);
    if (!strcmp(control, "RT")) pad->bRightTrigger = (BYTE)(value * 255);
    if (!strcmp(control, "LX")) pad->sThumbLX = (SHORT)(value * 32767);
    if (!strcmp(control, "LY")) pad->sThumbLY = (SHORT)(value * 32767);
    if (!strcmp(control, "RX")) pad->sThumbRX = (SHORT)(value * 32767);
    if (!strcmp(control, "RY")) pad->sThumbRY = (SHORT)(value * 32767);
    state.dwPacketNumber++;
}

/* Changes one thing each time the program asks, so that it notices all of them, also
 * those that were due while it was loading. */
static void go_on(void)
{
    ULONGLONG now = bma_clock();
    if (tapped) {
        if (now < tap_end) return;
        move(tapped, 0);
        tapped = NULL;
    } else if (next_step < nsteps && now >= steps[next_step].due_ms) {
        const char *what = steps[next_step].what, *control = steps[next_step].control;
        move(control, steps[next_step].value);
        if (!strcmp(what, "tap")) {
            tapped = control;
            tap_end = now + TAP_MS;
        }
        bma_event(session, "{\"event\":\"pad\",\"pid\":%lu,\"what\":\"%s\",\"control\":\"%s\",\"value\":%g,\"due_ms\":%llu,\"at_ms\":%llu,\"clock_ms\":%llu}",
                  (unsigned long)GetCurrentProcessId(), what, control, steps[next_step].value, steps[next_step].due_ms, bma_elapsed(), now);
        next_step++;
    }
}

/* Whether a step is due that the program hasn't asked for. Many games don't ask while
 * their window isn't in front. */
int bma_pad_waits(void) { return next_step < nsteps && bma_clock() >= steps[next_step].due_ms; }

/* ---- XInput's functions --------------------------------------------------- */

static DWORD find(DWORD index)
{
    if (index >= XUSER_MAX_COUNT) return ERROR_BAD_ARGUMENTS;
    return index == 0 && nsteps ? ERROR_SUCCESS : ERROR_DEVICE_NOT_CONNECTED;
}

static DWORD WINAPI get_state(DWORD index, XINPUT_STATE *out)
{
    DWORD error = find(index);
    if (error) return error;
    AcquireSRWLockExclusive(&lock);
    go_on();
    *out = state;
    ReleaseSRWLockExclusive(&lock);
    return ERROR_SUCCESS;
}

static DWORD WINAPI set_state(DWORD index, XINPUT_VIBRATION *rumble)
{
    (void)rumble;
    return find(index);
}

static DWORD WINAPI get_capabilities(DWORD index, DWORD flags, XINPUT_CAPABILITIES *out)
{
    static const XINPUT_CAPABILITIES all = {
        XINPUT_DEVTYPE_GAMEPAD, XINPUT_DEVSUBTYPE_GAMEPAD, XINPUT_CAPS_FFB_SUPPORTED,
        {0xf3ff, 255, 255, 32767, 32767, 32767, 32767}, {65535, 65535},
    };
    DWORD error = find(index);
    (void)flags;
    if (!error) *out = all;
    return error;
}

static DWORD WINAPI get_battery(DWORD index, BYTE type, XINPUT_BATTERY_INFORMATION *out)
{
    static const XINPUT_BATTERY_INFORMATION cable = {BATTERY_TYPE_WIRED, BATTERY_LEVEL_FULL};
    DWORD error = find(index);
    (void)type;
    if (!error) *out = cable;
    return error;
}

/* Another way to ask for pressed buttons, which gets no answer from us. */
static DWORD WINAPI get_keystroke(DWORD index, DWORD reserved, XINPUT_KEYSTROKE *out)
{
    (void)reserved;
    (void)out;
    if (index == XUSER_INDEX_ANY) index = 0;
    DWORD error = find(index);
    return error ? error : ERROR_EMPTY;
}

static void WINAPI enable(BOOL on) { (void)on; }

/* Makes a function jump to ours. This also catches whoever has its address already, such
 * as a mod that was loaded before us. */
static void replace(void *function, void *ours)
{
#ifdef _WIN64
    unsigned char code[14] = {0xff, 0x25}; /* jmp [rip], and the address behind it */
    memcpy(code + 6, &ours, 8);
#else
    unsigned char code[5] = {0xe9}; /* jmp, by the distance from its end */
    DWORD distance = (DWORD)ours - (DWORD)function - sizeof code;
    memcpy(code + 1, &distance, 4);
#endif
    DWORD old;
    if (!memcmp(function, code, sizeof code)) return;
    if (!VirtualProtect(function, sizeof code, PAGE_EXECUTE_READWRITE, &old)) return;
    memcpy(function, code, sizeof code);
    VirtualProtect(function, sizeof code, old, &old);
    FlushInstructionCache(GetCurrentProcess(), function, sizeof code);
}

/* Call this whenever a DLL was loaded. */
void bma_replace_xinput(const wchar_t *folder)
{
    static const wchar_t *const dlls[] = {L"xinput1_1.dll", L"xinput1_2.dll", L"xinput1_3.dll",
                                          L"xinput1_4.dll", L"xinput9_1_0.dll", L"xinputuap.dll"};
    static const struct { const char *name; void *ours; } functions[] = {
        {"XInputGetState", get_state}, {"XInputGetStateEx", get_state}, {"XInputSetState", set_state},
        {"XInputGetCapabilities", get_capabilities}, {"XInputGetBatteryInformation", get_battery},
        {"XInputGetKeystroke", get_keystroke}, {"XInputEnable", enable},
    };
    session = folder;
    for (size_t i = 0; i < sizeof dlls / sizeof *dlls; i++) {
        HMODULE dll = GetModuleHandleW(dlls[i]);
        for (size_t k = 0; dll && k < sizeof functions / sizeof *functions; k++) {
            void *theirs = (void *)GetProcAddress(dll, functions[k].name);
            if (theirs) replace(theirs, functions[k].ours);
        }
    }
}
