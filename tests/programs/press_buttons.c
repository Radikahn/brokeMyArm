/* Clicks through an installer from inside Wine, so that a test needs nobody at
 * the screen: in windows whose title contains the first argument, it ticks a box
 * that accepts a licence and presses the button that goes on.
 *
 *   press_buttons.exe TITLE SECONDS [CLOSE...]
 *
 * Windows whose title contains one of CLOSE are closed, such as the program
 * that an installer starts when it's done.
 *
 * Exits 0 when those windows are gone after it pressed something, 1 when the
 * time runs out, and prints each thing it pressed. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <windows.h>

static const char *title;
static int seen, pressed, closes;
static char **close_titles;

/* The text without the & that underlines a letter. */
static void label(HWND window, char *text, int size)
{
    int length = 0;
    GetWindowTextA(window, text, size);
    for (char *c = text; *c; c++)
        if (*c != '&') text[length++] = *c;
    text[length] = 0;
}

static BOOL CALLBACK button(HWND window, LPARAM done)
{
    static const char *const forward[] = {"Install", "I Agree", "Next >", "Next", "Finish", "Close", "OK",
                                          "Install for all users (recommended)"};
    char kind[32], text[256];
    GetClassNameA(window, kind, sizeof kind);
    if (!strstr(kind, "Button") && !strstr(kind, "BUTTON")) return TRUE;
    if (!IsWindowVisible(window) || !IsWindowEnabled(window)) return TRUE;
    label(window, text, sizeof text);
    LONG style = GetWindowLongA(window, GWL_STYLE) & BS_TYPEMASK;
    /* "I accept the agreement" is a box in some installers and a choice in others. */
    if ((style == BS_CHECKBOX || style == BS_AUTOCHECKBOX || style == BS_RADIOBUTTON || style == BS_AUTORADIOBUTTON)
        && strstr(text, "accept") && !strstr(text, "not accept")) {
        if (SendMessageA(window, BM_GETCHECK, 0, 0) == BST_CHECKED) return TRUE;
    } else {
        unsigned i = 0;
        while (i < sizeof forward / sizeof *forward && strcmp(text, forward[i])) i++;
        if (i == sizeof forward / sizeof *forward) return TRUE;
    }
    printf("pressed \"%s\"\n", text);
    fflush(stdout);
    PostMessageA(window, BM_CLICK, 0, 0);
    pressed++;
    *(int *)done = 1;
    return FALSE; /* one at a time, because the window changes */
}

static BOOL CALLBACK window(HWND top, LPARAM done)
{
    char text[256];
    GetWindowTextA(top, text, sizeof text);
    if (!IsWindowVisible(top)) return TRUE;
    for (int i = 0; i < closes; i++)
        if (strstr(text, close_titles[i])) {
            PostMessageA(top, WM_CLOSE, 0, 0);
            return TRUE;
        }
    if (!strstr(text, title)) return TRUE;
    seen = 1;
    EnumChildWindows(top, button, done);
    return !*(int *)done;
}

int main(int argc, char **argv)
{
    if (argc < 3) return 64;
    title = argv[1];
    close_titles = argv + 3;
    closes = argc - 3;
    DWORD end = GetTickCount() + atoi(argv[2]) * 1000;
    int gone = 0;
    while (GetTickCount() < end) {
        int done = 0;
        seen = 0;
        EnumWindows(window, (LPARAM)&done);
        /* A moment without any window is normal between two of them. */
        gone = seen || !pressed ? 0 : gone + 1;
        /* What gets started may take a while to show up. */
        if (gone == (closes ? 20 : 6)) return 0;
        Sleep(1000);
    }
    return 1;
}
