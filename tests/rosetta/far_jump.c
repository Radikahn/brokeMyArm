/* Shows a Rosetta 2 bug without Wine: once a thread has written to memory that
 * was already run as code, the target of a far jump between a 32-bit and a
 * 64-bit code segment can run in the mode of the code that jumped. A far return
 * to the same place is fine.
 *
 *   clang -arch x86_64 -O1 -Wl,-pagezero_size,0x1000 -o far_jump far_jump.c
 *   ./far_jump jump            fails on macOS 27.3 on Apple silicon
 *   ./far_jump return          passes
 *   ./far_jump jump thread     fails too, with the code rewritten by a second thread
 *   ./far_jump return thread   passes
 *
 * An Intel Mac should pass all four, but we have none to try it on.
 *
 * The program runs a loop of 32-bit code through a 32-bit code segment. Each
 * round calls a function in a writable and executable page, writes to that
 * page, and then makes a round trip into 64-bit code and back, either with far
 * jumps or with far returns. With "thread", the 32-bit loop only makes the round
 * trips, and a second, purely 64-bit thread rewrites and runs a function of its
 * own.
 *
 * When it fails, the 64-bit code runs as 32-bit code (or the other way round)
 * and faults at its first instruction, which means something else in that mode.
 */
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/ucontext.h>
#include <unistd.h>
#include <architecture/i386/table.h>
#include <i386/user_ldt.h>

/* Everything the 32-bit code touches is below 4 GB, at fixed addresses. */
#define CODE32   0x20000000u   /* the 32-bit loop */
#define CODE64   0x20010000u   /* the 64-bit side of the round trip */
#define WRITABLE 0x20020000u   /* writable and executable page */
#define STACK32  0x20030000u
#define DATA     0x20040000u   /* struct shared, below */

struct shared
{
    unsigned int  cs32;        /* 0x00: 32-bit code selector */
    unsigned int  cs64;        /* 0x04 */
    unsigned int  rounds;      /* 0x08 */
    unsigned int  use_jump;    /* 0x0c: far jumps instead of far returns */
    unsigned int  rewrite;     /* 0x10: call and write to the writable page each round */
    unsigned int  returns;     /* 0x14: round trips that came back to 32-bit code */
    unsigned long trips;       /* 0x18: round trips that reached 64-bit code */
    unsigned long host_rsp;    /* 0x20 */
    unsigned int  far_ptr[2];  /* 0x28: CODE64 and cs64, for the indirect far jump */
};

__asm__(
".text\n"
".globl _code32_start\n.globl _code32_end\n.globl _code64_start\n.globl _code64_end\n.globl _run32\n"

".code32\n"
"_code32_start:\n"
"    movl 0x20040008, %ebx\n"           /* rounds */
"1:  cmpl $0, 0x20040010\n"
"    je 2f\n"
"    movl $0x20020000, %eax\n"
"    call *%eax\n"                      /* run the function in the writable page */
"    incl 0x20020800\n"                 /* write to that page */
"2:  movl $1, %eax\n"
"    call to_64\n"                      /* round trip into 64-bit code */
"    incl 0x20040014\n"                 /* as 64-bit code this address is relative, and it faults */
"    decl %ebx\n"
"    jnz 1b\n"
"    xorl %eax, %eax\n"
"    call to_64\n"                      /* eax = 0: leave */
"to_64:\n"
"    cmpl $0, 0x2004000c\n"
"    je 3f\n"
"    ljmpl *0x20040028\n"               /* far jump to 64-bit code */
"3:  pushl 0x20040004\n"
"    pushl $0x20010000\n"
"    lretl\n"                           /* far return to 64-bit code */
"_code32_end:\n"

".code64\n"
"_code64_start:\n"                      /* the stack still holds the 32-bit return address */
"    movl 0x100(%rip), %edx\n"          /* as 32-bit code this reads address 0x100, and it faults */
"    movl $0x20040000, %r8d\n"
"    incq 0x18(%r8)\n"
"    testl %eax, %eax\n"
"    jz 5f\n"
"    cmpl $0, 0x0c(%r8)\n"
"    je 4f\n"
"    popq %rax\n"                       /* 32-bit return address and 4 bytes above it */
"    subq $4, %rsp\n"                   /* keep those 4 bytes */
"    movl %eax, -16(%rsp)\n"
"    movl 0(%r8), %eax\n"
"    movl %eax, -12(%rsp)\n"
"    ljmpl *-16(%rsp)\n"                /* far jump back to 32-bit code */
"4:  movl 0(%r8), %eax\n"
"    movl (%rsp), %edx\n"
"    movl %eax, (%rsp)\n"               /* return address becomes the selector... */
"    movl %edx, -4(%rsp)\n"             /* ...with the address below it */
"    subq $4, %rsp\n"
"    lretl\n"                           /* far return back to 32-bit code */
"5:  movq 0x20(%r8), %rsp\n"
"    popq %r15\n    popq %r14\n    popq %r13\n    popq %r12\n    popq %rbx\n    popq %rbp\n"
"    ret\n"
"_code64_end:\n"

"_run32:\n"                             /* enter the 32-bit loop with a far return */
"    pushq %rbp\n    pushq %rbx\n    pushq %r12\n    pushq %r13\n    pushq %r14\n    pushq %r15\n"
"    movl $0x20040000, %r8d\n"
"    movq %rsp, 0x20(%r8)\n"
"    movl $0x20038000, %esp\n"
"    movl 0(%r8), %eax\n"
"    pushq %rax\n"
"    pushq $0x20000000\n"
"    lretq\n"
);

extern char code32_start[], code32_end[], code64_start[], code64_end[];
extern void run32(void);

static struct shared *shared = (struct shared *)(unsigned long)DATA;

static void *map(unsigned int addr, int prot)
{
    void *p = mmap((void *)(unsigned long)addr, 0x10000, prot, MAP_FIXED | MAP_PRIVATE | MAP_ANON, -1, 0);
    if (p == MAP_FAILED) { perror("mmap"); exit(2); }
    return p;
}

static void on_fault(int sig, siginfo_t *info, void *context)
{
    ucontext_t *uc = context;
    unsigned long long rip = uc->uc_mcontext->__ss.__rip, cs = uc->uc_mcontext->__ss.__cs;
    char buf[300];
    int n = snprintf(buf, sizeof(buf),
        "FAIL after %lu round trips: signal %d at address 0x%llx, which is %s-bit code, with the %s-bit selector 0x%llx\n",
        shared->trips, sig, rip, rip - CODE64 < 0x10000 ? "64" : "32", cs == shared->cs64 ? "64" : "32", cs);
    write(1, buf, n);
    _exit(1);
}

/* 64-bit code only: keeps rewriting and running one small function. */
static void *rewriting_thread(void *arg)
{
    unsigned char *code = mmap(NULL, 0x4000, PROT_READ | PROT_WRITE | PROT_EXEC, MAP_PRIVATE | MAP_ANON, -1, 0);
    unsigned int i;
    for (i = 0; ; i++) {
        code[0] = 0xb8; memcpy(code + 1, &i, 4); code[5] = 0xc3;    /* mov $i,%eax; ret */
        if (((unsigned int (*)(void))code)() != i) abort();
        usleep(1);
    }
    return NULL;
}

int main(int argc, char **argv)
{
    static const unsigned char flat_code32[8] = { 0xff, 0xff, 0, 0, 0, 0xfb, 0xcf, 0 };  /* base 0, limit 4 GB, ring 3 */
    int use_jump = argc > 1 && !strcmp(argv[1], "jump");
    int thread = argc > 2 && !strcmp(argv[2], "thread");
    struct sigaction sa = { .sa_sigaction = on_fault, .sa_flags = SA_SIGINFO | SA_ONSTACK };
    stack_t alt = { .ss_sp = malloc(0x10000), .ss_size = 0x10000 };
    union ldt_entry entry;
    unsigned short cs64;
    unsigned char *page;

    if (argc < 2 || (!use_jump && strcmp(argv[1], "return"))) {
        fprintf(stderr, "usage: %s jump|return [thread]\n", argv[0]);
        return 2;
    }
    sigaltstack(&alt, NULL);
    sigaction(SIGSEGV, &sa, NULL);
    sigaction(SIGBUS, &sa, NULL);
    sigaction(SIGILL, &sa, NULL);

    memcpy(&entry, flat_code32, sizeof(entry));
    if (i386_set_ldt(32, &entry, 1) < 0) { perror("i386_set_ldt"); return 2; }
    __asm__("movw %%cs,%0" : "=m" (cs64));

    map(DATA, PROT_READ | PROT_WRITE);
    map(STACK32, PROT_READ | PROT_WRITE);
    shared->cs32 = (32 << 3) | 7;
    shared->cs64 = cs64;
    shared->rounds = thread ? 3000000 : 100;
    shared->use_jump = use_jump;
    shared->rewrite = !thread;
    shared->far_ptr[0] = CODE64;
    shared->far_ptr[1] = cs64;

    memcpy(map(CODE32, PROT_READ | PROT_WRITE), code32_start, code32_end - code32_start);
    mprotect((void *)(unsigned long)CODE32, 0x10000, PROT_READ | PROT_EXEC);
    memcpy(map(CODE64, PROT_READ | PROT_WRITE), code64_start, code64_end - code64_start);
    mprotect((void *)(unsigned long)CODE64, 0x10000, PROT_READ | PROT_EXEC);
    page = map(WRITABLE, PROT_READ | PROT_WRITE | PROT_EXEC);
    page[0] = 0xc3;   /* ret */

    if (thread) {
        pthread_t t;
        pthread_create(&t, NULL, rewriting_thread, NULL);
        usleep(10000);
    }
    run32();
    printf("PASS %lu round trips with far %s\n", shared->trips, use_jump ? "jumps" : "returns");
    return 0;
}
