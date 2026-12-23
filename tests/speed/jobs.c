/* Threads like those of Need for Speed: Hot Pursuit Remastered: 60 times a second the main
 * thread does some work and gives eight job threads something to do, twice, and waits until
 * they're done. A thread with the lowest priority mixes the sound, 256 samples at a time.
 * Nothing here keeps a core busy, just as in the game: it measures who gets woken in time. */
#include "speed.h"
#include <mmsystem.h>

#define FRAMES 480 /* 8 seconds */
#define WORKERS 8

static HANDLE work, done;
static volatile LONG left, sum, stop;
static double frames[FRAMES], waits[FRAMES * 2], mixes[4000];
static int mixed;

static double spin(int n)
{
    volatile double value = 1;
    for (int i = 0; i < n; i++) value = value * 1.0000001 + 0.000001;
    return value;
}

static DWORD WINAPI worker(void *data)
{
    (void)data;
    for (;;) {
        WaitForSingleObject(work, INFINITE);
        if (stop) return 0;
        spin(60000);
        InterlockedIncrement(&sum);
        if (!InterlockedDecrement(&left)) SetEvent(done);
    }
}

/* 256 samples at 48 kHz are 5.33 ms of sound. How long after its time is each piece ready? */
static DWORD WINAPI mixer(void *data)
{
    double start = now();
    (void)data;
    check(SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_IDLE), "SetThreadPriority");
    for (int i = 1; !stop && mixed < 4000; i++) {
        double due = start + i * 256 / 48000.0;
        while (now() < due) Sleep(1);
        spin(100000);
        mixes[mixed++] = now() - due;
    }
    return 0;
}

static int compare(const void *a, const void *b)
{
    double x = *(const double *)a, y = *(const double *)b;
    return (x > y) - (x < y);
}

static double part(double *values, int count, double share) /* 0.5 is the middle one */
{
    qsort(values, count, sizeof *values, compare);
    return values[(int)((count - 1) * share)];
}

int main(void)
{
    HANDLE threads[WORKERS], sound;
    timeBeginPeriod(1);
    work = CreateSemaphoreW(NULL, 0, WORKERS, NULL);
    done = CreateEventW(NULL, FALSE, FALSE, NULL);
    for (int i = 0; i < WORKERS; i++) threads[i] = CreateThread(NULL, 0, worker, NULL, 0, NULL);
    sound = CreateThread(NULL, 0, mixer, NULL, 0, NULL);

    double next = now();
    for (int f = 0; f < FRAMES; f++) {
        double start = now();
        for (int part = 0; part < 2; part++) {
            spin(200000);
            double given = now();
            left = WORKERS;
            check(ReleaseSemaphore(work, WORKERS, NULL), "ReleaseSemaphore");
            check(WaitForSingleObject(done, 10000) == WAIT_OBJECT_0, "the jobs didn't end");
            waits[f * 2 + part] = now() - given;
        }
        frames[f] = now() - start;
        next += 1 / 60.0;
        while (now() < next) Sleep(1);
    }
    check(sum == FRAMES * 2 * WORKERS, "a job was lost or done twice");
    stop = 1;
    ReleaseSemaphore(work, WORKERS, NULL);
    check(WaitForMultipleObjects(WORKERS, threads, TRUE, 10000) != WAIT_TIMEOUT, "the workers didn't end");
    check(WaitForSingleObject(sound, 10000) == WAIT_OBJECT_0, "the mixer didn't end");
    check(mixed > 10, "too little sound");

    int late = 0;
    for (int i = 0; i < mixed; i++) late += mixes[i] > 0.02;
    result("frame-middle", part(frames, FRAMES, 0.5) * 1e3, "ms");
    result("frame-slowest-1-percent", part(frames, FRAMES, 0.99) * 1e3, "ms");
    result("eight-jobs-middle", part(waits, FRAMES * 2, 0.5) * 1e6, "us");
    result("eight-jobs-slowest-1-percent", part(waits, FRAMES * 2, 0.99) * 1e6, "us");
    result("sound-ready-after-middle", part(mixes, mixed, 0.5) * 1e3, "ms");
    result("sound-over-20-ms-late", 100.0 * late / mixed, "percent");
    return 0;
}
