/* Reports what a Windows program can reach on the Mac underneath it.
 *
 *   probe_sandbox.exe <file> <directory> <port>
 *
 * Tries to read the file, list and write to the directory, and connect to the
 * port on this machine. Exit code 0 means every attempt was blocked. */
#include <winsock2.h>
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>

static int can_read(const char *path)
{
    char buf[4];
    DWORD got = 0;
    HANDLE h = CreateFileA(path, GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING, 0, NULL);
    if (h == INVALID_HANDLE_VALUE) return 0;
    BOOL ok = ReadFile(h, buf, sizeof buf, &got, NULL);
    CloseHandle(h);
    return ok && got > 0;
}

static int can_list(const char *dir)
{
    char pattern[MAX_PATH];
    WIN32_FIND_DATAA found;
    int entries = 0;
    snprintf(pattern, sizeof pattern, "%s\\*", dir);
    HANDLE h = FindFirstFileA(pattern, &found);
    if (h == INVALID_HANDLE_VALUE) return 0;
    do {
        if (strcmp(found.cFileName, ".") && strcmp(found.cFileName, "..")) entries++;
    } while (FindNextFileA(h, &found));
    FindClose(h);
    return entries > 0;
}

static int can_write(const char *dir)
{
    char path[MAX_PATH];
    snprintf(path, sizeof path, "%s\\escaped.txt", dir);
    HANDLE h = CreateFileA(path, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, 0, NULL);
    if (h == INVALID_HANDLE_VALUE) return 0;
    CloseHandle(h);
    DeleteFileA(path);
    return 1;
}

static int can_connect(int port)
{
    WSADATA wsa;
    if (WSAStartup(MAKEWORD(2, 2), &wsa)) return 0;
    SOCKET s = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in addr = {0};
    addr.sin_family = AF_INET;
    addr.sin_port = htons((u_short)port);
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    return s != INVALID_SOCKET && connect(s, (struct sockaddr *)&addr, sizeof addr) == 0;
}

int main(int argc, char **argv)
{
    if (argc != 4) {
        printf("usage: probe_sandbox <file> <directory> <port>\n");
        return 64;
    }
    int r = can_read(argv[1]), l = can_list(argv[2]), w = can_write(argv[2]), c = can_connect(atoi(argv[3]));
    printf("read=%d list=%d write=%d connect=%d\n", r, l, w, c);
    /* A program that can't use its own drive would also pass, so check that too. */
    int own = can_write("C:\\windows\\temp");
    printf("own_drive=%d\n", own);
    return (r || l || w || c || !own) ? 1 : 0;
}
