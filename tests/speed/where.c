/* Notes where each thread of a running 32-bit program is, a few hundred times a second:
 *
 *   where.exe PROGRAM.exe SECONDS TIMES-A-SECOND
 *
 * It stops one thread at a time for a moment, notes its address and what on its stack
 * looks like return addresses, and lets it go on. It loads nothing into the program and
 * changes nothing in it. tests/speed/where.py starts this and makes sense of the
 * addresses. Threads that don't move at all in the first second are only waiting: they're
 * listed, and left alone. */
#include "speed.h"
#include <tlhelp32.h>

#define THREADS 256
#define MODULES 256
#define CALLERS 12
#define STACK 512 /* how many words of it to look at */

typedef struct {
    DWORD id, eip, esp;
    HANDLE handle;
    int moved, seen;
} Thread;
typedef struct {
    DWORD round, thread, eip, callers[CALLERS];
} Sample;

static Thread threads[THREADS];
static MODULEENTRY32 modules[MODULES];
static int thread_count, module_count;
static HANDLE process;

static int in_a_module(DWORD address)
{
    for (int i = 0; i < module_count; i++)
        if (address - (DWORD)(DWORD_PTR)modules[i].modBaseAddr < modules[i].modBaseSize) return 1;
    return 0;
}

static DWORD find(const char *name)
{
    PROCESSENTRY32 entry = {.dwSize = sizeof entry};
    HANDLE list = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
    DWORD found = 0;
    for (BOOL more = Process32First(list, &entry); more && !found; more = Process32Next(list, &entry))
        if (!lstrcmpiA(entry.szExeFile, name)) found = entry.th32ProcessID;
    CloseHandle(list);
    return found;
}

static void list_everything(DWORD pid)
{
    MODULEENTRY32 module = {.dwSize = sizeof module};
    HANDLE list = CreateToolhelp32Snapshot(TH32CS_SNAPMODULE | TH32CS_SNAPMODULE32, pid);
    check(list != INVALID_HANDLE_VALUE, "its modules can't be listed");
    for (BOOL more = Module32First(list, &module); more && module_count < MODULES; more = Module32Next(list, &module)) {
        modules[module_count++] = module;
        printf("module %08lx %08lx %s\n", (DWORD)(DWORD_PTR)module.modBaseAddr, module.modBaseSize, module.szModule);
    }
    CloseHandle(list);
    THREADENTRY32 thread = {.dwSize = sizeof thread};
    list = CreateToolhelp32Snapshot(TH32CS_SNAPTHREAD, 0);
    for (BOOL more = Thread32First(list, &thread); more && thread_count < THREADS; more = Thread32Next(list, &thread)) {
        if (thread.th32OwnerProcessID != pid) continue;
        HANDLE handle = OpenThread(THREAD_SUSPEND_RESUME | THREAD_GET_CONTEXT | THREAD_QUERY_INFORMATION, FALSE, thread.th32ThreadID);
        if (handle) threads[thread_count++] = (Thread){.id = thread.th32ThreadID, .handle = handle};
    }
    CloseHandle(list);
}

/* Between SuspendThread and ResumeThread, nothing here may fail and leave. */
static int look(Thread *thread, DWORD *stack, DWORD *words)
{
    CONTEXT context = {.ContextFlags = CONTEXT_CONTROL};
    SIZE_T got = 0;
    if (SuspendThread(thread->handle) == (DWORD)-1) return 0;
    BOOL ok = GetThreadContext(thread->handle, &context);
    if (ok && stack) {
        /* A stack's last page can be closer than that. */
        for (DWORD want = STACK * 4; want >= 64 && !got; want /= 2)
            if (!ReadProcessMemory(process, (void *)(DWORD_PTR)context.Esp, stack, want, &got)) got = 0;
    }
    ResumeThread(thread->handle);
    if (!ok) return 0;
    if (thread->seen++ && (thread->eip != context.Eip || thread->esp != context.Esp)) thread->moved++;
    thread->eip = context.Eip, thread->esp = context.Esp;
    if (words) *words = got / 4;
    return 1;
}

int main(int argc, char **argv)
{
    static DWORD stack[STACK];
    check(argc == 4, "usage: where.exe PROGRAM.exe SECONDS TIMES-A-SECOND");
    double seconds = atof(argv[2]), rate = atof(argv[3]);
    DWORD pid = find(argv[1]);
    check(pid != 0, "that program isn't running");
    process = OpenProcess(PROCESS_VM_READ | PROCESS_QUERY_INFORMATION, FALSE, pid);
    check(process != NULL, "that program can't be opened");
    list_everything(pid);

    for (int round = 0; round < 40; round++, Sleep(25))
        for (int i = 0; i < thread_count; i++) look(&threads[i], NULL, NULL);
    int busy = 0;
    for (int i = 0; i < thread_count; i++) {
        printf("thread %lx %s %08lx\n", threads[i].id, threads[i].moved ? "moves" : "waits", threads[i].eip);
        if (threads[i].moved) threads[busy++] = threads[i];
    }
    check(busy > 0, "none of its threads moves");

    size_t room = (size_t)(seconds * rate + 1) * busy, count = 0;
    if (room > 4000000) room = 4000000;
    Sample *samples = malloc(room * sizeof *samples);
    check(samples != NULL, "not enough memory");
    timeBeginPeriod(1);
    double start = now(), stopped = 0;
    DWORD round = 0;
    srand(1);
    for (double next = start; now() - start < seconds; round++) {
        for (int i = 0; i < busy && count < room; i++) {
            DWORD words = 0;
            double before = now();
            if (!look(&threads[i], stack, &words)) continue;
            stopped += now() - before;
            Sample *sample = &samples[count++];
            *sample = (Sample){.round = round, .thread = threads[i].id, .eip = threads[i].eip};
            for (DWORD w = 0, n = 0; w < words && n < CALLERS; w++)
                if (in_a_module(stack[w])) sample->callers[n++] = stack[w];
        }
        /* Not evenly, so that it doesn't keep step with the frames. */
        next += (0.5 + (double)rand() / RAND_MAX) / rate;
        double left = next - now();
        if (left > 0) Sleep((DWORD)(left * 1000 + 0.5));
        else next = now();
    }
    double took = now() - start;
    for (size_t i = 0; i < count; i++) {
        printf("%lx %lx %lx", samples[i].round, samples[i].thread, samples[i].eip);
        for (int n = 0; n < CALLERS && samples[i].callers[n]; n++) printf(" %lx", samples[i].callers[n]);
        putchar('\n');
    }
    /* How long each look kept a thread: the price of this program. */
    printf("done %lu rounds, %d threads, %.1f s, %.1f us for each look\n", round, busy, took, count ? stopped / count * 1e6 : 0);
    fflush(stdout);
    return 0;
}
