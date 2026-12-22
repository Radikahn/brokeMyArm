// Drives the window of Chromium's sample program, cefclient, from Windows' side, for
// tests/chromium-test.sh. The page tells what it saw in the window's title. Prints PASS or
// FAIL per check, and MARK when the script should look at the Mac's window.
//
//   chromium_driver.exe [SECONDS to keep it open at the end]
#include <windows.h>
#include <stdio.h>
static HWND found; static const char *want;
static char title[600];
static BOOL CALLBACK each(HWND w, LPARAM l) {
    char t[600]; if (!IsWindowVisible(w)) return TRUE;
    GetWindowTextA(w, t, sizeof t);
    if (strstr(t, want)) { found = w; strcpy(title, t); return FALSE; }
    return TRUE;
}
static HWND find(const char *s) { found = 0; want = s; title[0] = 0; EnumWindows(each, 0); return found; }
static HWND wait_for(const char *s, int ms) { DWORD t = GetTickCount(); do { if (find(s)) return found; Sleep(100); } while ((int)(GetTickCount() - t) < ms); return 0; }
static void say(int ok, const char *what) { printf("%s  %s   [%s]\n", ok ? "PASS" : "FAIL", what, title); fflush(stdout); }
// Where the page is in the window: at the bottom, as large as it says itself.
static int page_top(HWND w) { RECT r; int pw = 0, ph = 0; char *p; GetClientRect(w, &r); find("TEST-do-not-play c="); if ((p = strstr(title, " s="))) sscanf(p, " s=%dx%d", &pw, &ph); return r.bottom - ph; }
static void click(HWND w, int x, int y) {
    POINT p = {x, y + page_top(w)}; ClientToScreen(w, &p); SetForegroundWindow(w); Sleep(100);
    SetCursorPos(p.x, p.y); Sleep(100);
    INPUT i[2] = {{.type = INPUT_MOUSE}, {.type = INPUT_MOUSE}};
    i[0].mi.dwFlags = MOUSEEVENTF_LEFTDOWN; i[1].mi.dwFlags = MOUSEEVENTF_LEFTUP;
    SendInput(1, i, sizeof *i); Sleep(60); SendInput(1, i + 1, sizeof *i);
}
static void type(const char *s) {
    for (; *s; s++) { INPUT i[2] = {{.type = INPUT_KEYBOARD}, {.type = INPUT_KEYBOARD}};
        i[0].ki.wVk = i[1].ki.wVk = VkKeyScanA(*s) & 255; i[1].ki.dwFlags = KEYEVENTF_KEYUP;
        SendInput(1, i, sizeof *i); Sleep(40); SendInput(1, i + 1, sizeof *i); Sleep(40); }
}
int main(int n, char **v) {
    int stay = n > 1 ? atoi(v[1]) : 5; char size[40]; RECT r; int top;
    HWND w = wait_for("TEST-do-not-play c=", 40000);
    say(w != 0, "the page loaded and set the window's title"); if (!w) return 1;
    Sleep(1500); find("TEST-do-not-play c="); int f1 = 0, f2 = 0; char *p = strstr(title, "f="); if (p) f1 = atoi(p + 2);
    Sleep(2000); find("TEST-do-not-play c="); p = strstr(title, "f="); if (p) f2 = atoi(p + 2);
    printf("      %d frames in 2 s\n", f2 - f1); say(f2 > f1 + 10, "the page goes on drawing");
    click(w, 100, 170); say(wait_for(" c=1 ", 3000) != 0, "a click arrives");
    if (!title[0]) find("TEST-do-not-play c=");
    type("hello"); say(wait_for(" t=hello ", 3000) != 0, "typed text arrives");
    top = page_top(w); MoveWindow(w, 60, 60, 1100, 800, TRUE); Sleep(1000);
    GetClientRect(w, &r); sprintf(size, " s=%ldx%ld ", r.right, r.bottom - top);
    say(wait_for(size, 3000) != 0, size); puts("MARK resized"); fflush(stdout); Sleep(1500);
    click(w, 100, 320); HWND q = wait_for("TEST-do-not-play popup", 5000); say(q != 0, "a second window shows");
    if (q) { Sleep(1500); PostMessageA(q, WM_CLOSE, 0, 0); Sleep(1000); say(!find("TEST-do-not-play popup"), "it closes"); }
    Sleep(stay * 1000); say(find("TEST-do-not-play c=") != 0, "still there");
    PostMessageA(w, WM_CLOSE, 0, 0); for (int i = 0; i < 100 && IsWindow(w); i++) Sleep(100);
    say(!IsWindow(w), "the window closes"); return 0;
}
