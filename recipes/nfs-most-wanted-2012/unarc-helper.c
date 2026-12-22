/* Calls FreeArcExtract in the installer's own unarc.dll, the way the installer's
 * script does, so the FreeArc archives can be unpacked without running the
 * installer's user interface.
 *
 *   unarc-helper.exe UNARC_DLL COMMAND [ARGS...]
 *   unarc-helper.exe C:\unarc.dll l Z:\path\data0.bin
 *   unarc-helper.exe C:\unarc.dll x -o+ -dpC:\Games\NFSMW\ Z:\path\data0.bin
 */
#include <windows.h>
#include <stdio.h>
#include <string.h>

typedef int __stdcall callback_fn(char *what, int int1, int int2, char *str);
typedef int __cdecl extract_fn(callback_fn *callback, ...);

static int verbose;
static long long written_mb;
static int files;

static int __stdcall on_event(char *what, int int1, int int2, char *str)
{
    if (!strcmp(what, "filename")) {
        files++;
        if (verbose) printf("%s\n", str);
    } else if (!strcmp(what, "origsize")) {
        printf("unpacked size: %d MB\n", int1);
    } else if (!strcmp(what, "write")) {
        if (int1 / 512 != written_mb / 512) printf("written: %d MB, %d files\n", int1, files);
        written_mb = int1;
    } else if (strcmp(what, "read") && strcmp(what, "total_files") && strcmp(what, "quit")) {
        printf("%s %d %d %s\n", what, int1, int2, str ? str : "");
    }
    fflush(stdout);
    return 1;
}

int main(int argc, char **argv)
{
    char *a[11] = {0};
    HMODULE dll;
    extract_fn *extract;
    int i, n = 0, result;

    if (argc < 3 || argc > 13) {
        fprintf(stderr, "usage: unarc-helper UNARC_DLL [-v] COMMAND [ARGS...]\n");
        return 64;
    }
    for (i = 2; i < argc; i++) {
        if (i == 2 && !strcmp(argv[i], "-v")) verbose = 1;
        else if (n < 10) a[n++] = argv[i];
    }
    for (i = n; i < 11; i++) a[i] = "";

    dll = LoadLibraryA(argv[1]);
    if (!dll) { fprintf(stderr, "cannot load %s: error %lu\n", argv[1], GetLastError()); return 2; }
    extract = (extract_fn *)GetProcAddress(dll, "FreeArcExtract");
    if (!extract) { fprintf(stderr, "no FreeArcExtract in %s\n", argv[1]); return 2; }

    result = extract(on_event, a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7], a[8], a[9], a[10]);
    printf("FreeArcExtract returned %d, %d files\n", result, files);
    return result == 0 ? 0 : 1;
}
