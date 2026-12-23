/* Shows pictures at a steady rate, as a game does. pace.py measures how long each one
 * stays on the display.
 *
 *   pace LIMIT SYNC WORK FULL SECONDS
 *
 * LIMIT   the most frames a second that the program draws by itself, or 0
 * SYNC    what Present gets: 1 waits for the display, 0 doesn't
 * WORK    how much the program calculates for each frame, about so many ms on a fast core,
 *         and half of that in each of four more threads
 * FULL    1 for full screen, in the mode that the display is in */
#include "picture.h"

#define THREADS 4

static HANDLE start[THREADS], done[THREADS];
static double work;

/* The same amount each time, however fast the core is. */
static void calculate(double amount)
{
    volatile double x = 1;
    for (int i = 0; i < amount * 290000; i++) x = x * 1.0000001 + 1e-9;
}

static DWORD WINAPI job(void *number)
{
    for (;;) {
        WaitForSingleObject(start[(INT_PTR)number], INFINITE);
        calculate(work / 2);
        SetEvent(done[(INT_PTR)number]);
    }
}

int main(int argc, char **argv)
{
    check(argc == 6, "usage: pace LIMIT SYNC WORK FULL SECONDS");
    int limit = atoi(argv[1]), sync = atoi(argv[2]), full = atoi(argv[4]);
    double seconds = atof(argv[5]);
    work = atof(argv[3]);
    open_window();
    if (full) {
        must(IDXGISwapChain_SetFullscreenState(chain, TRUE, NULL), "SetFullscreenState");
        events();
    }
    for (INT_PTR i = 0; work && i < THREADS; i++) {
        start[i] = CreateEventW(NULL, FALSE, FALSE, NULL), done[i] = CreateEventW(NULL, FALSE, FALSE, NULL);
        CloseHandle(CreateThread(NULL, 0, job, (void *)i, 0, NULL));
    }
    /* The usual way: sleep while there is time, then look at the clock until it's time. */
    timeBeginPeriod(1);
    static double times[100000];
    double begin = now(), next = begin;
    int frame = 0, counted = 0;
    for (; now() < begin + seconds; frame++) {
        double before = now();
        if (work) {
            for (int i = 0; i < THREADS; i++) SetEvent(start[i]);
            calculate(work);
            WaitForMultipleObjects(THREADS, done, TRUE, INFINITE);
        }
        /* The first two seconds don't count: the program is still being brought to the front. */
        if (before > begin + 2 && counted < 100000) times[counted++] = now() - before;
        float shade = frame % 60 / 60.0f, colour[] = {shade, 0.3f, 1 - shade, 1};
        ID3D11DeviceContext_OMSetRenderTargets(context, 1, &target, NULL);
        ID3D11DeviceContext_ClearRenderTargetView(context, target, colour);
        if (limit) {
            while (now() < next - 0.002) Sleep(1);
            while (now() < next) ;
            next = now() > next + 1.0 / limit ? now() : next + 1.0 / limit;
        }
        must(IDXGISwapChain_Present(chain, sync, 0), "Present");
        events();
    }
    if (work) results("work", times, counted, "ms", 1000);
    if (full) IDXGISwapChain_SetFullscreenState(chain, FALSE, NULL);
    printf("done\n");
    return 0;
}
