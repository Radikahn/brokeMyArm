// Starts another program, like a launcher does.
//
//   starts_program.exe stay|end PROGRAM            by its path
//   starts_program.exe stay|end PROGRAM CLAIM      with a command line that names CLAIM instead
//
// PROGRAM runs in C:\windows, so that nothing can find it by its folder.
#include <windows.h>
#include <stdio.h>
#include <string.h>

int main(int argc, char **argv)
{
    STARTUPINFOA startup = { sizeof(startup) };
    PROCESS_INFORMATION process;
    char command[1024];

    if (argc < 3) return 64;
    snprintf(command, sizeof(command), "\"%s\" argument", argc > 3 ? argv[3] : argv[2]);
    if (!CreateProcessA(argv[2], command, NULL, NULL, FALSE, 0, NULL, "C:\\windows", &startup, &process)) {
        printf("couldn't start %s: %lu\n", argv[2], GetLastError());
        return 1;
    }
    printf("started %s\n", argv[2]);
    fflush(stdout);
    if (!strcmp(argv[1], "stay")) Sleep(INFINITE);
    return 0;
}
