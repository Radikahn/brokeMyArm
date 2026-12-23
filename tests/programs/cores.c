// cores PID [SECONDS]: a macOS program that prints "PRIORITY ALL FAST": the highest priority
// among a program's busy threads, and how much of a processor core the program used, in
// percent, on all cores and on the fast ones.
#include <libproc.h>
#include <mach/mach_time.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/resource.h>
#include <unistd.h>

int main(int argc, char **argv)
{
    // macOS adds up a thread's time only now and then, so look at its load often instead.
    static struct { uint64_t id; double load; int priority; } threads[4096];
    static uint64_t ids[4096];
    struct proc_threadinfo thread;
    struct rusage_info_v6 a, b;
    int pid = argc > 1 ? atoi(argv[1]) : 0, known = 0, highest = 0;
    double seconds = argc > 2 ? atof(argv[2]) : 2;
    int looks = seconds * 20;

    if (proc_pid_rusage(pid, RUSAGE_INFO_V6, (rusage_info_t *)&a)) return 1;
    uint64_t start = mach_absolute_time();
    for (int look = 0; look < looks; look++) {
        usleep(50000);
        int count = proc_pidinfo(pid, PROC_PIDLISTTHREADS, 0, ids, sizeof ids) / (int)sizeof *ids, k;
        for (int i = 0; i < count; i++) {
            if (proc_pidinfo(pid, PROC_PIDTHREADINFO, ids[i], &thread, sizeof thread) != sizeof thread) continue;
            for (k = 0; k < known && threads[k].id != ids[i]; k++) ;
            if (k == 4096) continue;
            if (k == known) threads[known++].id = ids[i];
            threads[k].load += thread.pth_cpu_usage / 10.0 / looks;
            threads[k].priority = thread.pth_priority;
        }
    }
    if (proc_pid_rusage(pid, RUSAGE_INFO_V6, (rusage_info_t *)&b)) return 1;
    double percent = 100.0 / (mach_absolute_time() - start);
    for (int k = 0; k < known; k++) {
        if (threads[k].load >= 5 && threads[k].priority > highest) highest = threads[k].priority;
        if (getenv("CORES_THREADS") && threads[k].load >= 0.5) fprintf(stderr, "thread %llu: load %.1f%%, priority %d\n", threads[k].id, threads[k].load, threads[k].priority);
    }
    printf("%d %.0f %.0f\n", highest, (b.ri_user_time + b.ri_system_time - a.ri_user_time - a.ri_system_time) * percent,
           (b.ri_user_ptime + b.ri_system_ptime - a.ri_user_ptime - a.ri_system_ptime) * percent);
}
