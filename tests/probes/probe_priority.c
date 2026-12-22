/* Checks that threads with a low priority still run at full speed and wake up in time.
 *
 * On Windows a priority only decides which thread goes first. On macOS a low one can
 * also mean slow cores and late timers. Need for Speed: Hot Pursuit Remastered mixes
 * all of its sound in a thread with THREAD_PRIORITY_IDLE, 256 samples at a time. With
 * upstream Wine that thread did a quarter of its work: the sound repeated, the game
 * stuttered while it waited for it, and it froze or crashed in its sound settings.
 *
 * Each thread here works like that one: a short piece of work, then a short sleep. The
 * test compares the middle one of many tries, because other programs may be busy too.
 */
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>

#define TRIES 200

static const struct { int priority; const char *name; } threads[] = {
    { THREAD_PRIORITY_NORMAL, "normal" }, { THREAD_PRIORITY_BELOW_NORMAL, "below normal" },
    { THREAD_PRIORITY_LOWEST, "lowest" }, { THREAD_PRIORITY_IDLE, "idle" },
};
static double work[TRIES], late[TRIES];
static volatile double sink;

static double now(void) /* in milliseconds */
{
    LARGE_INTEGER count, frequency;
    QueryPerformanceCounter(&count);
    QueryPerformanceFrequency(&frequency);
    return count.QuadPart * 1000.0 / frequency.QuadPart;
}

static int compare(const void *a, const void *b)
{
    double x = *(const double *)a, y = *(const double *)b;
    return (x > y) - (x < y);
}

static DWORD WINAPI run(void *arg)
{
    double value = 1, start;
    int i, j;

    if (!SetThreadPriority(GetCurrentThread(), *(const int *)arg)) return 1;
    for (i = 0; i < TRIES; i++) {
        start = now();
        for (j = 0; j < 200000; j++) value = value * 1.0000001 + 0.000001;
        work[i] = now() - start;
        start = now();
        Sleep(5);
        late[i] = now() - start - 5;
    }
    sink = value;
    qsort(work, TRIES, sizeof(work[0]), compare);
    qsort(late, TRIES, sizeof(late[0]), compare);
    return 0;
}

int main(void)
{
    double normal_work = 0, normal_late = 0;
    int i, failed = 0;

    timeBeginPeriod(1);
    for (i = 0; i < sizeof(threads) / sizeof(threads[0]); i++) {
        HANDLE thread = CreateThread(NULL, 0, run, (void *)&threads[i].priority, 0, NULL);
        DWORD status = 1;

        WaitForSingleObject(thread, INFINITE);
        GetExitCodeThread(thread, &status);
        if (status) { printf("FAIL SetThreadPriority(%d)\n", threads[i].priority); return 1; }
        printf("%-12s  works for %.2f ms, wakes up %.1f ms late\n", threads[i].name, work[TRIES / 2], late[TRIES / 2]);
        if (!i) { normal_work = work[TRIES / 2]; normal_late = late[TRIES / 2]; }
        if (work[TRIES / 2] > normal_work * 4 || late[TRIES / 2] > normal_late + 5) failed = 1;
    }
    if (failed) { printf("FAIL threads with a low priority are slow or late\n"); return 1; }
    printf("PASS threads with a low priority run at full speed and wake up in time\n");
    return 0;
}
