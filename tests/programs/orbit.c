/* Tiny Orbit, a pretend game for the pretend launcher in moonbase.c.
 *
 * It only runs while the launcher does, as games with copy protection do: it asks
 * the launcher for permission through a pipe and keeps that pipe open while it
 * draws. This is our own check in our own program. Nothing here gets past anyone
 * else's.
 */
#define main window_main
#include "window_d3d11.c"
#undef main

static void say(const char *text)
{
    DWORD written;
    HANDLE file = CreateFileA("C:\\moonbase.log", FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE, NULL, OPEN_ALWAYS, 0, NULL);
    WriteFile(file, text, strlen(text), &written, NULL);
    CloseHandle(file);
}

static void end(void) { say("orbit: ends\n"); }

int main(int argc, char **argv)
{
    char id[32] = "", answer[64] = "", expected[64], picture[256];
    DWORD n = 0, mode = PIPE_READMODE_MESSAGE;
    GetEnvironmentVariableA("MOONBASE_GAME", id, sizeof id);
    HANDLE pipe = CreateFileA("\\\\.\\pipe\\moonbase-licences", GENERIC_READ | GENERIC_WRITE, 0, NULL, OPEN_EXISTING, 0, NULL);
    snprintf(expected, sizeof expected, "play %s", id);
    if (pipe != INVALID_HANDLE_VALUE) {
        SetNamedPipeHandleState(pipe, &mode, NULL, NULL);
        WriteFile(pipe, id, strlen(id), &n, NULL);
        ReadFile(pipe, answer, sizeof answer - 1, &n, NULL);
    }
    if (!*id || strcmp(answer, expected)) {
        say("orbit: only runs from its launcher\n");
        return 3;
    }
    /* It has to work in its own folder, wherever that is. */
    HANDLE data = CreateFileA("data\\level.bin", GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING, 0, NULL);
    snprintf(picture, sizeof picture, "orbit: may play, %d-bit, its data is %lu bytes\n", (int)sizeof(void *) * 8, data == INVALID_HANDLE_VALUE ? 0 : GetFileSize(data, NULL));
    say(picture);
    snprintf(picture, sizeof picture, "orbit: the screen is %dx%d\n", GetSystemMetrics(SM_CXSCREEN), GetSystemMetrics(SM_CYSCREEN));
    say(picture);
    /* The window ends the program itself. */
    atexit(end);
    return window_main(argc, argv);
}
