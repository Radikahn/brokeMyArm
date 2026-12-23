/* Threads that wait for and wake each other, as a game's job threads do.
 *
 * In each pair of threads, one hands a turn to the other and waits to get it back.
 * A counter that only the thread whose turn it is changes shows that no turn was
 * lost or taken twice. */
#include "speed.h"

#define SECONDS 0.7

enum kind { EVENT, SEMAPHORE, SEVERAL };
struct pair {
    enum kind kind;
    HANDLE turn[2];
    HANDLE never[7]; /* for SEVERAL: things to wait for that never happen */
    volatile LONG stop, count;
    LONG rounds;
};

static void give(struct pair *p, int side)
{
    if (p->kind == SEMAPHORE) check(ReleaseSemaphore(p->turn[side], 1, NULL), "ReleaseSemaphore");
    else check(SetEvent(p->turn[side]), "SetEvent");
}

static void take(struct pair *p, int side)
{
    if (p->kind == SEVERAL) {
        HANDLE all[8];
        memcpy(all, p->never, sizeof p->never);
        all[7] = p->turn[side];
        check(WaitForMultipleObjects(8, all, FALSE, 10000) == WAIT_OBJECT_0 + 7, "waiting for one of several");
    } else {
        check(WaitForSingleObject(p->turn[side], 10000) == WAIT_OBJECT_0, "waiting");
    }
}

static DWORD WINAPI answer(void *data)
{
    struct pair *p = data;
    for (;;) {
        take(p, 1);
        if (p->stop) return 0;
        p->count = p->count + 1; /* on purpose not atomic */
        give(p, 0);
    }
}

static DWORD WINAPI ask(void *data)
{
    struct pair *p = data;
    double end = now() + SECONDS;
    while (now() < end) {
        LONG before = p->count;
        give(p, 1);
        take(p, 0);
        check(p->count == before + 1, "a turn was lost");
        p->rounds++;
    }
    p->stop = 1;
    give(p, 1);
    return 0;
}

/* Microseconds for one thread to wake the other and be woken, with this many pairs at once. */
static double pairs(enum kind kind, int count)
{
    struct pair p[8] = {0};
    HANDLE threads[16];
    LONG rounds = 0;
    for (int i = 0; i < count; i++) {
        p[i].kind = kind;
        for (int s = 0; s < 2; s++)
            p[i].turn[s] = kind == SEMAPHORE ? CreateSemaphoreW(NULL, 0, 1, NULL) : CreateEventW(NULL, FALSE, FALSE, NULL);
        for (int n = 0; n < 7; n++) p[i].never[n] = CreateEventW(NULL, FALSE, FALSE, NULL);
    }
    double start = now();
    for (int i = 0; i < count; i++) {
        threads[i * 2] = CreateThread(NULL, 0, answer, &p[i], 0, NULL);
        threads[i * 2 + 1] = CreateThread(NULL, 0, ask, &p[i], 0, NULL);
    }
    check(WaitForMultipleObjects(count * 2, threads, TRUE, 30000) != WAIT_TIMEOUT, "the threads didn't end");
    double took = now() - start;
    for (int i = 0; i < count; i++) {
        check(p[i].count == p[i].rounds && p[i].rounds > 0, "rounds");
        rounds += p[i].rounds;
        for (int s = 0; s < 2; s++) CloseHandle(p[i].turn[s]);
        for (int n = 0; n < 7; n++) CloseHandle(p[i].never[n]);
    }
    for (int i = 0; i < count * 2; i++) CloseHandle(threads[i]);
    return took * 1e6 * count / rounds;
}

/* Several threads that take a mutex, change something and give it back. */
static HANDLE mutex;
static volatile LONG inside, total, finished;
static DWORD WINAPI worker(void *data)
{
    double end = now() + SECONDS;
    (void)data;
    while (now() < end) {
        check(WaitForSingleObject(mutex, 10000) == WAIT_OBJECT_0, "waiting for the mutex");
        check(++inside == 1, "two threads in the mutex");
        total = total + 1;
        --inside;
        ReleaseMutex(mutex);
    }
    InterlockedIncrement(&finished);
    return 0;
}

static double contended_mutex(int count)
{
    HANDLE threads[8];
    mutex = CreateMutexW(NULL, FALSE, NULL);
    double start = now();
    for (int i = 0; i < count; i++) threads[i] = CreateThread(NULL, 0, worker, NULL, 0, NULL);
    WaitForMultipleObjects(count, threads, TRUE, 30000);
    double took = now() - start;
    check(finished == count && total > 0, "the mutex threads didn't end");
    CloseHandle(mutex);
    return took * 1e6 / total;
}

int main(void)
{
    /* Without a second thread: what each call costs when nobody has to wait. */
    HANDLE event = CreateEventW(NULL, FALSE, FALSE, NULL);
    int n = 0;
    double start = now();
    for (; now() < start + SECONDS; n++) {
        SetEvent(event);
        check(WaitForSingleObject(event, 0) == WAIT_OBJECT_0, "an event that is set");
    }
    result("set-and-take", (now() - start) * 1e6 / n, "us");
    check(WaitForSingleObject(event, 0) == WAIT_TIMEOUT, "an event that isn't set");

    result("event-round-trip", pairs(EVENT, 1), "us");
    result("semaphore-round-trip", pairs(SEMAPHORE, 1), "us");
    result("one-of-several-round-trip", pairs(SEVERAL, 1), "us");
    result("four-pairs-round-trip", pairs(EVENT, 4), "us");
    result("mutex-between-four", contended_mutex(4), "us");
    return 0;
}
