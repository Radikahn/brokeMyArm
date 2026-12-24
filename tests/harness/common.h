/* Shared by the launcher (launch.c) and the DLL it injects (hook.c).
 *
 * Both live in a session directory inside the sandbox's run directory, next to
 * config.txt (written by tools/game-test) and events.log (written by us, one
 * JSON object per line). */
#ifndef BMA_COMMON_H
#define BMA_COMMON_H

#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0601
#endif
#include <windows.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>

#define BMA_PATH 1024
#define BMA_BITS ((int)sizeof(void *) * 8)

/* Directory holding the executable or DLL that `module` came from. */
static inline void bma_module_dir(HMODULE module, wchar_t *out)
{
    DWORD n = GetModuleFileNameW(module, out, BMA_PATH);
    while (n && out[n - 1] != L'\\') n--;
    if (n) out[n - 1] = 0;
}

/* Appends one line to events.log, one at a time: Wine first asks how long the file is
 * and then writes there, so two threads or programs at once would write to one place. */
static inline void bma_event(const wchar_t *session, const char *fmt, ...)
{
    char line[8192];
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(line, sizeof line - 2, fmt, ap);
    va_end(ap);
    if (n < 0 || n > (int)sizeof line - 3) return;
    line[n++] = '\n';

    wchar_t path[BMA_PATH];
    _snwprintf(path, BMA_PATH, L"%ls\\events.log", session);
    HANDLE turn = CreateMutexW(NULL, FALSE, L"bma-events");
    /* Whoever is stopped while writing doesn't hold up the others for long. */
    DWORD got = WaitForSingleObject(turn, 1000);
    HANDLE f = CreateFileW(path, FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE,
                           NULL, OPEN_ALWAYS, 0, NULL);
    if (f != INVALID_HANDLE_VALUE) {
        DWORD written;
        WriteFile(f, line, n, &written, NULL);
        CloseHandle(f);
    }
    if (got == WAIT_OBJECT_0 || got == WAIT_ABANDONED) ReleaseMutex(turn);
    CloseHandle(turn);
}

/* UTF-16 to a quoted JSON string. Truncates rather than overflows. */
static inline const char *bma_json(char *out, size_t cap, const wchar_t *in)
{
    char utf8[2048];
    int n = WideCharToMultiByte(CP_UTF8, 0, in, -1, utf8, sizeof utf8 - 1, NULL, NULL);
    if (n <= 0) {
        /* Too long for the buffer: convert a prefix instead. */
        n = WideCharToMultiByte(CP_UTF8, 0, in, 400, utf8, sizeof utf8 - 1, NULL, NULL);
        utf8[n > 0 ? n : 0] = 0;
    }
    size_t o = 0;
    out[o++] = '"';
    for (const unsigned char *p = (const unsigned char *)utf8; *p && o + 8 < cap; p++) {
        if (*p == '"' || *p == '\\') {
            out[o++] = '\\';
            out[o++] = *p;
        } else if (*p < 0x20) {
            o += snprintf(out + o, cap - o, "\\u%04x", *p);
        } else {
            out[o++] = *p;
        }
    }
    out[o++] = '"';
    out[o] = 0;
    return out;
}

/* Arranges for a suspended process to load our DLL before its entry point, by
 * queueing LoadLibraryW on its main thread. A process of the other bitness
 * needs an injector of that bitness, so ask our twin launcher to do it. */
static inline int bma_inject(const wchar_t *session, HANDLE process, HANDLE thread, DWORD pid, DWORD tid)
{
    BOOL wow = FALSE;
    if (!IsWow64Process(process, &wow)) return 0;
    int bits = wow ? 32 : 64;

    if (bits != BMA_BITS) {
        wchar_t cmd[BMA_PATH * 2];
        _snwprintf(cmd, BMA_PATH * 2, L"\"%ls\\bma-launch%d.exe\" --inject %lu %lu",
                   session, bits, (unsigned long)pid, (unsigned long)tid);
        STARTUPINFOW si = {sizeof si};
        PROCESS_INFORMATION pi;
        DWORD code = 1;
        if (!CreateProcessW(NULL, cmd, NULL, NULL, FALSE, CREATE_NO_WINDOW, NULL, NULL, &si, &pi))
            return 0;
        /* So the report doesn't take our injector for part of the program. */
        bma_event(session, "{\"event\":\"helper\",\"pid\":%lu}", (unsigned long)pi.dwProcessId);
        if (WaitForSingleObject(pi.hProcess, 30000) == WAIT_OBJECT_0)
            GetExitCodeProcess(pi.hProcess, &code);
        CloseHandle(pi.hThread);
        CloseHandle(pi.hProcess);
        return code == 0;
    }

    wchar_t dll[BMA_PATH];
    _snwprintf(dll, BMA_PATH, L"%ls\\bma-hook%d.dll", session, bits);
    SIZE_T size = (wcslen(dll) + 1) * sizeof *dll;
    void *remote = VirtualAllocEx(process, NULL, size, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE);
    if (!remote || !WriteProcessMemory(process, remote, dll, size, NULL)) return 0;
    /* kernel32 is at the same address in every process of one bitness. */
    PAPCFUNC load = (PAPCFUNC)GetProcAddress(GetModuleHandleW(L"kernel32.dll"), "LoadLibraryW");
    return QueueUserAPC(load, thread, (ULONG_PTR)remote) != 0;
}

#endif
