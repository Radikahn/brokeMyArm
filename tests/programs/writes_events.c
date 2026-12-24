// Writes events for the harness from several threads of two programs at once, as a game's
// threads and the programs it starts do, and checks that none has overwritten another.
#include "../harness/common.h"

#define THREADS 4
#define EVENTS 250

static wchar_t folder[BMA_PATH];
static int program; // 0, or 1 for the one that the first one starts

static DWORD WINAPI write_events(void *thread)
{
    for (int i = 0; i < EVENTS; i++)
        bma_event(folder, "{\"event\":\"test\",\"program\":%d,\"thread\":%d,\"number\":%03d}", program, (int)(INT_PTR)thread, i);
    return 0;
}

int wmain(int argc, wchar_t **argv)
{
    wchar_t self[BMA_PATH], command[BMA_PATH + 16], path[BMA_PATH + 16];
    STARTUPINFOW startup = {sizeof startup};
    PROCESS_INFORMATION other = {0};
    HANDLE threads[THREADS];

    program = argc > 1;
    GetTempPathW(BMA_PATH, folder);
    _snwprintf(path, BMA_PATH + 16, L"%ls\\events.log", folder);
    if (!program) {
        DeleteFileW(path);
        GetModuleFileNameW(NULL, self, BMA_PATH);
        _snwprintf(command, BMA_PATH + 16, L"\"%ls\" second", self);
        if (!CreateProcessW(NULL, command, NULL, NULL, FALSE, 0, NULL, NULL, &startup, &other)) return 2;
    }
    for (int i = 0; i < THREADS; i++) threads[i] = CreateThread(NULL, 0, write_events, (void *)(INT_PTR)i, 0, NULL);
    WaitForMultipleObjects(THREADS, threads, TRUE, INFINITE);
    if (program) return 0;
    WaitForSingleObject(other.hProcess, INFINITE);

    // Each line is as long as the others. Two at the same place leave the file too short.
    int length = snprintf(NULL, 0, "{\"event\":\"test\",\"program\":0,\"thread\":0,\"number\":000}\n");
    WIN32_FILE_ATTRIBUTE_DATA file = {0};
    GetFileAttributesExW(path, GetFileExInfoStandard, &file);
    int found = file.nFileSizeLow / length, wanted = 2 * THREADS * EVENTS;
    printf("%d of %d events are there\n", found, wanted);
    return found == wanted ? 0 : 1;
}
