/* What a Windows system call costs: one that Wine answers by itself, and one that has
 * to ask Wine's server. A call to a function that does nothing is there to compare
 * with, so that it's clear how much is the measuring. */
#include "speed.h"

typedef LONG(NTAPI *no_arguments)(void);

static LONG NTAPI nothing(void) { return 0; }

static double nanoseconds(no_arguments volatile f)
{
    const int count = 200000;
    double best = 1e9;
    for (int round = 0; round < 5; round++) { /* the best, because anything else only adds time */
        double start = now();
        for (int i = 0; i < count; i++) f();
        double took = (now() - start) * 1e9 / count;
        if (took < best) best = took;
    }
    return best;
}

static HANDLE event;
/* What a handle may be used for is something only Wine's server knows. Not anything
 * with waiting: an engine with fast sync answers that without the server. */
static LONG NTAPI ask_server(void)
{
    DWORD flags;
    return GetHandleInformation(event, &flags) ? 0 : -1;
}

int main(void)
{
    HMODULE ntdll = GetModuleHandleW(L"ntdll.dll");
    /* Two system calls that take no arguments and that Wine's Unix side answers. */
    no_arguments processor = (no_arguments)(void *)GetProcAddress(ntdll, "NtGetCurrentProcessorNumber");
    check(processor != NULL, "NtGetCurrentProcessorNumber");
    check(processor() >= 0 && processor() < 64, "the number of the processor");
    event = CreateEventW(NULL, TRUE, TRUE, NULL);
    check(ask_server() == 0, "GetHandleInformation");

    double empty = nanoseconds(nothing), system = nanoseconds(processor), server = nanoseconds(ask_server);
    check(empty < system && system < server, "a call to the server has to take longest, and an empty one shortest");
    result("empty-function", empty, "ns");
    result("system-call", system, "ns");
    result("server-call", server, "ns");
    return 0;
}
