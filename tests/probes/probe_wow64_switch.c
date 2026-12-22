/* Checks that a 32-bit program keeps switching correctly between its own code
 * and Wine's 64-bit code while code in memory is being rewritten.
 *
 * Under Rosetta 2, the target of a far jump can run in the wrong mode once a
 * thread has written to memory that was already run as code. Upstream Wine makes
 * a far jump each way for every system call of a 32-bit program, so such
 * programs crash or hang. See docs/feasibility.md.
 *
 * Two parts, each a way real programs hit it:
 *   thunks  One thread. Small pieces of code in a writable page, with new ones
 *           written while older ones are in use. Delphi programs do this for
 *           window procedures; the Most Wanted installer is one.
 *   jit     A second thread keeps rewriting and running a function while the
 *           first makes system calls, as a JIT compiler or a graphics driver
 *           that generates code would.
 *
 *   probe_wow64_switch.exe [thunks|jit]     default: both
 */
#include <windows.h>
#include <stdio.h>
#include <string.h>

NTSYSAPI NTSTATUS WINAPI NtQuerySystemTime(LARGE_INTEGER *time);

static int fail(const char *what)
{
    printf("FAIL %s\n", what);
    return 1;
}

/* One system call: 32-bit code to 64-bit code and back. */
static LONGLONG system_call(void)
{
    LARGE_INTEGER t = { .QuadPart = 0 };
    if (NtQuerySystemTime(&t)) return 0;
    return t.QuadPart;
}

/* ---- thunks: imitates Delphi's MakeObjectInstance ---- */

static int thunk_calls;
static int __stdcall thunk_target(int x) { thunk_calls++; return system_call() ? x + 1 : -1; }

__asm__(".text\n.globl _jump_to_target\n_jump_to_target:\n\tjmp *(%ecx)\n");
extern void jump_to_target(void);

#define THUNK_SIZE 13   /* "call header" + two words of data */

static int test_thunks(void)
{
    unsigned char *page = VirtualAlloc(NULL, 4096, MEM_COMMIT, PAGE_EXECUTE_READWRITE), *p;
    void *target = thunk_target;
    int rel, i;

    if (!page) return fail("VirtualAlloc");
    page[4] = 0x59; page[5] = 0xe9;                          /* header: pop ecx; jmp jump_to_target */
    rel = (unsigned char *)jump_to_target - (page + 10);
    memcpy(page + 6, &rel, 4);
    for (p = page + 10; p - page < 0xffc; p += THUNK_SIZE) {
        p[0] = 0xe8;                                         /* call header */
        rel = (page + 4) - (p + 5);
        memcpy(p + 1, &rel, 4);
    }
    for (i = 0, p = page + 10; i < 300; i++, p += THUNK_SIZE) {
        memcpy(p + 5, &target, 4);                           /* writes to a page whose code has run */
        memcpy(p + 9, &target, 4);
        if (!system_call()) return fail("system call after writing a thunk");
        if (((int (__stdcall *)(int))p)(i) != i + 1) return fail("thunk returned the wrong value");
    }
    if (thunk_calls != 300) return fail("thunk call count");
    return 0;
}

/* ---- jit: another thread rewrites and runs code ---- */

static volatile LONG stop_jit, jit_rounds, jit_errors;

static DWORD WINAPI jit_thread(void *arg)
{
    unsigned char *code = VirtualAlloc(NULL, 4096, MEM_COMMIT, PAGE_EXECUTE_READWRITE);
    unsigned int i;

    if (!code) { jit_errors = 1; return 1; }
    for (i = 1; !stop_jit; i++) {
        code[0] = 0xb8; memcpy(code + 1, &i, 4); code[5] = 0xc3;    /* mov eax, i; ret */
        if (((unsigned int (*)(void))code)() != i) jit_errors++;
        jit_rounds = i;
    }
    return 0;
}

static int test_jit(void)
{
    HANDLE thread = CreateThread(NULL, 0, jit_thread, NULL, 0, NULL);
    LONGLONG last = 0, now;
    int i;

    if (!thread) return fail("CreateThread");
    while (!jit_rounds && !jit_errors) Sleep(1);
    /* Until the other thread has done enough rewriting, then for a fixed number of calls. */
    for (i = 0; i < 200000 || jit_rounds < 2000; i++) {
        now = system_call();
        if (now < last || !now) { stop_jit = 1; return fail("system call returned a wrong time"); }
        last = now;
    }
    stop_jit = 1;
    WaitForSingleObject(thread, INFINITE);
    if (jit_errors) return fail("rewritten code returned the wrong value");
    printf("jit: %d system calls during %ld rewrites\n", i, (long)jit_rounds);
    return 0;
}

int main(int argc, char **argv)
{
    const char *part = argc > 1 ? argv[1] : "";

    setvbuf(stdout, NULL, _IONBF, 0);
    if (strcmp(part, "jit") && test_thunks()) return 1;
    if (strcmp(part, "thunks") && test_jit()) return 1;
    printf("PASS 32-bit and 64-bit code switch correctly while code is rewritten\n");
    return 0;
}
