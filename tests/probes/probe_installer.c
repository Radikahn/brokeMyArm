/* A tiny installer. Copies the file next to it called payload.bin (or setup-1.bin,
 * as the data files of real installers are called) to
 * "C:\Program Files\<name>\bin\play.exe", adds an uninstaller, and makes a
 * shortcut in the Start menu, as real installers do. Opens no window. A file
 * next to it called into.txt names another folder than "C:\Program Files".
 *
 *   probe_installer.exe [NAME]      default: Test Game */
#define COBJMACROS
#include <windows.h>
#include <shlobj.h>
#include <stdio.h>

static int fail(const char *what)
{
    printf("FAIL %s error=%lu\n", what, GetLastError());
    return 1;
}

int main(int argc, char **argv)
{
    const char *name = argc > 1 ? argv[1] : "Test Game";
    char source[MAX_PATH], folder[MAX_PATH], game[MAX_PATH], path[MAX_PATH], menu[MAX_PATH];
    WCHAR wide[MAX_PATH];

    GetModuleFileNameA(NULL, source, sizeof(source));
    strcpy(strrchr(source, '\\') + 1, "payload.bin");
    char into[MAX_PATH] = "C:\\Program Files";
    snprintf(path, sizeof(path), "%.*sinto.txt", (int)(strlen(source) - strlen("payload.bin")), source);
    FILE *choice = fopen(path, "r");
    if (choice) {
        if (fgets(into, sizeof(into), choice)) into[strcspn(into, "\r\n")] = 0;
        fclose(choice);
    }
    if (GetFileAttributesA(source) == INVALID_FILE_ATTRIBUTES) strcpy(strrchr(source, '\\') + 1, "setup-1.bin");
    snprintf(folder, sizeof(folder), "%s\\%s", into, name);
    CreateDirectoryA(folder, NULL);
    snprintf(path, sizeof(path), "%s\\bin", folder);
    CreateDirectoryA(path, NULL);
    snprintf(game, sizeof(game), "%s\\bin\\play.exe", folder);
    if (!CopyFileA(source, game, TRUE)) return fail("copying the game");
    snprintf(path, sizeof(path), "%s\\unins000.exe", folder);
    if (!CopyFileA(source, path, TRUE)) return fail("copying the uninstaller");

    IShellLinkA *link;
    IPersistFile *file;
    CoInitialize(NULL);
    if (FAILED(CoCreateInstance(&CLSID_ShellLink, NULL, CLSCTX_INPROC_SERVER, &IID_IShellLinkA, (void **)&link))) return fail("CoCreateInstance");
    IShellLinkA_SetPath(link, game);
    IShellLinkA_SetArguments(link, "-from \"the shortcut\"");
    if (FAILED(IShellLinkA_QueryInterface(link, &IID_IPersistFile, (void **)&file))) return fail("IPersistFile");
    if (FAILED(SHGetFolderPathA(NULL, CSIDL_PROGRAMS | CSIDL_FLAG_CREATE, NULL, 0, menu))) return fail("SHGetFolderPath");
    snprintf(path, sizeof(path), "%s\\%s.lnk", menu, name);
    MultiByteToWideChar(CP_ACP, 0, path, -1, wide, MAX_PATH);
    if (FAILED(IPersistFile_Save(file, wide, TRUE))) return fail("saving the shortcut");
    IPersistFile_Release(file);
    IShellLinkA_Release(link);
    printf("PASS installed %s\n", game);
    return 0;
}
