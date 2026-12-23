/* A program whose answer is known, to check tests/speed/where.py: each thread times
 * itself how it spends its time, and says so at the end.
 *
 *   known.exe SECONDS */
#include "speed.h"
#include <math.h>

static double end_time;
static volatile double sink;

/* Rounds of one kind of work until `part` seconds have passed. */
#define WORK(name, type, step)                                     \
    __attribute__((noinline)) static double name(double part) \
    {                                                               \
        double start = now();                                       \
        volatile type memory[4] = {(type)1.1, (type)0.9, (type)1.3, (type)0.7}; \
        do {                                                        \
            type x = 1;                                             \
            for (int i = 0; i < 2000; i++) x = step;                \
            sink = (double)x;                                       \
        } while (now() - start < part);                             \
        return now() - start;                                       \
    }
WORK(old_floats, long double, x * memory[i & 3] + memory[(i + 1) & 3])
WORK(new_floats, double, x * memory[i & 3] + memory[(i + 1) & 3])
WORK(integers, unsigned, x * 1664525u + (unsigned)memory[i & 3] + i)

static DWORD WINAPI mixed(void *unused)
{
    double x87 = 0, sse = 0, start = now();
    while (now() < end_time) x87 += old_floats(0.0040), sse += new_floats(0.0060);
    double all = now() - start;
    printf("known: mixed %lx x87 %.3f other %.3f\n", GetCurrentThreadId(), x87 / all, sse / all);
    return 0;
}
static DWORD WINAPI sleeper(void *unused)
{
    double work = 0, start = now();
    while (now() < end_time) work += integers(0.0050), Sleep(10);
    double all = now() - start;
    printf("known: sleeper %lx other %.3f waiting %.3f\n", GetCurrentThreadId(), work / all, 1 - work / all);
    return 0;
}
static DWORD WINAPI caller(void *unused)
{
    HANDLE event = CreateEventA(NULL, FALSE, FALSE, NULL);
    double calls = 0, start = now();
    DWORD flags;
    while (now() < end_time) {
        double before = now();
        for (int i = 0; i < 200; i++) GetHandleInformation(event, &flags);
        calls += now() - before;
        integers(0.0020);
    }
    double all = now() - start;
    printf("known: caller %lx wine %.3f other %.3f\n", GetCurrentThreadId(), calls / all, 1 - calls / all);
    return 0;
}
static DWORD WINAPI idle(void *event) { return WaitForSingleObject(event, INFINITE); }

int main(int argc, char **argv)
{
    end_time = now() + (argc > 1 ? atof(argv[1]) : 20);
    HANDLE never = CreateEventA(NULL, TRUE, FALSE, NULL);
    CreateThread(NULL, 0, idle, never, 0, NULL);
    HANDLE all[] = {CreateThread(NULL, 0, mixed, NULL, 0, NULL), CreateThread(NULL, 0, sleeper, NULL, 0, NULL),
                    CreateThread(NULL, 0, caller, NULL, 0, NULL)};
    WaitForMultipleObjects(3, all, TRUE, INFINITE);
    fflush(stdout);
    return 0;
}
