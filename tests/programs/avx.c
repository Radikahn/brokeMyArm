/* Says whether a Windows program sees that the processor has AVX, and checks that AVX's
   registers keep their values while the program is interrupted: by exceptions of its own,
   and by a thread that suspends the others and reads and writes their registers, which is
   what a garbage collector does.

   avx.exe [SECONDS] */
#include <stdio.h>
#include <stdlib.h>
#include <windows.h>

enum { THREADS = 6 };
static volatile LONG rounds, exceptions, wrong;
static volatile BOOL faults, stop;

static LONG CALLBACK skip_breakpoint(EXCEPTION_POINTERS *info)
{
    if (info->ExceptionRecord->ExceptionCode != EXCEPTION_BREAKPOINT) return EXCEPTION_CONTINUE_SEARCH;
#ifdef _WIN64
    info->ContextRecord->Rip++;
#else
    info->ContextRecord->Eip++;
#endif
    InterlockedIncrement(&exceptions);
    return EXCEPTION_CONTINUE_EXECUTION;
}

/* Keeps eight numbers in one register, for as long as the loop or the exception takes. */
static void check(int seed, BOOL fault)
{
    int in[8], out[8];
    for (int i = 0; i < 8; i++) in[i] = seed * 1000 + i;
    if (fault)
        __asm__ volatile("vmovdqu %1, %%ymm6\n int3\n vmovdqu %%ymm6, %0" : "=m"(out) : "m"(in) : "xmm6", "memory");
    else
        __asm__ volatile("vmovdqu %1, %%ymm6\n movl $200000, %%ecx\n 1: vpaddd %%ymm6, %%ymm6, %%ymm5\n vpsubd %%ymm6, %%ymm5, %%ymm6\n"
                         "decl %%ecx\n jnz 1b\n vmovdqu %%ymm6, %0" : "=m"(out) : "m"(in) : "ecx", "xmm5", "xmm6", "memory");
    if (memcmp(in, out, sizeof(in))) InterlockedIncrement(&wrong);
    InterlockedIncrement(&rounds);
}

static DWORD WINAPI worker(void *arg)
{
    for (int seed = (int)(INT_PTR)arg; !stop; seed++) check(seed, faults);
    return 0;
}

static BOOL run(const char *what, DWORD milliseconds, BOOL suspends)
{
    HANDLE threads[THREADS];
    DWORD end = GetTickCount() + milliseconds, n = 0, code;
    int lost = 0;
    rounds = exceptions = wrong = 0;
    stop = FALSE;
    faults = !suspends;
    for (int i = 0; i < THREADS; i++) threads[i] = CreateThread(NULL, 0, worker, (void *)(INT_PTR)(i * 100000 + 1), 0, NULL);
    while (GetTickCount() < end) {
        CONTEXT context = {.ContextFlags = CONTEXT_FULL | CONTEXT_FLOATING_POINT};
        HANDLE thread = threads[n++ % THREADS];
        if (!suspends) { Sleep(10); continue; }
        SuspendThread(thread);
        if (GetThreadContext(thread, &context) && n % 3 == 0) SetThreadContext(thread, &context);
        ResumeThread(thread);
    }
    stop = TRUE;
    WaitForMultipleObjects(THREADS, threads, TRUE, 10000);
    for (int i = 0; i < THREADS; i++) if (!GetExitCodeThread(threads[i], &code) || code) lost++;
    printf("%s: %ld rounds, %ld exceptions, %lu suspends, %ld wrong values, %d lost threads\n",
           what, rounds, exceptions, suspends ? n : 0, wrong, lost);
    fflush(stdout);
    return !wrong && !lost;
}

int main(int argc, char **argv)
{
    DWORD milliseconds = 1000 * (argc > 1 ? atoi(argv[1]) : 3);
    BOOL kept;
    printf("avx %d avx2 %d\n", IsProcessorFeaturePresent(39), IsProcessorFeaturePresent(40));
    fflush(stdout);
    AddVectoredExceptionHandler(1, skip_breakpoint);
    kept = run("exceptions", milliseconds, FALSE);
    kept &= run("suspends", milliseconds, TRUE);
    return !kept;
}
