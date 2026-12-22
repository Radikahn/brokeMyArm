/* Checks that a drive behaves like a disk that a launcher can keep games on.
 *
 *   probe_drive.exe <drive letter> [read-only | big]
 *
 * Prints one line per check, "ok" or "FAIL", and what the drive says about itself.
 * With "read-only" the files can't be changed, so only the first part runs. "big"
 * adds a file of more than 4 GB, which takes no space where the disk has sparse
 * files. Exit code 0 means everything passed. */
#include <windows.h>
#include <winioctl.h>
#include <stdio.h>
#include <string.h>
#include <wchar.h>

static int failed;

static void check(int ok, const char *what)
{
    DWORD error = GetLastError();
    if (ok) printf("ok    %s\n", what);
    else printf("FAIL  %s (error %lu)\n", what, error);
    if (!ok) failed = 1;
    fflush(stdout);
}

static int write_file(const WCHAR *path, const char *text)
{
    DWORD done = 0;
    HANDLE h = CreateFileW(path, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, 0, NULL);
    if (h == INVALID_HANDLE_VALUE) return 0;
    int ok = WriteFile(h, text, strlen(text), &done, NULL) && done == strlen(text);
    return CloseHandle(h) && ok;
}

static int has_text(const WCHAR *path, const char *text)
{
    char buffer[64] = "";
    DWORD done = 0;
    HANDLE h = CreateFileW(path, GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING, 0, NULL);
    if (h == INVALID_HANDLE_VALUE) return 0;
    ReadFile(h, buffer, sizeof buffer - 1, &done, NULL);
    CloseHandle(h);
    return strcmp(buffer, text) == 0;
}

static int exists(const WCHAR *path) { return GetFileAttributesW(path) != INVALID_FILE_ATTRIBUTES; }

/* Names in a folder, without "." and "..". */
static int count(const WCHAR *folder)
{
    WCHAR pattern[600];
    WIN32_FIND_DATAW found;
    int entries = 0;
    swprintf(pattern, 600, L"%ls\\*", folder);
    HANDLE h = FindFirstFileW(pattern, &found);
    if (h == INVALID_HANDLE_VALUE) return -1;
    do {
        if (wcscmp(found.cFileName, L".") && wcscmp(found.cFileName, L"..")) entries++;
    } while (FindNextFileW(h, &found));
    FindClose(h);
    return entries;
}

static void about(const WCHAR *root)
{
    static const char *types[] = { "unknown", "no root", "removable", "fixed", "remote", "cdrom", "ramdisk" };
    WCHAR label[64] = L"", system[32] = L"", volume[64] = L"", top[64] = L"";
    DWORD serial = 0, longest = 0, flags = 0;
    ULARGE_INTEGER free_bytes = {{0}}, total = {{0}};

    UINT type = GetDriveTypeW(root);
    printf("type=%s\n", type < 7 ? types[type] : "?");
    check(type == DRIVE_FIXED, "it's a fixed disk");
    check((GetLogicalDrives() >> (root[0] - 'A')) & 1, "it's in the list of drives");
    check(GetVolumeInformationW(root, label, 64, &serial, &longest, &flags, system, 32), "it has volume information");
    printf("label=\"%ls\" serial=%08lx longest name=%lu flags=%lx file system=%ls\n", label, serial, longest, flags, system);
    check(serial != 0, "it has a serial number");
    check(GetDiskFreeSpaceExW(root, &free_bytes, &total, NULL) && free_bytes.QuadPart > 0 && free_bytes.QuadPart <= total.QuadPart, "free space is believable");
    printf("free=%llu MB total=%llu MB\n", free_bytes.QuadPart >> 20, total.QuadPart >> 20);
    check(GetVolumeNameForVolumeMountPointW(root, volume, 64), "it has a volume name");
    check(GetVolumePathNameW(root, top, 64) && !wcscmp(top, root), "it's the top of its volume");
}

static void moving(const WCHAR *base)
{
    WCHAR a[600], b[600], inner[600], other[600], temp[300];
    swprintf(a, 600, L"%ls\\downloading", base);
    swprintf(b, 600, L"%ls\\common", base);
    CreateDirectoryW(a, NULL);
    swprintf(inner, 600, L"%ls\\game.exe", a);
    write_file(inner, "game");
    check(MoveFileW(a, b) && !exists(a), "a folder moves within the drive");
    swprintf(inner, 600, L"%ls\\GAME.EXE", b);
    check(has_text(inner, "game"), "names ignore case");

    /* Launchers replace files with the new version in one step. */
    swprintf(a, 600, L"%ls\\new", b);
    write_file(a, "update");
    check(MoveFileExW(a, inner, MOVEFILE_REPLACE_EXISTING) && has_text(inner, "update"), "a file replaces another");

    GetTempPathW(300, temp);
    swprintf(other, 600, L"%lsprobe-drive.tmp", temp);
    DeleteFileW(other);
    check(MoveFileExW(inner, other, MOVEFILE_COPY_ALLOWED) && has_text(other, "update") && !exists(inner), "a file moves to C:");
    check(MoveFileExW(other, inner, MOVEFILE_COPY_ALLOWED) && has_text(inner, "update") && !exists(other), "a file moves back from C:");
    check(CopyFileW(inner, a, TRUE) && has_text(a, "update"), "a file is copied");

    check(SetFileAttributesW(a, FILE_ATTRIBUTE_HIDDEN)
          && (GetFileAttributesW(a) & FILE_ATTRIBUTE_HIDDEN), "a file can be hidden");
    SetFileAttributesW(a, FILE_ATTRIBUTE_NORMAL);
    int entries = count(b);
    printf("entries=%d\n", entries);
    check(entries == 2, "a folder lists only its own files");
}

static void big_file(const WCHAR *base)
{
    WCHAR path[600];
    LARGE_INTEGER size = { .QuadPart = 5LL << 30 }, now;
    DWORD done;
    swprintf(path, 600, L"%ls\\big.pak", base);
    HANDLE h = CreateFileW(path, GENERIC_READ | GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, 0, NULL);
    DeviceIoControl(h, FSCTL_SET_SPARSE, NULL, 0, NULL, 0, &done, NULL);
    int ok = SetFilePointerEx(h, size, NULL, FILE_BEGIN) && SetEndOfFile(h) && GetFileSizeEx(h, &now) && now.QuadPart == size.QuadPart;
    size.QuadPart -= 4;
    ok = ok && SetFilePointerEx(h, size, NULL, FILE_BEGIN) && WriteFile(h, "tail", 4, &done, NULL) && done == 4;
    check(ok, "a file can be bigger than 4 GB");
    CloseHandle(h);
    DeleteFileW(path);
}

static void long_path(const WCHAR *base)
{
    WCHAR path[600];
    int length = swprintf(path, 600, L"\\\\?\\%ls", base), ok = 1;
    while (length < 400) {
        length += swprintf(path + length, 600 - length, L"\\a folder with quite a long name");
        ok = ok && CreateDirectoryW(path, NULL);
    }
    swprintf(path + length, 600 - length, L"\\file.txt");
    check(ok && write_file(path, "deep") && has_text(path, "deep"), "a path can have 400 characters");
    DeleteFileW(path);
    for (;;) {
        *wcsrchr(path, '\\') = 0;
        if ((int)wcslen(path) <= (int)wcslen(base) + 4) break;
        RemoveDirectoryW(path);
    }
}

static void watching(const WCHAR *base)
{
    WCHAR path[600];
    char buffer[4096];
    DWORD done = 0;
    OVERLAPPED o = { .hEvent = CreateEventW(NULL, TRUE, FALSE, NULL) };
    HANDLE h = CreateFileW(base, FILE_LIST_DIRECTORY, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING,
                           FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OVERLAPPED, NULL);
    int ok = h != INVALID_HANDLE_VALUE && ReadDirectoryChangesW(h, buffer, sizeof buffer, TRUE, FILE_NOTIFY_CHANGE_FILE_NAME, NULL, &o, NULL);
    swprintf(path, 600, L"%ls\\appeared.txt", base);
    write_file(path, "new");
    ok = ok && WaitForSingleObject(o.hEvent, 5000) == WAIT_OBJECT_0 && GetOverlappedResult(h, &o, &done, FALSE);
    check(ok, "a watched folder reports a new file");
    CancelIo(h);
    CloseHandle(h);
    DeleteFileW(path);
}

int main(int argc, char **argv)
{
    if (argc < 2) {
        printf("usage: probe_drive <drive letter> [read-only | big]\n");
        return 64;
    }
    WCHAR root[4] = { argv[1][0], ':', '\\', 0 }, base[64], path[600];
    const char *mode = argc > 2 ? argv[2] : "";
    about(root);
    swprintf(base, 64, L"%lsprobe-drive", root);
    if (!strcmp(mode, "read-only")) {
        check(!CreateDirectoryW(base, NULL), "nothing can be written");
        return failed;
    }
    check(CreateDirectoryW(base, NULL), "a folder can be made");
    moving(base);
    if (!strcmp(mode, "big")) big_file(base);
    long_path(base);
    watching(base);
    swprintf(path, 600, L"%ls\\common\\new", base);
    DeleteFileW(path);
    swprintf(path, 600, L"%ls\\common\\GAME.EXE", base);
    DeleteFileW(path);
    swprintf(path, 600, L"%ls\\common", base);
    RemoveDirectoryW(path);
    check(RemoveDirectoryW(base), "the folder can be deleted");
    return failed;
}
