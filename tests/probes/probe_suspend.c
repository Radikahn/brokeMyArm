// Stops a thread again and again, and asks Windows where it is and what is in its registers.
//
// Garbage collectors find the objects that a thread still uses that way, and profilers copy its
// stack from the place they get. So the answer has to be what the program itself has there, also
// while the thread is in Windows or on its way back from it. One thread here keeps known values in
// all registers that a call has to leave alone, and calls Windows all the time. Every other time,
// it's also sent through a small function before it goes on, as programs do that switch between
// their own threads. It has to run exactly once, and nothing may get lost.
//
//   probe_suspend [SECONDS]       for each part; 0 if all answers were right
//
// Compiled with -DTWO_SIGNALS, the thread does what raises a signal on macOS, so that it often comes
// together with the one that stops the thread: it reads from an address where nothing is, runs into a
// breakpoint, or calls Windows without ntdll, as some protected programs do. Nothing of that may get
// lost either, and not in three more threads that do the same all the time.
#include <windows.h>
#include <winternl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

struct watched // the assembly below knows these places
{
    void *first;           // 00: called with a pointer to TIME, returns 0 if there's a SECOND
    void *second;          // 08: called with zeroes, returns EXPECTED
    LONG64 time;           // 10
    LONG64 expected;       // 18
    LONG64 stop;           // 20
    ULONG64 stack;         // 28: the stack pointer between calls
    LONG64 rounds;         // 30
    LONG64 wrong_results;  // 38
    LONG64 lost_registers; // 40
    LONG64 visits;         // 48: how often the small function has run
} watched;

// How long the thread runs before it's stopped again. What raises a signal takes longer than a call.
#ifdef TWO_SIGNALS
#define PAUSE (samples % 32 * 1000)
#else
#define PAUSE 2000
#endif

// What rbx, rbp, rsi, rdi, r12, r13, r14, r15 and xmm6 to xmm15 hold.
__attribute__((aligned(16))) const ULONG64 values[8] = {
    0x1b1b1b1b1b1b1b1b, 0x2525252525252525, 0x3636363636363636, 0x4747474747474747,
    0x5252525252525252, 0x6363636363636363, 0x7474747474747474, 0x8585858585858585 };

DWORD WINAPI loop(void *);
void visit(void);
__asm__(".text\n"
        ".globl loop\n"
        "loop:\n\t"
        "pushq %rbx\n\t" "pushq %rbp\n\t" "pushq %rsi\n\t" "pushq %rdi\n\t"
        "pushq %r12\n\t" "pushq %r13\n\t" "pushq %r14\n\t" "pushq %r15\n\t"
        "subq $0xe8,%rsp\n\t"
        "movaps %xmm6,0x40(%rsp)\n\t" "movaps %xmm7,0x50(%rsp)\n\t" "movaps %xmm8,0x60(%rsp)\n\t"
        "movaps %xmm9,0x70(%rsp)\n\t" "movaps %xmm10,0x80(%rsp)\n\t" "movaps %xmm11,0x90(%rsp)\n\t"
        "movaps %xmm12,0xa0(%rsp)\n\t" "movaps %xmm13,0xb0(%rsp)\n\t" "movaps %xmm14,0xc0(%rsp)\n\t"
        "movaps %xmm15,0xd0(%rsp)\n\t"
        "movq values(%rip),%rbx\n\t" "movq values+8(%rip),%rbp\n\t"
        "movq values+16(%rip),%rsi\n\t" "movq values+24(%rip),%rdi\n\t"
        "movq values+32(%rip),%r12\n\t" "movq values+40(%rip),%r13\n\t"
        "movq values+48(%rip),%r14\n\t" "movq values+56(%rip),%r15\n\t"
        "movaps values(%rip),%xmm6\n\t" "movaps values(%rip),%xmm7\n\t" "movaps values(%rip),%xmm8\n\t"
        "movaps values(%rip),%xmm9\n\t" "movaps values(%rip),%xmm10\n\t" "movaps values(%rip),%xmm11\n\t"
        "movaps values(%rip),%xmm12\n\t" "movaps values(%rip),%xmm13\n\t" "movaps values(%rip),%xmm14\n\t"
        "movaps values(%rip),%xmm15\n\t"
        "movq %rsp,watched+0x28(%rip)\n"

        "1:\tcmpq $0,watched(%rip)\n\t"
        "je 3f\n\t"
        "leaq watched+0x10(%rip),%rcx\n\t"
        "callq *watched(%rip)\n\t"
        "cmpq $0,watched+0x08(%rip)\n\t"
        "je 3f\n\t"
        "testl %eax,%eax\n\t"
        "jz 2f\n\t"
        "incq watched+0x38(%rip)\n"
        "2:\txorl %ecx,%ecx\n\t" "xorl %edx,%edx\n\t" "xorl %r8d,%r8d\n\t" "xorl %r9d,%r9d\n\t"
        "movq $0,0x20(%rsp)\n\t" "movq $0,0x28(%rsp)\n\t" "movq $0,0x30(%rsp)\n\t"
        "callq *watched+0x08(%rip)\n\t"
        "cmpl watched+0x18(%rip),%eax\n\t"
        "je 3f\n\t"
        "incq watched+0x38(%rip)\n"

        "3:\tcmpq values(%rip),%rbx\n\t" "jne 4f\n\t" "cmpq values+8(%rip),%rbp\n\t" "jne 4f\n\t"
        "cmpq values+16(%rip),%rsi\n\t" "jne 4f\n\t" "cmpq values+24(%rip),%rdi\n\t" "jne 4f\n\t"
        "cmpq values+32(%rip),%r12\n\t" "jne 4f\n\t" "cmpq values+40(%rip),%r13\n\t" "jne 4f\n\t"
        "cmpq values+48(%rip),%r14\n\t" "jne 4f\n\t" "cmpq values+56(%rip),%r15\n\t" "jne 4f\n\t"
        "movaps %xmm6,%xmm0\n\t" "pcmpeqb values(%rip),%xmm0\n\t"
        ".irp reg,7,8,9,10,11,12,13,14,15\n\t"
        "movaps %xmm\\reg,%xmm1\n\t" "pcmpeqb values(%rip),%xmm1\n\t" "pand %xmm1,%xmm0\n\t"
        ".endr\n\t"
        "pmovmskb %xmm0,%eax\n\t" "cmpl $0xffff,%eax\n\t" "je 5f\n"
        "4:\tincq watched+0x40(%rip)\n\t"
        "movq values(%rip),%rbx\n\t" "movq values+8(%rip),%rbp\n\t"
        "movq values+16(%rip),%rsi\n\t" "movq values+24(%rip),%rdi\n\t"
        "movq values+32(%rip),%r12\n\t" "movq values+40(%rip),%r13\n\t"
        "movq values+48(%rip),%r14\n\t" "movq values+56(%rip),%r15\n\t"
        ".irp reg,6,7,8,9,10,11,12,13,14,15\n\t"
        "movaps values(%rip),%xmm\\reg\n\t"
        ".endr\n"
        "5:\tincq watched+0x30(%rip)\n\t"
        "cmpq $0,watched+0x20(%rip)\n\t"
        "je 1b\n\t"

        "movaps 0x40(%rsp),%xmm6\n\t" "movaps 0x50(%rsp),%xmm7\n\t" "movaps 0x60(%rsp),%xmm8\n\t"
        "movaps 0x70(%rsp),%xmm9\n\t" "movaps 0x80(%rsp),%xmm10\n\t" "movaps 0x90(%rsp),%xmm11\n\t"
        "movaps 0xa0(%rsp),%xmm12\n\t" "movaps 0xb0(%rsp),%xmm13\n\t" "movaps 0xc0(%rsp),%xmm14\n\t"
        "movaps 0xd0(%rsp),%xmm15\n\t"
        "addq $0xe8,%rsp\n\t"
        "popq %r15\n\t" "popq %r14\n\t" "popq %r13\n\t" "popq %r12\n\t"
        "popq %rdi\n\t" "popq %rsi\n\t" "popq %rbp\n\t" "popq %rbx\n\t"
        "xorl %eax,%eax\n\t"
        "ret\n"

        ".globl visit\n"
        "visit:\n\t"
        "pushfq\n\t"
        "incq watched+0x48(%rip)\n\t"
        "popfq\n\t"
        "ret\n"

        ".globl fault, breakpoint\n"
        "fault:\n\t"
        "movl 0,%eax\n"
        "breakpoint:\n\t"
        "int3\n\t"
        "ret\n");

static int wrong_registers(const CONTEXT *c)
{
    const ULONG64 now[8] = { c->Rbx, c->Rbp, c->Rsi, c->Rdi, c->R12, c->R13, c->R14, c->R15 };
    int wrong = 0;
    for (int i = 0; i < 8; i++)
        if (now[i] != values[i]) wrong |= 1 << i;
    for (int i = 6; i < 16; i++)
        if (memcmp(&c->FltSave.XmmRegisters[i], values, 16)) wrong |= 1 << (i + 2);
    return wrong;
}

// ROOM is how much of the stack the called functions may use, in bytes. With ONLY_AT, they're C functions
// that may use all registers for a while, and the thread is sent elsewhere only when it's found at this
// place. Windows doesn't promise more than that for a thread that is busy with an exception.
static int part(const char *name, void *first, void *second, double seconds, ULONG64 room, const void *only_at)
{
    static const char *const names[] = { "rbx", "rbp", "rsi", "rdi", "r12", "r13", "r14", "r15" };
    LONG64 samples = 0, wrong_stack = 0, wrong_register = 0, sent = 0, outside = 0;
    LARGE_INTEGER frequency, start, now;
    HANDLE thread;

    memset(&watched, 0, sizeof(watched));
    watched.first = first;
    watched.second = second;
    if (second) watched.expected = ((ULONG (WINAPI *)(void *, ULONG, void *, SIZE_T, void *, void *, void *))second)(0, 0, 0, 0, 0, 0, 0);
    if (!(thread = CreateThread(NULL, 0, loop, NULL, 0, NULL))) return 1;
    while (!*(volatile LONG64 *)&watched.rounds) Sleep(1);
    QueryPerformanceFrequency(&frequency);
    QueryPerformanceCounter(&start);
    do
    {
        CONTEXT context __attribute__((aligned(16))) = { .ContextFlags = CONTEXT_FULL };
        ULONG64 used;
        void *module;
        int wrong;

        if (SuspendThread(thread) == (DWORD)-1) return printf("%s: SuspendThread failed: %lu\n", name, GetLastError()), 1;
        if (!GetThreadContext(thread, &context)) return printf("%s: GetThreadContext failed: %lu\n", name, GetLastError()), 1;
        samples++;
        if (!RtlPcToFileHeader((void *)context.Rip, &module)) outside++;
        // The thread may not have come to the small function yet. Each time takes 16 bytes.
        used = watched.stack - context.Rsp;
        if (used > room + 16 * (sent - watched.visits))
        {
            if (!wrong_stack++) printf("%s: the stack pointer is %p, and the program has %p\n", name, (void *)context.Rsp, (void *)watched.stack);
        }
        else if (!only_at && (wrong = wrong_registers(&context)))
        {
            if (!wrong_register++)
            {
                printf("%s: at %p, these registers aren't the program's:", name, (void *)context.Rip);
                for (int i = 0; i < 8; i++) if (wrong & (1 << i)) printf(" %s", names[i]);
                for (int i = 6; i < 16; i++) if (wrong & (1 << (i + 2))) printf(" xmm%d", i);
                printf("\n");
            }
        }
        if (only_at ? context.Rip == (ULONG64)only_at : samples & 1)
        {
            context.Rsp -= 8;
            *(ULONG64 *)context.Rsp = context.Rip;
            context.Rip = (ULONG64)visit;
            context.ContextFlags = CONTEXT_CONTROL;
            if (!SetThreadContext(thread, &context)) return printf("%s: SetThreadContext failed: %lu\n", name, GetLastError()), 1;
            sent++;
        }
        ResumeThread(thread);
        for (volatile int i = 0; i < PAUSE; i++) ;
        QueryPerformanceCounter(&now);
    } while (now.QuadPart - start.QuadPart < seconds * frequency.QuadPart);
    watched.stop = 1;
    if (WaitForSingleObject(thread, 5000)) return printf("%s: the thread doesn't end\n", name), 1;
    CloseHandle(thread);
    printf("%s: stopped %lld times in %lld rounds, wrong stack %lld, wrong registers %lld (at a place that isn't in a Windows module %lld); "
           "sent through the function %lld times, it ran %lld times; wrong results %lld, lost registers %lld\n",
           name, samples, watched.rounds, wrong_stack, wrong_register, outside, sent, watched.visits, watched.wrong_results, watched.lost_registers);
    return wrong_stack || wrong_register || sent != watched.visits || watched.wrong_results || watched.lost_registers;
}

#ifdef TWO_SIGNALS
extern const char fault[], breakpoint[];
static LONG64 exceptions, other_rounds, other_wrong;
static volatile LONG stop_others;
typedef ULONG (WINAPI *write_watch)(void *, ULONG, void *, SIZE_T, void *, void *, void *);

static LONG CALLBACK handle_exception(EXCEPTION_POINTERS *e)
{
    DWORD code = e->ExceptionRecord->ExceptionCode;
    ULONG64 *rip = &e->ContextRecord->Rip;

    if (code == EXCEPTION_ACCESS_VIOLATION && *rip == (ULONG64)fault) *rip = (ULONG64)breakpoint;
    else if (code == EXCEPTION_BREAKPOINT && *rip == (ULONG64)breakpoint) *rip += 1;
    else
    {
        printf("exception %08lx at %p, and only %p and %p are expected\n", code, (void *)*rip, fault, breakpoint);
        return EXCEPTION_CONTINUE_SEARCH;
    }
    InterlockedIncrement64(&exceptions);
    return EXCEPTION_CONTINUE_EXECUTION;
}

// The same call as ntdll's NAME, in a function of our own: movq %rcx,%r10; movl $number,%eax; syscall; ret
static void *direct(const char *name)
{
    static BYTE *room;
    const BYTE *original = (const BYTE *)GetProcAddress(GetModuleHandleA("ntdll"), name);
    BYTE *function = room;

    if (!function) function = VirtualAlloc(NULL, 0x1000, MEM_RESERVE | MEM_COMMIT, PAGE_EXECUTE_READWRITE);
    if (!function || memcmp(original, "\x4c\x8b\xd1\xb8", 4))
    {
        printf("there's no number for %s\n", name);
        exit(2);
    }
    memcpy(function, original, 8);
    memcpy(function + 8, "\x0f\x05\xc3", 3);
    room = function + 16;
    return function;
}

static DWORD WINAPI other(void *function)
{
    write_watch call = function;
    ULONG expected = call(0, 0, 0, 0, 0, 0, 0);

    while (!stop_others)
    {
        ((void (*)(void))fault)();
        if (call(0, 0, 0, 0, 0, 0, 0) != expected) InterlockedIncrement64(&other_wrong);
        InterlockedIncrement64(&other_rounds);
    }
    return 0;
}

int main(int argc, char **argv)
{
    double seconds = argc > 1 ? atof(argv[1]) : 3;
    void *query_time = direct("NtQuerySystemTime"), *get_write_watch = direct("NtGetWriteWatch");
    HANDLE others[3];
    LONG64 rounds;
    int wrong = 0;

    setvbuf(stdout, NULL, _IONBF, 0);
    AddVectoredExceptionHandler(1, handle_exception);
    for (int i = 0; i < 3; i++) others[i] = CreateThread(NULL, 0, other, get_write_watch, 0, NULL);
    wrong |= part("exceptions", (void *)fault, NULL, seconds, 0x8000, fault);
    rounds = watched.rounds;
    wrong |= part("direct system calls", query_time, get_write_watch, seconds, 32, NULL);
    stop_others = 1;
    if (WaitForMultipleObjects(3, others, TRUE, 5000)) return printf("the other threads don't end\n"), 1;
    rounds += other_rounds;
    printf("%lld exceptions in %lld rounds of all threads, %lld wrong results in the others\n", exceptions, rounds, other_wrong);
    return wrong || exceptions != 2 * rounds || other_wrong;
}
#else
int main(int argc, char **argv)
{
    HMODULE ntdll = GetModuleHandleA("ntdll");
    double seconds = argc > 1 ? atof(argv[1]) : 3;
    int wrong = 0;

    setvbuf(stdout, NULL, _IONBF, 0);
    wrong |= part("own code", NULL, NULL, seconds, 32, NULL);
    wrong |= part("system calls", (void *)GetProcAddress(ntdll, "NtQuerySystemTime"), (void *)GetProcAddress(ntdll, "NtGetWriteWatch"), seconds, 32, NULL);
    // Wine goes to macOS here by a way of its own, without a system call of Windows.
    wrong |= part("Unix calls", (void *)GetProcAddress(ntdll, "RtlGetSystemTimePrecise"), NULL, seconds, 1024, NULL);
    return wrong;
}
#endif
