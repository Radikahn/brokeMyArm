// Says which controllers XInput has, and prints what is pressed on the first one each time
// that changes, until START has been pressed and let go.
#include <windows.h>
#include <xinput.h>
#include <stdio.h>

int main(void)
{
    XINPUT_CAPABILITIES about;
    XINPUT_STATE now, before = {0};
    int started = 0;

    for (DWORD i = 0; i < XUSER_MAX_COUNT; i++)
        printf("controller %lu: %lu\n", i, XInputGetCapabilities(i, 0, &about));
    fflush(stdout);
    for (; !XInputGetState(0, &now); Sleep(10)) {
        const XINPUT_GAMEPAD *pad = &now.Gamepad;
        if (memcmp(pad, &before.Gamepad, sizeof *pad))
            printf("buttons %04x triggers %d %d sticks %d %d %d %d changed %d\n", pad->wButtons, pad->bLeftTrigger, pad->bRightTrigger,
                   pad->sThumbLX, pad->sThumbLY, pad->sThumbRX, pad->sThumbRY, now.dwPacketNumber != before.dwPacketNumber);
        fflush(stdout);
        before = now;
        if (pad->wButtons & XINPUT_GAMEPAD_START) started = 1;
        else if (started) break;
    }
    return 0;
}
