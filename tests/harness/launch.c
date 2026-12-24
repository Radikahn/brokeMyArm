/* Starts the program under test with bma-hook loaded, then waits until it and
 * everything it started has exited, or the time limit passes.
 *
 *   bma-launch.exe                     run the command in config.txt
 *   bma-launch.exe --inject PID TID    load the DLL into a suspended process
 */
#include "common.h"
#include <shellapi.h>

static wchar_t session[BMA_PATH];

#define MAX_ARGS 256
static wchar_t *args[MAX_ARGS];
static int nargs;
static wchar_t cwd[BMA_PATH];
static ULONGLONG limit_ms = 60000;

static wchar_t *widen(const char *s)
{
    int n = MultiByteToWideChar(CP_UTF8, 0, s, -1, NULL, 0);
    wchar_t *w = malloc(n * sizeof *w);
    MultiByteToWideChar(CP_UTF8, 0, s, -1, w, n);
    return w;
}

static int read_config(void)
{
    wchar_t path[BMA_PATH];
    _snwprintf(path, BMA_PATH, L"%ls\\config.txt", session);
    FILE *f = _wfopen(path, L"rb");
    if (!f) return 0;
    static char line[16384];
    while (fgets(line, sizeof line, f)) {
        line[strcspn(line, "\r\n")] = 0;
        if (!strncmp(line, "arg=", 4) && nargs < MAX_ARGS) args[nargs++] = widen(line + 4);
        else if (!strncmp(line, "cwd=", 4)) wcsncpy(cwd, widen(line + 4), BMA_PATH - 1);
        else if (!strncmp(line, "limit_ms=", 9)) limit_ms = strtoull(line + 9, NULL, 10);
    }
    fclose(f);
    return nargs > 0;
}

/* Quotes one argument the way the C runtime of the child will unquote it. */
static void append_arg(wchar_t *cmd, size_t cap, const wchar_t *arg)
{
    size_t o = wcslen(cmd);
    int quote = !*arg || wcspbrk(arg, L" \t\"") != NULL;
    if (o && o + 1 < cap) cmd[o++] = L' ';
    if (quote && o + 1 < cap) cmd[o++] = L'"';
    size_t slashes = 0;
    for (const wchar_t *p = arg; *p && o + 4 < cap; p++) {
        if (*p == L'\\') {
            slashes++;
        } else {
            if (*p == L'"')
                for (size_t i = 0; i <= slashes && o + 4 < cap; i++) cmd[o++] = L'\\';
            slashes = 0;
        }
        cmd[o++] = *p;
    }
    if (quote) {
        for (size_t i = 0; i < slashes && o + 2 < cap; i++) cmd[o++] = L'\\';
        if (o + 1 < cap) cmd[o++] = L'"';
    }
    cmd[o] = 0;
}

#define MAX_TRACKED 256
static struct { DWORD pid; HANDLE handle; } tracked[MAX_TRACKED];
static int ntracked;

static void track(DWORD pid, HANDLE handle)
{
    if (ntracked < MAX_TRACKED) {
        tracked[ntracked].pid = pid;
        tracked[ntracked].handle = handle;
        ntracked++;
    }
}

static int find_tracked(DWORD pid)
{
    for (int i = 0; i < ntracked; i++)
        if (tracked[i].pid == pid && tracked[i].handle) return i;
    return -1;
}

static void report_exit(DWORD pid, DWORD main_pid)
{
    int i = find_tracked(pid);
    if (i < 0) return;
    DWORD code = 0;
    WaitForSingleObject(tracked[i].handle, 5000);
    GetExitCodeProcess(tracked[i].handle, &code);
    bma_event(session, "{\"event\":\"exit\",\"pid\":%lu,\"code\":%lu,\"main\":%s}",
              (unsigned long)pid, (unsigned long)code, pid == main_pid ? "true" : "false");
    CloseHandle(tracked[i].handle);
    tracked[i].handle = NULL;
}

/* Wine's own desktops in our job. The first program of a prefix that needs one starts it,
 * and it stays for as long as we do. */
static DWORD running_desktops(DWORD main_pid)
{
    DWORD found = 0;
    for (int i = 0; i < ntracked; i++) {
        wchar_t path[BMA_PATH], *name;
        DWORD length = BMA_PATH;
        if (!tracked[i].handle || tracked[i].pid == main_pid) continue;
        if (!QueryFullProcessImageNameW(tracked[i].handle, 0, path, &length)) continue;
        name = wcsrchr(path, L'\\');
        if (name && !_wcsicmp(name, L"\\explorer.exe")) found++;
    }
    return found;
}

static int run(void)
{
    static wchar_t cmd[32768];
    char text[4096];
    for (int i = 0; i < nargs; i++) append_arg(cmd, 32768, args[i]);

    HANDLE job = CreateJobObjectW(NULL, NULL);
    HANDLE port = CreateIoCompletionPort(INVALID_HANDLE_VALUE, NULL, 0, 1);
    JOBOBJECT_ASSOCIATE_COMPLETION_PORT assoc = {job, port};
    SetInformationJobObject(job, JobObjectAssociateCompletionPortInformation, &assoc, sizeof assoc);
    /* If this launcher dies, take the program with it. */
    JOBOBJECT_EXTENDED_LIMIT_INFORMATION limits = {0};
    limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
    SetInformationJobObject(job, JobObjectExtendedLimitInformation, &limits, sizeof limits);

    ULONGLONG start = GetTickCount64();
    wchar_t path[BMA_PATH];
    _snwprintf(path, BMA_PATH, L"%ls\\start", session);
    FILE *f = _wfopen(path, L"wb");
    if (f) {
        fprintf(f, "%llu\n", start);
        fclose(f);
    }

    STARTUPINFOW si = {sizeof si};
    PROCESS_INFORMATION pi;
    if (!CreateProcessW(NULL, cmd, NULL, NULL, TRUE, CREATE_SUSPENDED, NULL, *cwd ? cwd : NULL,
                        &si, &pi)) {
        bma_event(session, "{\"event\":\"start_failed\",\"error\":%lu,\"command\":%s}",
                  (unsigned long)GetLastError(), bma_json(text, sizeof text, cmd));
        return 126;
    }
    AssignProcessToJobObject(job, pi.hProcess);
    BOOL wow = FALSE;
    IsWow64Process(pi.hProcess, &wow);
    int injected = bma_inject(session, pi.hProcess, pi.hThread, pi.dwProcessId, pi.dwThreadId);
    bma_event(session, "{\"event\":\"start\",\"pid\":%lu,\"bits\":%d,\"injected\":%s,\"command\":%s}",
              (unsigned long)pi.dwProcessId, wow ? 32 : 64, injected ? "true" : "false",
              bma_json(text, sizeof text, cmd));
    track(pi.dwProcessId, pi.hProcess);
    ResumeThread(pi.hThread);
    CloseHandle(pi.hThread);

    DWORD main_code = 0;
    for (;;) {
        DWORD msg = 0;
        ULONG_PTR key;
        LPOVERLAPPED data = NULL;
        if (GetQueuedCompletionStatus(port, &msg, &key, &data, 100)) {
            DWORD pid = (DWORD)(ULONG_PTR)data;
            if (msg == JOB_OBJECT_MSG_NEW_PROCESS && find_tracked(pid) < 0) {
                HANDLE h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION | SYNCHRONIZE, FALSE, pid);
                if (h) track(pid, h);
            } else if (msg == JOB_OBJECT_MSG_EXIT_PROCESS ||
                       msg == JOB_OBJECT_MSG_ABNORMAL_EXIT_PROCESS) {
                if (pid == pi.dwProcessId && find_tracked(pid) >= 0)
                    GetExitCodeProcess(tracked[find_tracked(pid)].handle, &main_code);
                report_exit(pid, pi.dwProcessId);
            }
            continue; /* drain the queue before looking at the job */
        }
        JOBOBJECT_BASIC_ACCOUNTING_INFORMATION info;
        if (QueryInformationJobObject(job, JobObjectBasicAccountingInformation, &info, sizeof info,
                                      NULL) &&
            info.ActiveProcesses == running_desktops(pi.dwProcessId))
            break;
        if (GetTickCount64() - start >= limit_ms) {
            bma_event(session, "{\"event\":\"time_limit\",\"after_ms\":%llu}",
                      GetTickCount64() - start);
            TerminateJobObject(job, 1);
            return 124;
        }
    }
    if (find_tracked(pi.dwProcessId) >= 0) {
        GetExitCodeProcess(tracked[find_tracked(pi.dwProcessId)].handle, &main_code);
        report_exit(pi.dwProcessId, pi.dwProcessId);
    }
    bma_event(session, "{\"event\":\"done\",\"after_ms\":%llu}", GetTickCount64() - start);
    return (int)main_code;
}

int main(void)
{
    int argc;
    wchar_t **argv = CommandLineToArgvW(GetCommandLineW(), &argc);
    bma_module_dir(NULL, session);

    if (argc == 4 && !wcscmp(argv[1], L"--inject")) {
        DWORD pid = wcstoul(argv[2], NULL, 10), tid = wcstoul(argv[3], NULL, 10);
        HANDLE process = OpenProcess(PROCESS_ALL_ACCESS, FALSE, pid);
        HANDLE thread = OpenThread(THREAD_ALL_ACCESS, FALSE, tid);
        if (!process || !thread) return 1;
        return bma_inject(session, process, thread, pid, tid) ? 0 : 1;
    }
    if (!read_config()) {
        bma_event(session, "{\"event\":\"start_failed\",\"error\":0,\"command\":\"no config\"}");
        return 126;
    }
    return run();
}
