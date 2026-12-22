// Prints lines as fast as it can, or at a steady speed, and says how long it took.
//
//   prints_lines.exe LINES [LINES_PER_SECOND]
//
// Each line is written on its own, as Wine does with its messages.
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>

static double now(void)
{
    LARGE_INTEGER count, frequency;
    QueryPerformanceCounter(&count);
    QueryPerformanceFrequency(&frequency);
    return (double)count.QuadPart / frequency.QuadPart;
}

int main(int argc, char **argv)
{
    int lines = argc > 1 ? atoi(argv[1]) : 1000, speed = argc > 2 ? atoi(argv[2]) : 0, i;
    double start = now(), longest = 0, elapsed;
    char line[128];
    DWORD written;

    for (i = 0; i < lines; i++) {
        int length = sprintf(line, "line %d: some text that is about as long as a usual message in a log is\n", i);
        double before = now(), time;
        WriteFile(GetStdHandle(STD_OUTPUT_HANDLE), line, length, &written, NULL);
        time = now() - before;
        if (time > longest) longest = time;
        if (speed) while (i / (now() - start) > speed) Sleep(1);
    }
    elapsed = now() - start;
    FILETIME created, exited, kernel, user;
    GetProcessTimes(GetCurrentProcess(), &created, &exited, &kernel, &user);
    printf("printed %d lines in %.3f seconds, %.2f microseconds each, longest %.2f milliseconds, %.2f seconds of processor time\n",
           lines, elapsed, elapsed / lines * 1e6, longest * 1000,
           (kernel.dwLowDateTime + user.dwLowDateTime) / 1e7);
    return 0;
}
