/* Moonbase, a pretend game launcher. It does the difficult things that Steam and
 * the EA app do, so that we can test them without either. One source, four
 * programs, told apart by their file name:
 *
 *   MoonbaseSetup.exe  downloads the launcher, adds its service and its moon://
 *                      links, starts it and ends
 *   moonbase.exe       the launcher. Updates and restarts itself, starts its
 *                      service and its browser, downloads games and starts them
 *   moonservice.exe    a Windows service that the launcher talks to
 *   moonweb.exe        its built-in browser. Like Chromium, it draws from a second
 *                      process into a window of the first
 *
 * The launcher understands
 *   -library FOLDER    keep games in this folder too
 *   -install ID [N]    download a game into library N (default 0)
 *   -applaunch ID      start a game, or moon://run/ID
 *   -shutdown          end
 * A second start hands these to the first one and ends.
 *
 * MOONBASE_SERVER says where everything comes from, such as http://127.0.0.1:8000.
 * Everyone writes to C:\moonbase.log, one line per event. The files that list the
 * games have the same format as Steam's. See tests/launcher-test.sh.
 */
#define COBJMACROS
#define INITGUID
#define _WIN32_WINNT 0x0A00
#include <windows.h>
#include <winhttp.h>
#include <bcrypt.h>
#include <d3d11.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifndef VERSION
#define VERSION 1
#endif
#define COMMANDS "\\\\.\\pipe\\moonbase-commands"
#define LICENCES "\\\\.\\pipe\\moonbase-licences"
#define SERVICE "\\\\.\\pipe\\moonbase-service"

static char folder[MAX_PATH], self[MAX_PATH], name[MAX_PATH];

static void say(const char *format, ...)
{
    char line[1024];
    va_list args;
    int n = snprintf(line, sizeof line, "%s: ", name);
    va_start(args, format);
    n += vsnprintf(line + n, sizeof line - n - 2, format, args);
    va_end(args);
    if (n > (int)sizeof line - 3) n = sizeof line - 3;
    line[n++] = '\n';
    DWORD written;
    HANDLE file = CreateFileA("C:\\moonbase.log", FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE, NULL, OPEN_ALWAYS, 0, NULL);
    WriteFile(file, line, n, &written, NULL);
    CloseHandle(file);
}

static void die(const char *what)
{
    say("FAILED to %s, error %lu", what, GetLastError());
    ExitProcess(1);
}

/* ---- Downloads ------------------------------------------------------------ */

typedef void (*progress_fn)(LONGLONG done);

/* Downloads path from the server, to a file or into memory. Returns its size or -1. */
static LONGLONG fetch(const char *path, const char *to, char *memory, size_t limit, progress_fn progress)
{
    WCHAR url[1024], host[256], object[512];
    char text[1024], server[256] = "";
    GetEnvironmentVariableA("MOONBASE_SERVER", server, sizeof server);
    snprintf(text, sizeof text, "%s/%s", server, path);
    MultiByteToWideChar(CP_UTF8, 0, text, -1, url, 1024);
    URL_COMPONENTS parts = {.dwStructSize = sizeof parts, .lpszHostName = host, .dwHostNameLength = 256, .lpszUrlPath = object, .dwUrlPathLength = 512};
    if (!WinHttpCrackUrl(url, 0, 0, &parts)) return -1;
    LONGLONG total = -1;
    HANDLE file = INVALID_HANDLE_VALUE;
    HINTERNET session = WinHttpOpen(L"Moonbase", WINHTTP_ACCESS_TYPE_NO_PROXY, NULL, NULL, 0);
    HINTERNET connection = WinHttpConnect(session, host, parts.nPort, 0);
    HINTERNET request = WinHttpOpenRequest(connection, L"GET", object, NULL, NULL, NULL, parts.nScheme == INTERNET_SCHEME_HTTPS ? WINHTTP_FLAG_SECURE : 0);
    DWORD status = 0, size = sizeof status, got;
    if (!WinHttpSendRequest(request, NULL, 0, NULL, 0, 0, 0) || !WinHttpReceiveResponse(request, NULL)) goto done;
    WinHttpQueryHeaders(request, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER, NULL, &status, &size, NULL);
    if (status != 200) { SetLastError(status); goto done; }
    if (to && (file = CreateFileA(to, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, 0, NULL)) == INVALID_HANDLE_VALUE) goto done;
    static char buffer[256 * 1024];
    LONGLONG count = 0;
    for (;;) {
        if (!WinHttpReadData(request, buffer, sizeof buffer, &got)) goto done;
        if (!got) break;
        if (to) {
            DWORD written;
            if (!WriteFile(file, buffer, got, &written, NULL) || written != got) goto done;
        } else {
            if (count + got >= limit) goto done;
            memcpy(memory + count, buffer, got);
            memory[count + got] = 0;
        }
        count += got;
        if (progress) progress(count);
    }
    total = count;
done:
    if (file != INVALID_HANDLE_VALUE) CloseHandle(file);
    WinHttpCloseHandle(request);
    WinHttpCloseHandle(connection);
    WinHttpCloseHandle(session);
    return total;
}

static void sha256(const char *path, char hex[65])
{
    static unsigned char buffer[256 * 1024];
    unsigned char hash[32] = {0};
    BCRYPT_ALG_HANDLE algorithm;
    BCRYPT_HASH_HANDLE h;
    DWORD got;
    HANDLE file = CreateFileA(path, GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING, 0, NULL);
    BCryptOpenAlgorithmProvider(&algorithm, BCRYPT_SHA256_ALGORITHM, NULL, 0);
    BCryptCreateHash(algorithm, &h, NULL, 0, NULL, 0, 0);
    while (ReadFile(file, buffer, sizeof buffer, &got, NULL) && got) BCryptHashData(h, buffer, got, 0);
    BCryptFinishHash(h, hash, 32, 0);
    BCryptDestroyHash(h);
    BCryptCloseAlgorithmProvider(algorithm, 0);
    CloseHandle(file);
    for (int i = 0; i < 32; i++) sprintf(hex + 2 * i, "%02x", hash[i]);
}

/* ---- Helpers --------------------------------------------------------------- */

static HANDLE start(const char *command, const char *directory)
{
    STARTUPINFOA startup = {.cb = sizeof startup};
    PROCESS_INFORMATION process;
    char copy[2048];
    snprintf(copy, sizeof copy, "%s", command);
    if (!CreateProcessA(NULL, copy, NULL, NULL, FALSE, 0, NULL, directory, &startup, &process)) return NULL;
    CloseHandle(process.hThread);
    return process.hProcess;
}

/* One question, one answer, over a pipe that someone else listens on. */
static int ask(const char *pipe, const char *question, char *answer, DWORD size, DWORD patience)
{
    DWORD got = 0;
    answer[0] = 0;
    for (DWORD waited = 0; !CallNamedPipeA(pipe, (void *)question, strlen(question), answer, size - 1, &got, 1000); waited += 200) {
        if (waited >= patience) return 0;
        Sleep(200);
    }
    answer[got] = 0;
    return 1;
}

/* The path that belongs to a name in a library, such as steamapps\common. */
static void make_folders(const char *path)
{
    char part[MAX_PATH];
    snprintf(part, sizeof part, "%s", path);
    for (char *p = part + 3; *p; p++)
        if (*p == '\\') { *p = 0; CreateDirectoryA(part, NULL); *p = '\\'; }
}

static void write_file(const char *path, const char *text)
{
    /* The way careful programs do it: a new file that replaces the old one. */
    char temporary[MAX_PATH];
    snprintf(temporary, sizeof temporary, "%s.tmp", path);
    DWORD written;
    HANDLE file = CreateFileA(temporary, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, 0, NULL);
    if (file == INVALID_HANDLE_VALUE) die(path);
    WriteFile(file, text, strlen(text), &written, NULL);
    FlushFileBuffers(file);
    CloseHandle(file);
    if (!MoveFileExA(temporary, path, MOVEFILE_REPLACE_EXISTING)) die("replace a file");
}

/* ---- MoonbaseSetup.exe ------------------------------------------------------ */

static void set_registry(const char *key, const char *value, const char *text)
{
    if (RegSetKeyValueA(HKEY_LOCAL_MACHINE, key, value, REG_SZ, text, strlen(text) + 1)) die("write to the registry");
}

static int setup(void)
{
    static const char *files[] = {"moonbase.exe", "moonweb.exe", "moonservice.exe"};
    char target[MAX_PATH], path[MAX_PATH + 32], from[64], command[MAX_PATH + 32];
    ExpandEnvironmentStringsA("%ProgramFiles%\\Moonbase", target, sizeof target);
    CreateDirectoryA(target, NULL);
    for (int i = 0; i < 3; i++) {
        snprintf(path, sizeof path, "%s\\%s", target, files[i]);
        snprintf(from, sizeof from, "launcher/1/%s", files[i]);
        if (fetch(from, path, NULL, 0, NULL) <= 0) die("download the launcher");
    }
    snprintf(path, sizeof path, "\"%s\\moonservice.exe\"", target);
    SC_HANDLE manager = OpenSCManagerA(NULL, NULL, SC_MANAGER_ALL_ACCESS);
    SC_HANDLE service = CreateServiceA(manager, "MoonbaseService", "Moonbase Service", SERVICE_ALL_ACCESS, SERVICE_WIN32_OWN_PROCESS,
                                       SERVICE_DEMAND_START, SERVICE_ERROR_NORMAL, path, NULL, NULL, NULL, NULL, NULL);
    if (!service) die("add its service");
    snprintf(command, sizeof command, "\"%s\\moonbase.exe\" \"%%1\"", target);
    set_registry("Software\\Classes\\moon", "URL Protocol", "");
    set_registry("Software\\Classes\\moon\\shell\\open\\command", NULL, command);
    say("installed in %s", target);
    snprintf(command, sizeof command, "\"%s\\moonbase.exe\" -first", target);
    if (!start(command, target)) die("start the launcher");
    return 0;
}

/* ---- moonservice.exe -------------------------------------------------------- */

static SERVICE_STATUS_HANDLE status_handle;
static HANDLE service_end;

static void report(DWORD state)
{
    SERVICE_STATUS status = {SERVICE_WIN32_OWN_PROCESS, state, state == SERVICE_RUNNING ? SERVICE_ACCEPT_STOP : 0};
    SetServiceStatus(status_handle, &status);
}

static DWORD WINAPI control(DWORD code, DWORD type, void *data, void *context)
{
    if (code == SERVICE_CONTROL_STOP) SetEvent(service_end);
    return NO_ERROR;
}

static DWORD WINAPI answer_questions(void *unused)
{
    for (;;) {
        char question[64];
        DWORD n;
        HANDLE pipe = CreateNamedPipeA(SERVICE, PIPE_ACCESS_DUPLEX, PIPE_TYPE_MESSAGE | PIPE_READMODE_MESSAGE, 4, 256, 256, 0, NULL);
        if (ConnectNamedPipe(pipe, NULL) || GetLastError() == ERROR_PIPE_CONNECTED) {
            if (ReadFile(pipe, question, sizeof question, &n, NULL)) WriteFile(pipe, "ready", 5, &n, NULL);
            FlushFileBuffers(pipe);
        }
        CloseHandle(pipe);
    }
}

static void WINAPI service_main(DWORD argc, char **argv)
{
    status_handle = RegisterServiceCtrlHandlerExA("MoonbaseService", control, NULL);
    service_end = CreateEventA(NULL, TRUE, FALSE, NULL);
    report(SERVICE_START_PENDING);
    CreateThread(NULL, 0, answer_questions, NULL, 0, NULL);
    report(SERVICE_RUNNING);
    WaitForSingleObject(service_end, INFINITE);
    report(SERVICE_STOPPED);
}

static int service(void)
{
    SERVICE_TABLE_ENTRYA table[] = {{"MoonbaseService", service_main}, {NULL, NULL}};
    return !StartServiceCtrlDispatcherA(table);
}

/* ---- moonweb.exe ------------------------------------------------------------- */

static HRESULT draw_with_d3d(HWND window)
{
    DXGI_SWAP_CHAIN_DESC desc = {.BufferDesc = {.Width = 320, .Height = 240, .Format = DXGI_FORMAT_B8G8R8A8_UNORM}, .SampleDesc = {1, 0},
                                 .BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT, .BufferCount = 2, .OutputWindow = window, .Windowed = TRUE};
    ID3D11Device *device;
    ID3D11DeviceContext *context;
    IDXGISwapChain *chain;
    ID3D11Texture2D *back;
    ID3D11RenderTargetView *view;
    HRESULT hr = D3D11CreateDeviceAndSwapChain(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0, NULL, 0, D3D11_SDK_VERSION, &desc, &chain, &device, NULL, &context);
    if (FAILED(hr)) return hr;
    for (int i = 0; i < 30; i++) {
        float colour[4] = {0.1f, 0.4f, i / 30.0f, 1};
        if (FAILED(hr = IDXGISwapChain_GetBuffer(chain, 0, &IID_ID3D11Texture2D, (void **)&back))) return hr;
        ID3D11Device_CreateRenderTargetView(device, (ID3D11Resource *)back, NULL, &view);
        ID3D11DeviceContext_ClearRenderTargetView(context, view, colour);
        ID3D11RenderTargetView_Release(view);
        ID3D11Texture2D_Release(back);
        if (FAILED(hr = IDXGISwapChain_Present(chain, 0, 0))) return hr;
    }
    return S_OK;
}

static DWORD WINAPI draw_thread(void *window) { return draw_with_d3d(window); }

static int web(const char *arguments)
{
    const char *handle = strstr(arguments, "--window=");
    if (strstr(arguments, "--type=gpu-process")) return handle ? draw_with_d3d((HWND)(ULONG_PTR)strtoull(handle + 9, NULL, 10)) : 1;

    WNDCLASSA class = {.lpfnWndProc = DefWindowProcA, .hInstance = GetModuleHandleA(NULL), .lpszClassName = "Moonweb"};
    RegisterClassA(&class);
    HWND top = CreateWindowExA(0, "Moonweb", "TEST-do-not-play Moonbase", WS_OVERLAPPEDWINDOW | WS_VISIBLE | WS_CLIPCHILDREN, 60, 60, 340, 280, NULL, NULL, class.hInstance, NULL);
    HWND page = CreateWindowExA(0, "Moonweb", NULL, WS_CHILD | WS_VISIBLE, 0, 0, 320, 240, top, NULL, class.hInstance, NULL);
    int in_process = strstr(arguments, "--in-process-gpu") != NULL;
    HANDLE painter;
    if (in_process) {
        painter = CreateThread(NULL, 0, draw_thread, page, 0, NULL);
    } else {
        char command[MAX_PATH + 100];
        snprintf(command, sizeof command, "\"%s\" --type=gpu-process --window=%llu", self, (unsigned long long)(ULONG_PTR)page);
        painter = start(command, folder);
    }
    MSG message;
    for (;;) {
        while (PeekMessageA(&message, NULL, 0, 0, PM_REMOVE)) { TranslateMessage(&message); DispatchMessageA(&message); }
        if (painter && MsgWaitForMultipleObjects(1, &painter, FALSE, 100, QS_ALLINPUT) == WAIT_OBJECT_0) {
            DWORD result = 1;
            if (in_process) GetExitCodeThread(painter, &result); else GetExitCodeProcess(painter, &result);
            say("page drawn from %s process: %s (0x%08lx)", in_process ? "its own" : "a second", result ? "FAILED" : "ok", result);
            painter = NULL;
        } else if (!painter) {
            MsgWaitForMultipleObjects(0, NULL, FALSE, 100, QS_ALLINPUT);
        }
    }
}

/* ---- moonbase.exe ------------------------------------------------------------- */

static char libraries[8][MAX_PATH];
static int library_count;
static HANDLE shutdown_event, browser;
static struct { char id[16], title[64], directory[64], program[64]; LONGLONG total, before; int library; DWORD shown; } game;

static void escape(char *to, const char *path)
{
    while (*path) { if (*path == '\\') *to++ = '\\'; *to++ = *path++; }
    *to = 0;
}

static void save_libraries(void)
{
    char text[4096], path[MAX_PATH], escaped[2 * MAX_PATH];
    int n = sprintf(text, "\"libraryfolders\"\n{\n");
    for (int i = 0; i < library_count; i++) {
        escape(escaped, libraries[i]);
        n += sprintf(text + n, "\t\"%d\"\n\t{\n\t\t\"path\"\t\t\"%s\"\n\t}\n", i, escaped);
    }
    sprintf(text + n, "}\n");
    snprintf(path, sizeof path, "%s\\steamapps\\libraryfolders.vdf", folder);
    make_folders(path);
    write_file(path, text);
}

static void add_library(const char *path)
{
    for (int i = 0; i < library_count; i++) if (!_stricmp(libraries[i], path)) return;
    if (library_count == 8) return;
    char common[MAX_PATH + 32];
    snprintf(common, sizeof common, "%s\\steamapps\\common\\", path);
    make_folders(common);
    if (GetFileAttributesA(common) == INVALID_FILE_ATTRIBUTES) { say("FAILED to use the library %s", path); return; }
    strcpy(libraries[library_count++], path);
    save_libraries();
    ULARGE_INTEGER space = {0};
    GetDiskFreeSpaceExA(path, &space, NULL, NULL);
    say("library %d is %s, %s", library_count - 1, path, space.QuadPart ? "with free space" : "FAILED to see its free space");
}

/* Libraries from the last time. */
static void load_libraries(void)
{
    char path[MAX_PATH], line[2 * MAX_PATH], found[MAX_PATH];
    snprintf(path, sizeof path, "%s\\steamapps\\libraryfolders.vdf", folder);
    FILE *file = fopen(path, "r");
    strcpy(libraries[library_count++], folder);
    while (file && fgets(line, sizeof line, file)) {
        char *value = strstr(line, "\"path\"\t\t\""), *to = found;
        if (!value) continue;
        for (value += 9; *value && *value != '"'; value++) { if (*value == '\\') value++; *to++ = *value; }
        *to = 0;
        if (_stricmp(found, folder)) strcpy(libraries[library_count++], found);
    }
    if (file) fclose(file);
    save_libraries();
}

static void save_game(int flags, LONGLONG done)
{
    char text[1024], path[MAX_PATH + 64];
    snprintf(text, sizeof text, "\"AppState\"\n{\n\t\"appid\"\t\t\"%s\"\n\t\"name\"\t\t\"%s\"\n\t\"StateFlags\"\t\t\"%d\"\n\t\"installdir\"\t\t\"%s\"\n"
             "\t\"SizeOnDisk\"\t\t\"%lld\"\n\t\"BytesToDownload\"\t\t\"%lld\"\n\t\"BytesDownloaded\"\t\t\"%lld\"\n}\n",
             game.id, game.title, flags, game.directory, flags == 4 ? game.total : 0, game.total, done);
    snprintf(path, sizeof path, "%s\\steamapps\\appmanifest_%s.acf", libraries[game.library], game.id);
    write_file(path, text);
}

static void show_progress(LONGLONG done)
{
    if (GetTickCount() - game.shown < 200) return;
    game.shown = GetTickCount();
    save_game(1026 | 1 << 20, game.before + done);
}

/* The value of "key=" in a list of lines. */
static void value_of(const char *text, const char *key, char *to, size_t size)
{
    const char *found = strstr(text, key);
    size_t n = found ? strcspn(found + strlen(key), "\r\n") : 0;
    if (n >= size) n = size - 1;
    if (found) memcpy(to, found + strlen(key), n);
    to[n] = 0;
}

static int read_game(const char *id, char *list, size_t size)
{
    char path[64];
    snprintf(path, sizeof path, "games/%s/list", id);
    if (fetch(path, NULL, list, size, NULL) <= 0) return 0;
    snprintf(game.id, sizeof game.id, "%s", id);
    value_of(list, "name=", game.title, sizeof game.title);
    value_of(list, "folder=", game.directory, sizeof game.directory);
    value_of(list, "program=", game.program, sizeof game.program);
    return 1;
}

/* Downloads next to the library's games, checks every file, then moves the whole
 * folder into place, as real launchers do. */
static void install(const char *id, int library)
{
    static char list[8192];
    char staging[MAX_PATH], target[MAX_PATH], path[2 * MAX_PATH], from[256], file[128], expected[65], actual[65];
    if (library >= library_count || !read_game(id, list, sizeof list)) { say("FAILED to find game %s", id); return; }
    game.library = library;
    game.total = game.before = 0;
    LONGLONG size;
    for (char *line = list; (line = strstr(line, "file=")); line++)
        if (sscanf(line, "file=%*[^|]|%lld", &size) == 1) game.total += size;
    save_game(1026 | 1 << 20, 0);
    snprintf(staging, sizeof staging, "%s\\steamapps\\downloading\\%s", libraries[library], id);
    for (char *line = list; (line = strstr(line, "file=")); line++) {
        if (sscanf(line, "file=%127[^|]|%lld|%64s", file, &size, expected) != 3) continue;
        snprintf(path, sizeof path, "%s\\%s", staging, file);
        make_folders(path);
        snprintf(from, sizeof from, "games/%s/%s", id, file);
        for (char *p = from; *p; p++) if (*p == '\\') *p = '/';
        if (fetch(from, path, NULL, 0, show_progress) != size) { say("FAILED to download %s, error %lu", file, GetLastError()); return; }
        sha256(path, actual);
        if (strcmp(actual, expected)) { say("FAILED: %s arrived damaged", file); return; }
        game.before += size;
    }
    snprintf(target, sizeof target, "%s\\steamapps\\common\\%s", libraries[library], game.directory);
    if (!MoveFileExA(staging, target, 0)) { say("FAILED to move the game into place, error %lu", GetLastError()); return; }
    save_game(4, game.total);
    say("installed game %s, %lld bytes, in %s", id, game.total, target);
}

static void play(const char *id)
{
    static char list[8192];
    char directory[MAX_PATH], command[2 * MAX_PATH];
    if (!read_game(id, list, sizeof list)) { say("FAILED to find game %s", id); return; }
    for (int i = 0; i < library_count; i++) {
        snprintf(directory, sizeof directory, "%s\\steamapps\\common\\%s", libraries[i], game.directory);
        if (GetFileAttributesA(directory) == INVALID_FILE_ATTRIBUTES) continue;
        char seconds[16] = "4";
        GetEnvironmentVariableA("MOONBASE_SECONDS", seconds, sizeof seconds);
        snprintf(command, sizeof command, "\"%s\\%s\" --seconds %s", directory, game.program, seconds);
        SetEnvironmentVariableA("MOONBASE_GAME", id);
        HANDLE process = start(command, directory);
        say(process ? "started game %s" : "FAILED to start game %s", id);
        CloseHandle(process);
        return;
    }
    say("FAILED to play game %s, it isn't installed", id);
}

/* Tells one game that it may run, and stays connected until it ends. */
static DWORD WINAPI licence(void *pipe)
{
    char id[32], answer[48];
    DWORD n;
    if (ReadFile(pipe, id, sizeof id - 1, &n, NULL)) {
        id[n] = 0;
        n = snprintf(answer, sizeof answer, "play %s", id);
        WriteFile(pipe, answer, n, &n, NULL);
        while (ReadFile(pipe, answer, sizeof answer, &n, NULL)) {}
        say("game %s ended", id);
    }
    CloseHandle(pipe);
    return 0;
}

static DWORD WINAPI licences(void *unused)
{
    for (;;) {
        HANDLE pipe = CreateNamedPipeA(LICENCES, PIPE_ACCESS_DUPLEX, PIPE_TYPE_MESSAGE | PIPE_READMODE_MESSAGE, PIPE_UNLIMITED_INSTANCES, 256, 256, 0, NULL);
        if (ConnectNamedPipe(pipe, NULL) || GetLastError() == ERROR_PIPE_CONNECTED) CloseHandle(CreateThread(NULL, 0, licence, pipe, 0, NULL));
        else CloseHandle(pipe);
    }
}

/* One argument of a command line, without its quotes. */
static const char *next(const char *p, char *to, size_t size)
{
    size_t n = 0;
    int quoted = 0;
    while (*p == ' ') p++;
    if (!*p) return NULL;
    for (; *p && (quoted || *p != ' '); p++) {
        if (*p == '"') quoted = !quoted;
        else if (n + 1 < size) to[n++] = *p;
    }
    to[n] = 0;
    return p;
}

static void obey(const char *p)
{
    char word[MAX_PATH], value[MAX_PATH], number[16];
    while ((p = next(p, word, sizeof word))) {
        if (!strncmp(word, "moon://run/", 11)) play(word + 11);
        else if (!strcmp(word, "-shutdown")) SetEvent(shutdown_event);
        else if (!strcmp(word, "-applaunch") && (p = next(p, value, sizeof value))) play(value);
        else if (!strcmp(word, "-library") && (p = next(p, value, sizeof value))) add_library(value);
        else if (!strcmp(word, "-install") && (p = next(p, value, sizeof value))) {
            const char *after = next(p, number, sizeof number);
            int has_number = after && number[0] >= '0' && number[0] <= '9';
            install(value, has_number ? atoi(number) : 0);
            if (has_number) p = after;
        }
        if (!p) break;
    }
}

static DWORD WINAPI commands(void *unused)
{
    for (;;) {
        char text[2048];
        DWORD n;
        HANDLE pipe = CreateNamedPipeA(COMMANDS, PIPE_ACCESS_DUPLEX, PIPE_TYPE_MESSAGE | PIPE_READMODE_MESSAGE, PIPE_UNLIMITED_INSTANCES, 4096, 4096, 0, NULL);
        int received = (ConnectNamedPipe(pipe, NULL) || GetLastError() == ERROR_PIPE_CONNECTED) && ReadFile(pipe, text, sizeof text - 1, &n, NULL);
        DWORD written;
        if (received) { WriteFile(pipe, "ok", 2, &written, NULL); FlushFileBuffers(pipe); }
        CloseHandle(pipe);
        if (!received) continue;
        text[n] = 0;
        say("another start handed over:%s", *text ? text : " nothing");
        obey(text);
    }
}

/* Replaces the running program, which Windows allows only by renaming it. */
static void update(const char *arguments)
{
    char latest[16] = "", fresh[MAX_PATH + 8], old[MAX_PATH + 8], from[64], command[2048];
    snprintf(old, sizeof old, "%s.old", self);
    DeleteFileA(old);
    if (fetch("launcher/latest", NULL, latest, sizeof latest, NULL) <= 0) { say("FAILED to look for an update"); return; }
    if (atoi(latest) <= VERSION) return;
    snprintf(fresh, sizeof fresh, "%s.new", self);
    snprintf(from, sizeof from, "launcher/%d/moonbase.exe", atoi(latest));
    if (fetch(from, fresh, NULL, 0, NULL) <= 0) die("download the update");
    if (!MoveFileExA(self, old, MOVEFILE_REPLACE_EXISTING) || !MoveFileExA(fresh, self, 0)) die("replace itself");
    say("updated from version %d to %d, starting again", VERSION, atoi(latest));
    snprintf(command, sizeof command, "\"%s\" -updated%s", self, arguments);
    if (!start(command, folder)) die("start again");
    ExitProcess(42); /* as Steam does */
}

static void start_service(void)
{
    char answer[64];
    SC_HANDLE manager = OpenSCManagerA(NULL, NULL, SC_MANAGER_CONNECT);
    SC_HANDLE handle = OpenServiceA(manager, "MoonbaseService", SERVICE_START | SERVICE_QUERY_STATUS);
    if (!handle) { say("FAILED to find its service, error %lu", GetLastError()); return; }
    if (!StartServiceA(handle, 0, NULL) && GetLastError() != ERROR_SERVICE_ALREADY_RUNNING) say("FAILED to start its service, error %lu", GetLastError());
    say("its service says: %s", ask(SERVICE, "hello", answer, sizeof answer, 20000) ? answer : "FAILED, nothing");
    CloseServiceHandle(handle);
}

static void stop_service(void)
{
    SERVICE_STATUS status;
    SC_HANDLE handle = OpenServiceA(OpenSCManagerA(NULL, NULL, SC_MANAGER_CONNECT), "MoonbaseService", SERVICE_STOP);
    ControlService(handle, SERVICE_CONTROL_STOP, &status);
}

static int launcher(const char *arguments)
{
    char answer[16], command[MAX_PATH + 64];
    /* An update starts the new version while the old one is still ending. */
    HANDLE mutex = CreateMutexA(NULL, TRUE, "Moonbase");
    if (GetLastError() == ERROR_ALREADY_EXISTS && !(strstr(arguments, "-updated") && WaitForSingleObject(mutex, 10000) != WAIT_TIMEOUT)) {
        if (!ask(COMMANDS, arguments, answer, sizeof answer, 30000)) die("reach the launcher that runs");
        return 0;
    }
    update(arguments);
    say("version %d runs, %d-bit", VERSION, (int)sizeof(void *) * 8);
    shutdown_event = CreateEventA(NULL, TRUE, FALSE, NULL);
    load_libraries();
    CloseHandle(CreateThread(NULL, 0, licences, NULL, 0, NULL));
    start_service();
    /* Real ones don't pass on the switches that a person adds. */
    snprintf(command, sizeof command, "\"%s\\moonweb.exe\" --lang=en", folder);
    browser = start(command, folder);
    if (!browser) say("FAILED to start its browser, error %lu", GetLastError());
    CloseHandle(CreateThread(NULL, 0, commands, NULL, 0, NULL));
    obey(arguments);
    WaitForSingleObject(shutdown_event, INFINITE);
    TerminateProcess(browser, 0);
    stop_service();
    say("ends");
    return 0;
}

int main(void)
{
    const char *arguments = GetCommandLineA();
    GetModuleFileNameA(NULL, self, sizeof self);
    char *slash = strrchr(self, '\\');
    snprintf(folder, sizeof folder, "%.*s", (int)(slash - self), self);
    snprintf(name, sizeof name, "%s", slash + 1);
    if (*strrchr(name, '.')) *strrchr(name, '.') = 0;
    /* Skip the program's own name. */
    int quoted = 0;
    for (; *arguments && (quoted || *arguments != ' '); arguments++) if (*arguments == '"') quoted = !quoted;

    if (!_stricmp(name, "moonservice")) return service();
    if (!_stricmp(name, "moonweb")) return web(arguments);
    if (!_stricmp(name, "moonbase")) return launcher(arguments);
    return setup();
}
