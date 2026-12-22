/* Offers COM objects from many threads to another process, each from a thread of its
 * own. Every such thread needs a named pipe that listens.
 *
 *   many-NN.exe COUNT [CLIENT]   CLIENT is the program that uses the objects
 *
 * Prints how far it got, the times, and "IDLE" when both processes have nothing left to
 * do for some seconds. The script stops it if it hangs. */
#define COBJMACROS
#include <windows.h>
#include <objbase.h>
#include <stdio.h>
#include <stdlib.h>

#define MAX 400
#define WORKERS 8
#define CALLS 5000

static struct shared { DWORD count; struct { DWORD size; BYTE data[1020]; } object[MAX]; } *shared;
static HANDLE ready;
static LONG next, wrong, longest;

static void say(const char *format, double value)
{
    printf(format, value);
    printf("\n");
    fflush(stdout);
}

static double now(void)
{
    LARGE_INTEGER t, f;
    QueryPerformanceCounter(&t);
    QueryPerformanceFrequency(&f);
    return t.QuadPart * 1000.0 / f.QuadPart;
}

static void open_shared(void)
{
    HANDLE map = CreateFileMappingA(INVALID_HANDLE_VALUE, NULL, PAGE_READWRITE, 0, sizeof *shared, "bma-many-objects");
    shared = MapViewOfFile(map, FILE_MAP_ALL_ACCESS, 0, 0, sizeof *shared);
    if (!shared) ExitProcess(9);
}

/* A thread with an object: a stream that holds the thread's number. */
static DWORD CALLBACK offer(void *arg)
{
    DWORD index = (DWORD)(ULONG_PTR)arg;
    IStream *object, *packet;
    HGLOBAL memory;
    STATSTG stat;
    HRESULT hr;
    MSG msg;

    CoInitializeEx(NULL, COINIT_APARTMENTTHREADED);
    CreateStreamOnHGlobal(NULL, TRUE, &object);
    IStream_Write(object, &index, sizeof index, NULL);
    CreateStreamOnHGlobal(NULL, TRUE, &packet);
    hr = CoMarshalInterface(packet, &IID_IStream, (IUnknown *)object, MSHCTX_LOCAL, NULL, MSHLFLAGS_TABLESTRONG);
    if (FAILED(hr)) {
        printf("offering object %lu: 0x%08lx\n", index, (unsigned long)hr);
        ExitProcess(3);
    }
    IStream_Stat(packet, &stat, STATFLAG_NONAME);
    GetHGlobalFromStream(packet, &memory);
    shared->object[index].size = stat.cbSize.LowPart;
    memcpy(shared->object[index].data, GlobalLock(memory), stat.cbSize.LowPart);
    SetEvent(ready);
    while (GetMessageA(&msg, NULL, 0, 0) > 0) DispatchMessageA(&msg);
    return 0;
}

static IStream *get(DWORD index)
{
    LARGE_INTEGER zero = {{0}};
    IStream *packet, *object = NULL;

    CreateStreamOnHGlobal(NULL, TRUE, &packet);
    IStream_Write(packet, shared->object[index].data, shared->object[index].size, NULL);
    IStream_Seek(packet, zero, STREAM_SEEK_SET, NULL);
    CoUnmarshalInterface(packet, &IID_IStream, (void **)&object);
    IStream_Release(packet);
    return object;
}

static BOOL call(IStream *object, DWORD index)
{
    LARGE_INTEGER zero = {{0}};
    DWORD got = ~0u, size = 0;
    return object && IStream_Seek(object, zero, STREAM_SEEK_SET, NULL) == S_OK &&
           IStream_Read(object, &got, sizeof got, &size) == S_OK && got == index;
}

static DWORD CALLBACK use(void *arg)
{
    LONG index;

    CoInitializeEx(NULL, COINIT_MULTITHREADED);
    while ((index = InterlockedIncrement(&next) - 1) < (LONG)shared->count) {
        double start = now();
        IStream *object = get(index);
        LONG took, old;
        if (!call(object, index)) InterlockedIncrement(&wrong);
        took = (LONG)(now() - start);
        while ((old = longest) < took && InterlockedCompareExchange(&longest, took, old) != old) {}
    }
    /* The process keeps the objects and connections until it ends. */
    return 0;
}

static int client(void)
{
    HANDLE threads[WORKERS];
    IStream *object;
    double start;
    int i, bad = 0;

    open_shared();
    CoInitializeEx(NULL, COINIT_MULTITHREADED);
    start = now();
    for (i = 0; i < WORKERS; i++) threads[i] = CreateThread(NULL, 0, use, NULL, 0, NULL);
    WaitForMultipleObjects(WORKERS, threads, TRUE, INFINITE);
    say("USED %.0f objects from the other process", shared->count - wrong);
    say("first use of all: %.0f ms", now() - start);
    say("longest first use: %.0f ms", longest);

    object = get(0);
    call(object, 0);
    start = now();
    for (i = 0; i < CALLS / 2; i++) bad += !call(object, 0); /* two calls each */
    say("each of 5000 small calls: %.1f us", (now() - start) * 1000 / CALLS);
    if (bad) say("%.0f calls gave a wrong answer", bad);
    say("IDLE", 0);
    Sleep(7000);
    return wrong || bad;
}

int main(int argc, char **argv)
{
    char command[MAX_PATH * 2];
    STARTUPINFOA startup = {.cb = sizeof startup};
    PROCESS_INFORMATION process;
    DWORD i, code = 1;

    if (argc == 2 && !strcmp(argv[1], "client")) return client();
    open_shared();
    ready = CreateEventA(NULL, FALSE, FALSE, NULL);
    shared->count = atoi(argv[1]);
    if (shared->count > MAX) return 64;
    for (i = 0; i < shared->count; i++) {
        CloseHandle(CreateThread(NULL, 0, offer, (void *)(ULONG_PTR)i, 0, NULL));
        WaitForSingleObject(ready, INFINITE);
        printf("OFFERED %lu\n", i + 1);
        fflush(stdout);
    }
    snprintf(command, sizeof command, "\"%s\" client", argc > 2 ? argv[2] : argv[0]);
    if (!CreateProcessA(NULL, command, NULL, NULL, TRUE, 0, NULL, NULL, &startup, &process)) return 4;
    WaitForSingleObject(process.hProcess, INFINITE);
    GetExitCodeProcess(process.hProcess, &code);
    say(code ? "FAILED" : "DONE", 0);
    ExitProcess(code);
}
