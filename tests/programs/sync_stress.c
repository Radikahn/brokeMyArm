/* Tries to make threads that wait for each other lose a wake-up, take something twice
 * or stay stuck. For Wine's fast sync (msync), but right on any Windows.
 *
 *   sync_stress.exe NAME...           short tests, "all" for all of them
 *   sync_stress.exe soak SECONDS      everything at once, for as long as you like
 *   sync_stress.exe watches           a program that waits for news of another one, until
 *                                     somebody kills it: for tests/sync-test.sh
 *
 * Prints "ok NAME: what happened" or "FAIL NAME: why", and exits with 1 if one failed.
 * A test that hangs says so after its time limit, and ends the program. */
#define _WIN32_WINNT 0x0a00
#include <windows.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>

static int failed;
static char program[MAX_PATH];
static const char *current = "start";

static void say(const char *what, const char *format, va_list args)
{
    char text[600];
    vsnprintf(text, sizeof text, format, args);
    printf("%s %s: %s\n", what, current, text);
    fflush(stdout);
}
static void ok(const char *format, ...) { va_list a; va_start(a, format); say("ok  ", format, a); va_end(a); }
static void fail(const char *format, ...) { va_list a; va_start(a, format); say("FAIL", format, a); va_end(a); failed = 1; }

/* Ends the program when a test takes longer than it may. */
static LONG64 deadline;
static DWORD WINAPI watchdog(void *arg)
{
    for (;;) {
        Sleep(250);
        LONG64 at = InterlockedCompareExchange64(&deadline, 0, 0);
        if (at && (LONG64)GetTickCount64() > at) { fail("hangs"); TerminateProcess(GetCurrentProcess(), 2); }
    }
}
static void limit(int seconds) { InterlockedExchange64(&deadline, seconds ? (LONG64)GetTickCount64() + seconds * 1000 : 0); }

static double now_ms(void)
{
    static LARGE_INTEGER f;
    LARGE_INTEGER t;
    if (!f.QuadPart) QueryPerformanceFrequency(&f);
    QueryPerformanceCounter(&t);
    return t.QuadPart * 1000.0 / f.QuadPart;
}
static HANDLE start(LPTHREAD_START_ROUTINE run, void *arg)
{
    HANDLE thread = CreateThread(NULL, 65536, run, arg, STACK_SIZE_PARAM_IS_A_RESERVATION, NULL);
    if (!thread) { fail("no thread: error %lu", GetLastError()); TerminateProcess(GetCurrentProcess(), 1); }
    return thread;
}
static void finish(HANDLE thread) { WaitForSingleObject(thread, INFINITE); CloseHandle(thread); }
static HANDLE child(const char *arguments)
{
    STARTUPINFOA si = { sizeof si };
    PROCESS_INFORMATION pi;
    char line[MAX_PATH + 100];
    snprintf(line, sizeof line, "\"%s\" %s", program, arguments);
    if (!CreateProcessA(NULL, line, NULL, NULL, TRUE, 0, NULL, NULL, &si, &pi)) { fail("no child process: %lu", GetLastError()); return NULL; }
    CloseHandle(pi.hThread);
    return pi.hProcess;
}
static unsigned next_random(unsigned *seed) { *seed = *seed * 1664525 + 1013904223; return *seed >> 8; }

/* --- A wait for all objects that has to give some back --------------------------- */

static volatile LONG stop, passed;
static HANDLE shared_object, second;
static int shared_kind; /* 0 a semaphore, 1 a mutex, 2 an event */

static void give_back(void)
{
    if (shared_kind == 0) ReleaseSemaphore(shared_object, 1, NULL);
    else if (shared_kind == 1) ReleaseMutex(shared_object);
    else SetEvent(shared_object);
}

/* Makes the second object come and go, so that the wait for both often finds it gone. */
static DWORD WINAPI flicker(void *arg)
{
    while (!stop) { SetEvent(second); for (volatile int i = 0; i < 30; i++) {} WaitForSingleObject(second, 0); }
    return 0;
}

static DWORD WINAPI single_waiter(void *arg)
{
    while (!stop) {
        if (WaitForSingleObject(shared_object, INFINITE)) return 1;
        InterlockedIncrement(&passed);
        give_back();
    }
    return 0;
}

/* A thread that waits for one object mustn't sleep on after another thread's wait for
 * two of them took that object for a moment. */
static void put_back(void)
{
    static const char *kinds[] = { "semaphore", "mutex", "event" };
    for (shared_kind = 0; shared_kind < 3; shared_kind++) {
        HANDLE both[2], threads[2];
        LONG took = 0, tried = 0, stuck = 0;
        shared_object = shared_kind == 0 ? CreateSemaphoreA(NULL, 1, 1, NULL) : shared_kind == 1 ? CreateMutexA(NULL, FALSE, NULL) : CreateEventA(NULL, FALSE, TRUE, NULL);
        second = CreateEventA(NULL, FALSE, FALSE, NULL);
        both[0] = shared_object; both[1] = second;
        stop = passed = 0;
        limit(60);
        threads[0] = start(single_waiter, NULL);
        threads[1] = start(flicker, NULL);
        for (double end = now_ms() + 4000; now_ms() < end && !stuck; tried++) {
            LONG before = passed;
            if (WaitForMultipleObjects(2, both, TRUE, 0) == WAIT_OBJECT_0) { took++; give_back(); }
            /* Now nobody but the waiter uses the object, so the waiter has to go on. */
            for (int i = 0; i < 2000 && passed == before; i++) YieldProcessor();
            for (int i = 0; i < 2000 && passed == before; i++) Sleep(1);
            stuck = passed == before;
        }
        if (stuck) { fail("%s: a waiting thread slept on, after %ld waits", kinds[shared_kind], tried); stop = 1; give_back(); }
        else ok("%s: %ld waits for two objects, %ld got both, %ld for one", kinds[shared_kind], tried, took, passed);
        stop = 1;
        finish(threads[0]); finish(threads[1]);
        CloseHandle(shared_object); CloseHandle(second);
        limit(0);
        if (stuck) return;
    }
}

static DWORD WINAPI mutex_thief(void *arg)
{
    while (!stop)
        if (WaitForSingleObject(shared_object, 0) == WAIT_OBJECT_0) { InterlockedIncrement(&passed); ReleaseMutex(shared_object); }
    return 0;
}

/* A mutex that the thread already owned stays its own when a wait for it and something
 * else has to give up. Also described in github.com/jdrly/gw2-on-mac, ticket 44. */
static void owned(void)
{
    HANDLE both[2], threads[2];
    LONG tried = 0, lost = 0, extra = 0;
    limit(60);
    shared_object = CreateMutexA(NULL, TRUE, NULL);
    second = CreateEventA(NULL, FALSE, FALSE, NULL);
    both[0] = shared_object; both[1] = second;
    stop = passed = 0;
    threads[0] = start(mutex_thief, NULL);
    threads[1] = start(flicker, NULL);
    for (double end = now_ms() + 4000; now_ms() < end && !passed && !lost; tried++)
        if (WaitForMultipleObjects(2, both, TRUE, 1) == WAIT_OBJECT_0 && ++extra && !ReleaseMutex(shared_object)) lost = 1;
    if (passed || lost) fail("another thread got a mutex that was taken, after %ld waits", tried);
    else ok("%ld waits, %ld got both", tried, extra);
    stop = 1;
    finish(threads[0]); finish(threads[1]);
    CloseHandle(shared_object); CloseHandle(second);
    limit(0);
}

/* --- Owners that die -------------------------------------------------------------- */

static DWORD WINAPI take_and_exit(void *mutex) { return WaitForSingleObject(mutex, 1000); }

static void abandoned(void)
{
    HANDLE objects[2] = { NULL, CreateEventA(NULL, TRUE, TRUE, NULL) }, never = CreateEventA(NULL, TRUE, FALSE, NULL);
    DWORD got;
    double begin;
    limit(60);
    for (int all = 0; all < 2; all++) {
        objects[0] = CreateMutexA(NULL, FALSE, NULL);
        finish(start(take_and_exit, objects[0]));
        got = WaitForMultipleObjects(2, objects, all, 2000);
        if (got != WAIT_ABANDONED_0) fail("a wait for %s of a mutex and an event returned %#lx", all ? "both" : "one", got);
        CloseHandle(objects[0]);
    }
    /* The time limit counts with an abandoned mutex too. */
    objects[0] = CreateMutexA(NULL, FALSE, NULL);
    finish(start(take_and_exit, objects[0]));
    CloseHandle(objects[1]);
    objects[1] = never;
    begin = now_ms();
    got = WaitForMultipleObjects(2, objects, TRUE, 100);
    if (got != WAIT_TIMEOUT) fail("a wait with a limit returned %#lx", got);
    if (now_ms() - begin > 2000) fail("a wait with a limit of 100 ms took %.0f ms", now_ms() - begin);
    if (!failed) ok("mutexes of threads that ended");
    CloseHandle(objects[0]); CloseHandle(never);
    limit(0);
}

/* The child takes both mutexes and gets killed, in the middle of waiting for more. */
static int hold(const char *name)
{
    char text[100];
    HANDLE mutex[2], ready, two[2];
    snprintf(text, sizeof text, "%s-a", name); mutex[0] = OpenMutexA(SYNCHRONIZE | MUTEX_MODIFY_STATE, FALSE, text);
    snprintf(text, sizeof text, "%s-b", name); mutex[1] = OpenMutexA(SYNCHRONIZE | MUTEX_MODIFY_STATE, FALSE, text);
    snprintf(text, sizeof text, "%s-r", name); ready = OpenEventA(EVENT_MODIFY_STATE, FALSE, text);
    if (!mutex[0] || !mutex[1] || !ready) return 3;
    WaitForMultipleObjects(2, mutex, TRUE, INFINITE);
    two[0] = CreateEventA(NULL, FALSE, FALSE, NULL); two[1] = CreateEventA(NULL, FALSE, FALSE, NULL);
    SetEvent(ready);
    for (;;) WaitForMultipleObjects(2, two, FALSE, 1);
}

struct waiter { HANDLE objects[2]; int count, all; DWORD got; };
static DWORD WINAPI wait_for_dead(void *arg)
{
    struct waiter *w = arg;
    w->got = WaitForMultipleObjects(w->count, w->objects, w->all, 20000);
    for (int i = 0; i < 2; i++) ReleaseMutex(w->objects[i]);
    return 0;
}

static void killed(void)
{
    char name[60], text[100], arguments[100];
    int rounds = 25, bad = 0;
    double longest = 0;
    limit(240);
    snprintf(name, sizeof name, "bma-sync-%lu", GetCurrentProcessId());
    for (int round = 0; round < rounds; round++) {
        struct waiter w = { .count = round % 3 ? 2 : 1, .all = round % 3 == 2 };
        HANDLE ready, process, thread;
        double begin;
        snprintf(text, sizeof text, "%s-a", name); w.objects[0] = CreateMutexA(NULL, FALSE, text);
        snprintf(text, sizeof text, "%s-b", name); w.objects[1] = CreateMutexA(NULL, FALSE, text);
        snprintf(text, sizeof text, "%s-r", name); ready = CreateEventA(NULL, FALSE, FALSE, text);
        snprintf(arguments, sizeof arguments, "hold %s", name);
        if (!(process = child(arguments))) return;
        if (WaitForSingleObject(ready, 20000)) { fail("the child didn't start"); return; }
        thread = start(wait_for_dead, &w);
        Sleep(round % 5 * 3);
        begin = now_ms();
        TerminateProcess(process, 9);
        finish(thread);
        if (now_ms() - begin > longest) longest = now_ms() - begin;
        if (w.got - WAIT_ABANDONED_0 > 1) { bad++; fail("round %d: the wait returned %#lx", round, w.got); }
        CloseHandle(process); CloseHandle(ready); CloseHandle(w.objects[0]); CloseHandle(w.objects[1]);
    }
    if (!bad) ok("%d programs killed while they had two mutexes, at most %.0f ms until the next one got them", rounds, longest);
    limit(0);
}

/* Many threads of one program want the same mutex and take it from each other while they
 * are killed. As soon as they are gone, nobody may own it any more. */
enum { CROWD = 24 };
static const char *const crowd_ends[] = { "is killed", "exits", "ends all threads but one", "kills its threads" };
static DWORD WINAPI crowd_run(void *mutex)
{
    for (;;) {
        DWORD got = WaitForSingleObject(mutex, INFINITE);
        if (got != WAIT_OBJECT_0 && got != WAIT_ABANDONED_0) return 1;
        for (volatile int i = 0; i < 2000; i++) {}
        ReleaseMutex(mutex);
    }
}
/* 0 when the mutex can be had, and only the first owner hears that it was abandoned */
static int crowd_left(HANDLE mutex)
{
    DWORD got = WaitForSingleObject(mutex, 3000);
    if (got == WAIT_TIMEOUT) return 1;
    if (got != WAIT_OBJECT_0 && got != WAIT_ABANDONED_0) return 2;
    if (!ReleaseMutex(mutex) || ReleaseMutex(mutex)) return 3;
    if (WaitForSingleObject(mutex, 3000) != WAIT_OBJECT_0) return 4;
    ReleaseMutex(mutex);
    return 0;
}
static int crowd(const char *name, int end)
{
    LONG (WINAPI *terminate)(HANDLE, LONG) = (void *)GetProcAddress(GetModuleHandleA("ntdll.dll"), "NtTerminateProcess");
    char text[100];
    HANDLE mutex, ready, threads[CROWD];
    snprintf(text, sizeof text, "%s-c", name); mutex = OpenMutexA(SYNCHRONIZE | MUTEX_MODIFY_STATE, FALSE, text);
    snprintf(text, sizeof text, "%s-r", name); ready = OpenEventA(EVENT_MODIFY_STATE, FALSE, text);
    if (!mutex || !ready) return 9;
    for (int i = 0; i < CROWD; i++) threads[i] = start(crowd_run, mutex);
    Sleep(20);
    SetEvent(ready);
    if (end == 0) Sleep(INFINITE);
    if (end == 1) ExitProcess(0);
    if (end == 2) terminate(NULL, 0);  /* what ExitProcess does before it unloads the DLLs */
    if (end == 3) for (int i = 0; i < CROWD; i++) TerminateThread(threads[i], 0);
    TerminateProcess(GetCurrentProcess(), crowd_left(mutex));
    return 9;
}

/* A thread that isn't killed takes the mutex too. What it owns must stay its own. */
struct bystander { HANDLE mutex; volatile LONG stop; int taken, lost; };
static DWORD WINAPI bystander_run(void *arg)
{
    struct bystander *b = arg;
    while (!b->stop) {
        DWORD got = WaitForSingleObject(b->mutex, 3000);
        if (got != WAIT_OBJECT_0 && got != WAIT_ABANDONED_0) break;
        b->taken++;
        for (volatile int i = 0; i < 2000; i++) {}
        if (!ReleaseMutex(b->mutex)) b->lost++;
    }
    return 0;
}

static void crowded(void)
{
    char name[60], text[100], arguments[100];
    int rounds = 25;
    limit(900);
    for (int end = 0; end < 4; end++) {
        int bad[5] = { 0 }, all = 0, taken = 0, lost = 0;
        for (int round = 0; round < rounds; round++) {
            struct bystander b = { 0 };
            HANDLE mutex, ready, process, thread;
            DWORD code = 0, left;
            snprintf(name, sizeof name, "bma-crowd-%lu-%d-%d", GetCurrentProcessId(), end, round);
            snprintf(text, sizeof text, "%s-c", name); mutex = CreateMutexA(NULL, FALSE, text);
            snprintf(text, sizeof text, "%s-r", name); ready = CreateEventA(NULL, FALSE, FALSE, text);
            snprintf(arguments, sizeof arguments, "crowd-%d %s", end, name);
            if (!(process = child(arguments))) return;
            if (WaitForSingleObject(ready, 20000)) { fail("the child didn't start"); return; }
            b.mutex = mutex;
            thread = start(bystander_run, &b);
            Sleep(round % 5);
            if (end == 0) TerminateProcess(process, 0);
            if (WaitForSingleObject(process, 20000)) { fail("the child didn't end"); return; }
            b.stop = 1;
            finish(thread);
            taken += b.taken;
            lost += b.lost;
            GetExitCodeProcess(process, &code);
            if (!(left = code)) left = crowd_left(mutex);
            if (left > 4) { fail("the child said %lu", left); return; }
            if (left) { bad[left]++; all++; }
            CloseHandle(process); CloseHandle(ready); CloseHandle(mutex);
        }
        if (all) fail("a program %s while %d threads want a mutex: %d of %d times it stayed with a dead one, wrong result %d, owned twice %d, not free the second time %d",
                      crowd_ends[end], CROWD, bad[1], rounds, bad[2], bad[3], bad[4]);
        if (lost) fail("a program %s: %d of %d times another program lost the mutex while it owned it", crowd_ends[end], lost, taken);
        if (!all && !lost) ok("a program %s while %d threads want a mutex, %d times, another got it %d times", crowd_ends[end], CROWD, rounds, taken);
    }
    limit(0);
}

/* --- Tens of thousands of objects -------------------------------------------------- */

enum { MANY = 60000 };
static HANDLE many[MANY];

static void objects(void)
{
    unsigned seed = 7;
    int waits = 0;
    double begin = now_ms();
    HANDLE semaphore = CreateSemaphoreA(NULL, 1, 5, NULL);
    limit(300);
    if (ReleaseSemaphore(semaphore, -1, NULL) || ReleaseSemaphore(semaphore, 5, NULL)) fail("a semaphore took more than its limit, or less than nothing");
    if (WaitForSingleObject(semaphore, 0) != WAIT_OBJECT_0 || WaitForSingleObject(semaphore, 0) != WAIT_TIMEOUT) fail("a refused release changed the semaphore");
    CloseHandle(semaphore);
    for (int round = 0; round < 3; round++) {
        for (int i = 0; i < MANY; i++) {
            many[i] = i % 3 == 0 ? CreateEventA(NULL, FALSE, FALSE, NULL) : i % 3 == 1 ? CreateSemaphoreA(NULL, 0, 5, NULL) : CreateMutexA(NULL, TRUE, NULL);
            if (!many[i]) { fail("object %d: error %lu", i, GetLastError()); limit(0); return; }
        }
        for (int i = 0; i < 20000; i++, waits++) {
            HANDLE set[64];
            DWORD wanted = next_random(&seed) % 64, got;
            int first = next_random(&seed) % (MANY / 3 - 64) * 3;
            for (int k = 0; k < 64; k++) set[k] = many[first + k * 3 + (k & 1)];
            if (wanted & 1) ReleaseSemaphore(set[wanted], 1, NULL); else SetEvent(set[wanted]);
            got = WaitForMultipleObjects(64, set, FALSE, 0);
            if (got != wanted) { fail("round %d: object %lu was ready, but the wait returned %#lx", round, wanted, got); limit(0); return; }
        }
        for (int i = 0; i < MANY; i++) {
            DWORD got = WaitForSingleObject(many[i], 0), wanted = i % 3 == 2 ? WAIT_OBJECT_0 : WAIT_TIMEOUT;
            if (got != wanted) { fail("object %d of a new set returned %#lx", i, got); limit(0); return; }
        }
        for (int i = 0; i < MANY; i++) if (!CloseHandle(many[(i * 7) % MANY])) { fail("closing: error %lu", GetLastError()); limit(0); return; }
    }
    ok("3 times %d objects, %d waits for 64 of them, %.1f s", MANY, waits, (now_ms() - begin) / 1000);
    limit(0);
}

/* --- Threads that are suspended or killed while they wait --------------------------- */

enum { SLEEPERS = 12 };
static HANDLE wake[SLEEPERS][3];
static volatile LONG woken[SLEEPERS];
static void CALLBACK apc(ULONG_PTR i) { InterlockedIncrement(&woken[i]); }

/* Four ways to wait: one object, one of three, one with APCs, and only APCs. */
static DWORD WINAPI sleeper(void *arg)
{
    int i = (int)(INT_PTR)arg;
    while (!stop) {
        DWORD got;
        switch (i % 4) {
        case 0: got = WaitForSingleObject(wake[i][0], INFINITE); break;
        case 1: got = WaitForMultipleObjects(3, wake[i], FALSE, INFINITE); break;
        case 2: got = WaitForMultipleObjectsEx(3, wake[i], FALSE, INFINITE, TRUE); break;
        default: got = SleepEx(INFINITE, TRUE); break;
        }
        if (got <= 2 && i % 4 != 3) InterlockedIncrement(&woken[i]);
    }
    return 0;
}

static void suspended(void)
{
    HANDLE threads[SLEEPERS];
    unsigned seed = 3;
    LONG sent[SLEEPERS] = { 0 }, total = 0;
    double longest = 0;
    limit(120);
    stop = 0;
    for (int i = 0; i < SLEEPERS; i++) {
        woken[i] = 0;
        for (int k = 0; k < 3; k++) wake[i][k] = CreateEventA(NULL, FALSE, FALSE, NULL);
        threads[i] = start(sleeper, (void *)(INT_PTR)i);
    }
    for (double end = now_ms() + 8000; now_ms() < end;) {
        int i = next_random(&seed) % SLEEPERS, when = next_random(&seed) % 3, use_apc = i % 4 == 3 || (i % 4 == 2 && next_random(&seed) & 1);
        CONTEXT context = { .ContextFlags = CONTEXT_FULL };
        double begin;
        if (when) { SuspendThread(threads[i]); GetThreadContext(threads[i], &context); }
        if (when == 1) ResumeThread(threads[i]);
        if (use_apc) QueueUserAPC(apc, threads[i], i); else SetEvent(wake[i][i % 4 ? next_random(&seed) % 3 : 0]);
        if (when == 2) ResumeThread(threads[i]);
        sent[i]++; total++;
        begin = now_ms();
        while (woken[i] < sent[i] && now_ms() - begin < 5000) YieldProcessor();
        if (woken[i] != sent[i]) { fail("thread %d was woken %ld times, but noticed %ld", i, sent[i], woken[i]); break; }
        if (now_ms() - begin > longest) longest = now_ms() - begin;
    }
    if (!failed) ok("%ld wake-ups of suspended threads, the slowest took %.1f ms", total, longest);
    stop = 1;
    for (int i = 0; i < SLEEPERS; i++) { QueueUserAPC(apc, threads[i], i); SetEvent(wake[i][0]); }
    for (int i = 0; i < SLEEPERS; i++) { finish(threads[i]); for (int k = 0; k < 3; k++) CloseHandle(wake[i][k]); }
    limit(0);
}

/* A thread that is killed while it starts can leave the lock for loading DLLs taken, on
 * Windows too, so they say when they have started. */
/* Wine keeps the stack of a killed thread, so a 32-bit program can't kill many thousands. */
enum { MOST_KILLED = 800 };
struct victims { HANDLE set[3]; volatile LONG started; };
static DWORD WINAPI endless(void *arg)
{
    struct victims *victims = arg;
    HANDLE *set = victims->set;
    InterlockedIncrement(&victims->started);
    for (;;) WaitForMultipleObjectsEx(3, set, FALSE, INFINITE, TRUE);
}

/* The objects still have to work after threads were killed in the middle of a wait. */
static void terminated(void)
{
    struct victims victims;
    HANDLE *set = victims.set, threads[4];
    int rounds = 0;
    limit(120);
    for (int k = 0; k < 3; k++) set[k] = CreateEventA(NULL, FALSE, FALSE, NULL);
    for (double end = now_ms() + 5000; now_ms() < end && !failed && rounds < MOST_KILLED / 4; rounds++) {
        victims.started = 0;
        for (int i = 0; i < 4; i++) threads[i] = start(endless, &victims);
        while (victims.started < 4) Sleep(0);
        if (rounds & 1) Sleep(1);
        for (int k = 0; k < 3; k++) SetEvent(set[k]);
        for (int i = 0; i < 4; i++) TerminateThread(threads[i], 0);
        for (int i = 0; i < 4; i++) if (WaitForSingleObject(threads[i], 5000)) fail("a killed thread didn't end"); else CloseHandle(threads[i]);
        for (int k = 0; k < 3; k++) WaitForSingleObject(set[k], 0);
        SetEvent(set[rounds % 3]);
        if (WaitForMultipleObjects(3, set, FALSE, 5000) != (DWORD)(rounds % 3)) fail("an event got lost after %d rounds", rounds);
    }
    if (!failed) ok("%d times four threads killed while they waited", rounds);
    for (int k = 0; k < 3; k++) CloseHandle(set[k]);
    limit(0);
}

/* A killed thread that had waited with APCs for several objects mustn't disturb the wait
 * of another thread on an object that was created just after it. */
static HANDLE never[2];
static DWORD WINAPI alert_victim(void *started)
{
    InterlockedExchange(started, 1);
    for (;;) WaitForMultipleObjectsEx(2, never, FALSE, INFINITE, TRUE);
}
static DWORD WINAPI alert_killer(void *killed_count)
{
    for (int i = 0; i < MOST_KILLED / 2 && !stop && !failed; i++) {
        volatile LONG started = 0;
        HANDLE thread = start(alert_victim, (void *)&started);
        while (!started) Sleep(0);
        Sleep(1);
        /* So that it is slow to notice that it was killed. */
        SetThreadPriority(thread, THREAD_PRIORITY_IDLE);
        TerminateThread(thread, 0);
        CloseHandle(thread);
        InterlockedIncrement(killed_count);
        Sleep(2);
    }
    return 0;
}
static DWORD WINAPI set_later(void *event)
{
    Sleep(2);
    SetEvent(event);
    return 0;
}
static DWORD WINAPI alert_wanter(void *arg)
{
    while (!stop && !failed) {
        HANDLE two[2] = { CreateEventA(NULL, FALSE, FALSE, NULL), CreateEventA(NULL, FALSE, FALSE, NULL) };
        int k = passed & 1;
        if (!QueueUserWorkItem(set_later, two[k], WT_EXECUTELONGFUNCTION)) fail("no work item: %lu", GetLastError());
        DWORD got = WaitForMultipleObjects(2, two, FALSE, 5000);
        if (got != WAIT_OBJECT_0 + k) fail("a wait for two objects missed a set event (%#lx) after %ld waits", got, passed);
        InterlockedIncrement(&passed);
        CloseHandle(two[0]); CloseHandle(two[1]);
    }
    return 0;
}
static DWORD WINAPI busy(void *arg) { while (!stop) {} return 0; }
static void alerts(void)
{
    enum { WANTERS = 8 };
    HANDLE killer, wanters[WANTERS], spinners[64];
    volatile LONG killed_count = 0;
    SYSTEM_INFO info;
    GetSystemInfo(&info);
    int cores = info.dwNumberOfProcessors < 64 ? info.dwNumberOfProcessors : 64;
    limit(90);
    stop = 0; passed = 0;
    for (int i = 0; i < 2; i++) never[i] = CreateEventA(NULL, TRUE, FALSE, NULL);
    for (int i = 0; i < cores; i++) spinners[i] = start(busy, NULL);
    killer = start(alert_killer, (void *)&killed_count);
    for (int i = 0; i < WANTERS; i++) wanters[i] = start(alert_wanter, NULL);
    for (double end = now_ms() + 10000; now_ms() < end && !failed; ) Sleep(50);
    stop = 1;
    finish(killer);
    for (int i = 0; i < WANTERS; i++) finish(wanters[i]);
    for (int i = 0; i < cores; i++) finish(spinners[i]);
    if (!failed) ok("%ld waits for two objects beside %ld killed threads", passed, killed_count);
    for (int i = 0; i < 2; i++) CloseHandle(never[i]);
    limit(0);
}

/* --- How long waits with a limit take ----------------------------------------------- */

static void limits(void)
{
    static const int wanted[] = { 1, 5, 16, 50 };
    HANDLE two[2] = { CreateEventA(NULL, FALSE, FALSE, NULL), CreateEventA(NULL, FALSE, FALSE, NULL) };
    char text[300] = "";
    limit(120);
    timeBeginPeriod(1);
    for (int count = 1; count <= 2; count++)
        for (int i = 0; i < 4; i++) {
            double sum = 0, least = 1e9;
            int times = 400 / wanted[i] + 10;
            for (int k = 0; k < times; k++) {
                double begin = now_ms(), took;
                DWORD got = WaitForMultipleObjects(count, two, FALSE, wanted[i]);
                took = now_ms() - begin;
                if (got != WAIT_TIMEOUT) fail("a wait returned %#lx", got);
                if (took < least) least = took;
                sum += took;
            }
            if (least < wanted[i] - 0.5) fail("%d ms ended after %.2f ms", wanted[i], least);
            snprintf(text + strlen(text), sizeof text - strlen(text), "%s%d: %.2f", i ? ", " : count == 1 ? "one object " : "; two objects ", wanted[i], sum / times);
        }
    ok("ms on average: %s", text);
    CloseHandle(two[0]); CloseHandle(two[1]);
    limit(0);
}

/* --- Two programs -------------------------------------------------------------------- */

static void named(HANDLE pair[2], const char *name)
{
    char text[100];
    for (int k = 0; k < 2; k++) { snprintf(text, sizeof text, "%s-%d", name, k); pair[k] = CreateEventA(NULL, FALSE, FALSE, text); }
}
static int echo(const char *name)
{
    HANDLE pair[2];
    named(pair, name);
    while (WaitForSingleObject(pair[0], 30000) == WAIT_OBJECT_0) SetEvent(pair[1]);
    return 0;
}
/* As launchers do: another program in a job, and a thread that waits to hear of its end. */
static int watches(void)
{
    HANDLE port = CreateIoCompletionPort(INVALID_HANDLE_VALUE, NULL, 0, 0), job = CreateJobObjectA(NULL, NULL), other = child("sleeps");
    JOBOBJECT_ASSOCIATE_COMPLETION_PORT news = { NULL, port };
    if (!SetInformationJobObject(job, JobObjectAssociateCompletionPortInformation, &news, sizeof news) || !AssignProcessToJobObject(job, other)) return 3;
    puts("RUNNING");
    fflush(stdout);
    for (;;) { DWORD what; ULONG_PTR key; OVERLAPPED *who; GetQueuedCompletionStatus(port, &what, &key, &who, INFINITE); }
}
static void processes(void)
{
    char name[60], arguments[100];
    HANDLE pair[2], process;
    LONG rounds = 0;
    double begin;
    limit(60);
    snprintf(name, sizeof name, "bma-echo-%lu", GetCurrentProcessId());
    named(pair, name);
    snprintf(arguments, sizeof arguments, "echo %s", name);
    if (!(process = child(arguments))) return;
    SetEvent(pair[0]);
    if (WaitForSingleObject(pair[1], 20000)) { fail("no answer"); return; }
    for (begin = now_ms(); now_ms() - begin < 3000; rounds++) {
        SetEvent(pair[0]);
        if (WaitForSingleObject(pair[1], 5000)) { fail("no answer after %ld rounds", rounds); break; }
    }
    if (!failed) ok("%.0f round trips a second", rounds / 3.0);
    TerminateProcess(process, 0);
    CloseHandle(process); CloseHandle(pair[0]); CloseHandle(pair[1]);
    limit(0);
}

/* --- Everything at once --------------------------------------------------------------- */

enum { RING = 6, PAIRS = 3, PICKERS = 4, LOCKERS = 5, PHILOSOPHERS = 5, WORKERS = RING + 2 * PAIRS + 2 * PICKERS + LOCKERS + PHILOSOPHERS + 3 };
struct worker { const char *name; LPTHREAD_START_ROUTINE run; int index; HANDLE thread; volatile LONG done; LONG seen; double since; };
static struct worker workers[WORKERS];
static volatile LONG protected_value, protected_wanted;
static HANDLE ring[RING], full[PAIRS], empty[PAIRS], pick[PICKERS][4], picked[PICKERS], lock, forks[PHILOSOPHERS], partner[2];
#define ME struct worker *me = arg; int i = me->index; unsigned seed = i * 77 + 5; (void)i; (void)seed
#define NEXT InterlockedIncrement(&me->done)

static DWORD WINAPI ring_run(void *arg) { ME; while (!stop) { WaitForSingleObject(ring[i], INFINITE); NEXT; SetEvent(ring[(i + 1) % RING]); } return 0; }
static DWORD WINAPI producer_run(void *arg) { ME; while (!stop) { WaitForSingleObject(empty[i], INFINITE); NEXT; ReleaseSemaphore(full[i], 1, NULL); } return 0; }
static DWORD WINAPI consumer_run(void *arg) { ME; while (!stop) { WaitForSingleObjectEx(full[i], INFINITE, TRUE); NEXT; ReleaseSemaphore(empty[i], 1, NULL); } return 0; }
static DWORD WINAPI setter_run(void *arg)
{
    ME;
    while (!stop) { SetEvent(pick[i][next_random(&seed) % 4]); WaitForSingleObject(picked[i], INFINITE); NEXT; }
    return 0;
}
static DWORD WINAPI picker_run(void *arg)
{
    ME;
    while (!stop) {
        DWORD got = WaitForMultipleObjectsEx(4, pick[i], FALSE, i & 1 ? 3 : INFINITE, i & 2);
        if (got < 4) { NEXT; SetEvent(picked[i]); }
    }
    return 0;
}
static DWORD WINAPI locker_run(void *arg)
{
    ME;
    while (!stop) {
        WaitForSingleObject(lock, INFINITE);
        LONG value = protected_value;
        for (volatile int k = 0; k < (int)(next_random(&seed) % 200); k++) {}
        protected_value = value + 1;
        ReleaseMutex(lock);
        InterlockedIncrement(&protected_wanted);
        NEXT;
        if (next_random(&seed) % 64 == 0) Sleep(1);
    }
    return 0;
}
static DWORD WINAPI philosopher_run(void *arg)
{
    ME;
    HANDLE two[2] = { forks[i], forks[(i + 1) % PHILOSOPHERS] };
    while (!stop) {
        WaitForMultipleObjects(2, two, TRUE, INFINITE);
        NEXT;
        for (volatile int k = 0; k < 300; k++) {}
        ReleaseSemaphore(two[0], 1, NULL); ReleaseSemaphore(two[1], 1, NULL);
        for (volatile int k = 0; k < 300; k++) {}
    }
    return 0;
}
static DWORD WINAPI partner_run(void *arg) { ME; while (!stop) { SetEvent(partner[0]); WaitForSingleObject(partner[1], INFINITE); NEXT; } return 0; }
static DWORD WINAPI killer_run(void *arg)
{
    ME;
    struct victims victims;
    HANDLE *set = victims.set;
    for (int k = 0; k < 3; k++) set[k] = CreateEventA(NULL, FALSE, FALSE, NULL);
    while (!stop) {
        HANDLE mutex = CreateMutexA(NULL, FALSE, NULL), taker = start(take_and_exit, mutex), thread = NULL;
        Sleep(next_random(&seed) % 5);
        if (me->done < MOST_KILLED) {
            victims.started = 0;
            thread = start(endless, &victims);
            while (!victims.started) Sleep(0);
            Sleep(next_random(&seed) % 5);
            SetEvent(set[0]);
            TerminateThread(thread, 0);
            WaitForSingleObject(thread, INFINITE);
            CloseHandle(thread);
        }
        if (WaitForSingleObject(taker, INFINITE) || WaitForSingleObject(mutex, INFINITE) != WAIT_ABANDONED) fail("a mutex wasn't abandoned");
        CloseHandle(taker); CloseHandle(mutex);
        NEXT;
    }
    return 0;
}
static DWORD WINAPI suspender_run(void *arg)
{
    ME;
    while (!stop) {
        HANDLE thread = workers[next_random(&seed) % (WORKERS - 1)].thread;
        if (SuspendThread(thread) != (DWORD)-1) {
            CONTEXT context = { .ContextFlags = CONTEXT_FULL };
            GetThreadContext(thread, &context);
            if (next_random(&seed) % 8 == 0) Sleep(1);
            ResumeThread(thread);
        }
        NEXT;
        Sleep(next_random(&seed) % 4);
    }
    return 0;
}

static void add(int *count, const char *name, LPTHREAD_START_ROUTINE run, int index) { workers[*count].name = name; workers[*count].run = run; workers[(*count)++].index = index; }

static void soak(int seconds)
{
    char name[60], arguments[100];
    int count = 0;
    HANDLE process;
    double begin, longest = 0, report = 0;
    const char *slowest = "";
    stop = 0;
    for (int i = 0; i < RING; i++) { ring[i] = CreateEventA(NULL, FALSE, i % 3 == 0, NULL); add(&count, "ring", ring_run, i); }
    for (int i = 0; i < PAIRS; i++) {
        full[i] = CreateSemaphoreA(NULL, 0, 4, NULL); empty[i] = CreateSemaphoreA(NULL, 4, 4, NULL);
        add(&count, "producer", producer_run, i); add(&count, "consumer", consumer_run, i);
    }
    for (int i = 0; i < PICKERS; i++) {
        for (int k = 0; k < 4; k++) pick[i][k] = CreateEventA(NULL, FALSE, FALSE, NULL);
        picked[i] = CreateEventA(NULL, FALSE, FALSE, NULL);
        add(&count, "setter", setter_run, i); add(&count, "picker", picker_run, i);
    }
    lock = CreateMutexA(NULL, FALSE, NULL);
    for (int i = 0; i < LOCKERS; i++) add(&count, "locker", locker_run, i);
    for (int i = 0; i < PHILOSOPHERS; i++) { forks[i] = CreateSemaphoreA(NULL, 1, 1, NULL); add(&count, "philosopher", philosopher_run, i); }
    snprintf(name, sizeof name, "bma-soak-%lu", GetCurrentProcessId());
    named(partner, name);
    snprintf(arguments, sizeof arguments, "echo %s", name);
    if (!(process = child(arguments))) return;
    add(&count, "partner", partner_run, 0);
    add(&count, "killer", killer_run, 0);
    add(&count, "suspender", suspender_run, 0);
    begin = now_ms();
    for (int i = 0; i < count; i++) { workers[i].since = begin; workers[i].thread = CreateThread(NULL, 65536, workers[i].run, &workers[i], CREATE_SUSPENDED | STACK_SIZE_PARAM_IS_A_RESERVATION, NULL); }
    for (int i = 0; i < count; i++) ResumeThread(workers[i].thread);
    puts("RUNNING"); fflush(stdout);
    while (now_ms() - begin < seconds * 1000.0 && !failed) {
        double now, last = now_ms();
        Sleep(20);
        now = now_ms();
        for (int i = 0; i < count; i++) {
            /* A pause of the whole program, such as a Mac that sleeps, isn't the fault of one thread. */
            if (now - last > 1000) workers[i].since += now - last;
            if (workers[i].done != workers[i].seen) { workers[i].seen = workers[i].done; workers[i].since = now; }
            else if (now - workers[i].since > longest) { longest = now - workers[i].since; slowest = workers[i].name; }
            if (now - workers[i].since > 20000) fail("%s %d has been stuck for 20 s, after %.0f s and %ld turns", workers[i].name, workers[i].index, (now - begin) / 1000, workers[i].seen);
        }
        if (now - report > 60000) { report = now; printf("%6.0f s: longest pause %.0f ms (%s)\n", (now - begin) / 1000, longest, slowest); fflush(stdout); }
    }
    if (failed) {
        if (getenv("SYNC_STRESS_STAY")) { puts("STAYING"); fflush(stdout); Sleep(INFINITE); }
        TerminateProcess(process, 0); TerminateProcess(GetCurrentProcess(), 1);
    }
    WaitForSingleObject(lock, INFINITE);
    Sleep(50);
    /* A locker may have stopped between adding and counting. */
    if (abs(protected_value - protected_wanted) > LOCKERS) fail("the mutex let two threads in: %ld instead of %ld", protected_value, protected_wanted);
    {
        LONG64 total = 0;
        for (int i = 0; i < count; i++) total += workers[i].done;
        if (!failed) ok("%.0f s, %lld turns of %d threads, longest pause %.0f ms (%s)", (now_ms() - begin) / 1000, total, count, longest, slowest);
    }
    TerminateProcess(process, 0);
    fflush(stdout);
    TerminateProcess(GetCurrentProcess(), failed);
}

int main(int argc, char **argv)
{
    static const struct { const char *name; void (*run)(void); } tests[] = {
        { "put-back", put_back }, { "owned", owned }, { "abandoned", abandoned }, { "killed", killed }, { "crowded", crowded },
        { "objects", objects },
        { "suspended", suspended }, { "terminated", terminated }, { "alerts", alerts }, { "limits", limits }, { "processes", processes },
    };
    int failures = 0;
    GetModuleFileNameA(NULL, program, sizeof program);
    if (argc == 3 && !strcmp(argv[1], "hold")) return hold(argv[2]);
    if (argc == 3 && !strncmp(argv[1], "crowd-", 6)) return crowd(argv[2], atoi(argv[1] + 6));
    if (argc == 3 && !strcmp(argv[1], "echo")) return echo(argv[2]);
    if (argc == 2 && !strcmp(argv[1], "watches")) return watches();
    if (argc == 2 && !strcmp(argv[1], "sleeps")) Sleep(INFINITE);
    CloseHandle(start(watchdog, NULL));
    if (argc == 3 && !strcmp(argv[1], "soak")) { current = "soak"; soak(atoi(argv[2])); return failed; }
    for (int i = 1; i < argc; i++)
        for (int k = 0; k < (int)(sizeof tests / sizeof *tests); k++)
            if (!strcmp(argv[i], "all") || !strcmp(argv[i], tests[k].name)) { current = tests[k].name; failed = 0; tests[k].run(); failures += failed; }
    return failures != 0;
}
