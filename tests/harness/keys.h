/* Pressing keys inside Wine. Shared by the harness's DLL (keys.c) and by
 * recipes/nfs-most-wanted-2012/sendkeys.c. */
#ifndef BMA_KEYS_H
#define BMA_KEYS_H

#include <windows.h>
#include <stdlib.h>
#include <string.h>

static inline int key_code(const char *name, int *extended)
{
    static const struct { const char *name; int vk, extended; } keys[] = {
        {"ENTER", VK_RETURN, 0}, {"ESC", VK_ESCAPE, 0}, {"SPACE", VK_SPACE, 0}, {"TAB", VK_TAB, 0},
        {"BACK", VK_BACK, 0}, {"UP", VK_UP, 1}, {"DOWN", VK_DOWN, 1}, {"LEFT", VK_LEFT, 1},
        {"RIGHT", VK_RIGHT, 1}, {"SHIFT", VK_LSHIFT, 0}, {"CTRL", VK_LCONTROL, 0}, {"ALT", VK_LMENU, 0},
    };
    size_t i;
    *extended = 0;
    for (i = 0; i < sizeof keys / sizeof *keys; i++)
        if (!_stricmp(name, keys[i].name)) { *extended = keys[i].extended; return keys[i].vk; }
    if ((name[0] == 'F' || name[0] == 'f') && atoi(name + 1) >= 1 && atoi(name + 1) <= 12) return VK_F1 + atoi(name + 1) - 1;
    if (!strncmp(name, "0x", 2)) return (int)strtol(name, NULL, 16);
    if (strlen(name) == 1 && ((name[0] >= '0' && name[0] <= '9') || (name[0] >= 'A' && name[0] <= 'Z'))) return name[0];
    if (strlen(name) == 1 && name[0] >= 'a' && name[0] <= 'z') return name[0] - 'a' + 'A';
    return 0;
}

/* Windows takes pressed keys only on the desktop that gets the input. A desktop from
 * "explorer /desktop=" isn't that until someone clicks in it. */
static inline int take_input(void) { return SwitchDesktop(GetThreadDesktop(GetCurrentThreadId())); }

/* Returns 0 if there is no such key. */
static inline int press(const char *name, int up)
{
    INPUT in = {0};
    int extended, vk = key_code(name, &extended);
    if (!vk) return 0;
    in.type = INPUT_KEYBOARD;
    in.ki.wVk = (WORD)vk;
    in.ki.wScan = (WORD)MapVirtualKeyA(vk, MAPVK_VK_TO_VSC);   /* DirectInput reads scan codes */
    in.ki.dwFlags = (up ? KEYEVENTF_KEYUP : 0) | (extended ? KEYEVENTF_EXTENDEDKEY : 0);
    return SendInput(1, &in, sizeof in) == 1;
}

#endif
