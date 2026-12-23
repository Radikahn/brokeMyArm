// cores PID [SECONDS]: a macOS program that prints "PRIORITY ALL FAST": the highest priority
// among a program's threads that ran, and how much of a processor core it used, in percent, on
// all cores and on the fast ones.
#include <libproc.h>
#include <mach/mach_time.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/resource.h>
#include <unistd.h>

int main(int argc, char **argv)
{
    static uint64_t ids[4096], before[4096];
    struct proc_threadinfo thread;
    struct rusage_info_v6 a, b;
    mach_timebase_info_data_t timebase;
    int pid = argc > 1 ? atoi(argv[1]) : 0, highest = 0;
    double seconds = argc > 2 ? atof(argv[2]) : 2;

    int count = proc_pidinfo(pid, PROC_PIDLISTTHREADS, 0, ids, sizeof ids) / (int)sizeof *ids;
    for (int i = 0; i < count; i++)
        if (proc_pidinfo(pid, PROC_PIDTHREADINFO, ids[i], &thread, sizeof thread) == sizeof thread) before[i] = thread.pth_user_time;
    if (proc_pid_rusage(pid, RUSAGE_INFO_V6, (rusage_info_t *)&a)) return 1;
    usleep(seconds * 1e6);
    if (proc_pid_rusage(pid, RUSAGE_INFO_V6, (rusage_info_t *)&b)) return 1;
    // Those that have started since count too.
    int now = proc_pidinfo(pid, PROC_PIDLISTTHREADS, 0, ids + count, sizeof ids - count * sizeof *ids) / (int)sizeof *ids;
    for (int i = 0; i < now; i++) {
        uint64_t old = 0;
        for (int j = 0; j < count; j++) if (ids[j] == ids[count + i]) old = before[j];
        if (proc_pidinfo(pid, PROC_PIDTHREADINFO, ids[count + i], &thread, sizeof thread) != sizeof thread) continue;
        // One that hardly works doesn't matter. This time is in ns.
        if (thread.pth_user_time - old > seconds * 1e7 && thread.pth_priority > highest) highest = thread.pth_priority;
    }
    mach_timebase_info(&timebase);
    double percent = 100.0 * timebase.numer / timebase.denom / (seconds * 1e9);
    printf("%d %.0f %.0f\n", highest, (b.ri_user_time + b.ri_system_time - a.ri_user_time - a.ri_system_time) * percent,
           (b.ri_user_ptime + b.ri_system_ptime - a.ri_user_ptime - a.ri_system_ptime) * percent);
}
