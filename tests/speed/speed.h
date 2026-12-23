/* Shared by the small programs that tools/speed-test runs. Each takes a few seconds,
 * checks that it did what it measures, and prints its numbers as
 *
 *     speed: NAME VALUE UNIT
 *
 * Less is better for ns, us and ms. A program that couldn't measure exits with 1. */
#ifndef BMA_SPEED_H
#define BMA_SPEED_H

#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0601
#endif
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static inline double now(void) /* seconds */
{
    static LARGE_INTEGER frequency;
    LARGE_INTEGER count;
    if (!frequency.QuadPart) QueryPerformanceFrequency(&frequency);
    QueryPerformanceCounter(&count);
    return (double)count.QuadPart / frequency.QuadPart;
}

static inline void result(const char *name, double value, const char *unit)
{
    printf("speed: %s %.4f %s\n", name, value, unit);
    fflush(stdout);
}

static inline void check(int condition, const char *what)
{
    if (condition) return;
    printf("wrong: %s (error %lu)\n", what, GetLastError());
    fflush(stdout);
    ExitProcess(1);
}

#endif
