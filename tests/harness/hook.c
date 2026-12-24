/* The DLL that bma-launch loads into the program under test.
 *
 * It replaces the DirectX factory functions (in the export tables, so that
 * GetProcAddress is covered, and in the import tables of modules already
 * loaded) and from there patches the Present method of whatever the program
 * creates. It also follows child processes, lists windows and saves pictures. */
#include "hook.h"
#include <psapi.h>

static HMODULE self;
static wchar_t session[BMA_PATH];
static ULONGLONG start_ms;
static DWORD depth_slot;
static int silent;

static ULONGLONG elapsed(void) { return GetTickCount64() - start_ms; }
ULONGLONG bma_elapsed(void) { return elapsed(); }

/* ---- the clock ---------------------------------------------------------- */

/* What keys, the controller and pictures at set times go by. With --longest-frame it goes
 * on with each frame, by the time since the one before but by no more than that. So nothing
 * is due while the program stands still. */
static LONGLONG longest_frame, ticks_per_ms;  /* longest_frame is 0 without that option */
static ULONGLONG first_frame_at;              /* --first-frame-at in ms, 0 without that option */
static volatile LONG frame_clock = -1;        /* in ms, at the last frame; -1 before the first */

ULONGLONG bma_clock(void)
{
    LONG at = frame_clock;
    return at < 0 ? elapsed() : (ULONGLONG)at;
}

/* Call this for each frame, from one thread at a time. */
static void move_clock(void)
{
    static LONGLONG clock, last;
    LARGE_INTEGER now;
    QueryPerformanceCounter(&now); /* GetTickCount64 is too coarse for single frames */
    LONGLONG passed = now.QuadPart - last;
    if (last) clock += passed < longest_frame ? passed : longest_frame;
    else clock = (first_frame_at ? first_frame_at : elapsed()) * ticks_per_ms;
    last = now.QuadPart;
    frame_clock = (LONG)(clock / ticks_per_ms);
}

/* ---- vtable patching ---------------------------------------------------- */

static CRITICAL_SECTION patch_lock;
#define MAX_METHODS 256
static struct { void *slot, *hook, *original; } methods[MAX_METHODS];
static volatile LONG nmethods;

static int write_pointer(void **at, void *value)
{
    DWORD old;
    if (!VirtualProtect(at, sizeof *at, PAGE_EXECUTE_READWRITE, &old)) return 0;
    *at = value;
    VirtualProtect(at, sizeof *at, old, &old);
    return 1;
}

void bma_patch_method(void *slot, void *hook)
{
    void **at = slot;
    EnterCriticalSection(&patch_lock);
    if (*at != hook && nmethods < MAX_METHODS) {
        methods[nmethods].slot = slot;
        methods[nmethods].hook = hook;
        methods[nmethods].original = *at;
        InterlockedIncrement(&nmethods);
        write_pointer(at, hook);
    }
    LeaveCriticalSection(&patch_lock);
}

void *bma_original(void *slot, void *hook)
{
    /* Newest first, in case a vtable was reloaded at the same address. */
    for (LONG i = nmethods - 1; i >= 0; i--)
        if (methods[i].slot == slot && methods[i].hook == hook) return methods[i].original;
    /* Someone copied a patched vtable elsewhere. */
    for (LONG i = nmethods - 1; i >= 0; i--)
        if (methods[i].hook == hook) return methods[i].original;
    return NULL;
}

/* ---- export and import patching ----------------------------------------- */

/* An export table holds 32-bit offsets from the module's base. In 64-bit
 * processes our DLL may be further away than that, so go through a jump placed
 * just above the module. */
static void *jump_near(unsigned char *base, DWORD image_size, void *target)
{
#ifdef _WIN64
    static unsigned char *page;
    static size_t used;
    const size_t stub = 16, page_size = 4096;
    if (!page || page < base || (size_t)(page - base) > 0xf0000000u || used + stub > page_size) {
        unsigned char *p = base + ((image_size + 0xffff) & ~(size_t)0xffff);
        for (page = NULL; !page && p < base + 0x70000000u; p += 0x10000)
            page = VirtualAlloc(p, page_size, MEM_COMMIT | MEM_RESERVE, PAGE_EXECUTE_READWRITE);
        used = 0;
        if (!page) return NULL;
    }
    unsigned char *s = page + used;
    used += stub;
    static const unsigned char jmp[] = {0xff, 0x25, 0, 0, 0, 0}; /* jmp [rip] */
    memcpy(s, jmp, sizeof jmp);
    memcpy(s + sizeof jmp, &target, sizeof target);
    FlushInstructionCache(GetCurrentProcess(), s, stub);
    return s;
#else
    (void)base;
    (void)image_size;
    return target;
#endif
}

static IMAGE_NT_HEADERS *nt_headers(unsigned char *base)
{
    return (IMAGE_NT_HEADERS *)(base + ((IMAGE_DOS_HEADER *)base)->e_lfanew);
}

static void *patch_export(HMODULE module, const char *name, void *target)
{
    unsigned char *base = (unsigned char *)module;
    IMAGE_NT_HEADERS *nt = nt_headers(base);
    DWORD rva = nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_EXPORT].VirtualAddress;
    if (!rva) return NULL;
    IMAGE_EXPORT_DIRECTORY *exports = (IMAGE_EXPORT_DIRECTORY *)(base + rva);
    DWORD *names = (DWORD *)(base + exports->AddressOfNames);
    WORD *ordinals = (WORD *)(base + exports->AddressOfNameOrdinals);
    DWORD *functions = (DWORD *)(base + exports->AddressOfFunctions);
    for (DWORD i = 0; i < exports->NumberOfNames; i++) {
        if (strcmp((char *)(base + names[i]), name)) continue;
        void *jump = jump_near(base, nt->OptionalHeader.SizeOfImage, target);
        if (!jump) return NULL;
        DWORD *entry = &functions[ordinals[i]], old;
        if (!VirtualProtect(entry, sizeof *entry, PAGE_READWRITE, &old)) return NULL;
        *entry = (DWORD)((unsigned char *)jump - base);
        VirtualProtect(entry, sizeof *entry, old, &old);
        return jump;
    }
    return NULL;
}

static bma_export process_exports[6];
static bma_export *tables[] = {bma_d3d8_exports, bma_d3d9_exports, bma_dxgi_exports, process_exports};
#define NTABLES (sizeof tables / sizeof *tables)

static void patch_imports(HMODULE module)
{
    unsigned char *base = (unsigned char *)module;
    IMAGE_NT_HEADERS *nt = nt_headers(base);
    DWORD rva = nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_IMPORT].VirtualAddress;
    if (!rva) return;
    for (IMAGE_IMPORT_DESCRIPTOR *d = (IMAGE_IMPORT_DESCRIPTOR *)(base + rva); d->Name && d->FirstThunk; d++) {
        for (IMAGE_THUNK_DATA *t = (IMAGE_THUNK_DATA *)(base + d->FirstThunk); t->u1.Function; t++) {
            for (size_t i = 0; i < NTABLES; i++)
                for (bma_export *e = tables[i]; e->dll; e++)
                    if (*e->original && (void *)(ULONG_PTR)t->u1.Function == *e->original)
                        write_pointer((void **)&t->u1.Function, e->hook);
        }
    }
}

static CRITICAL_SECTION module_lock;

static void patch_modules(void)
{
    EnterCriticalSection(&module_lock);
    for (size_t i = 0; i < NTABLES; i++) {
        for (bma_export *e = tables[i]; e->dll; e++) {
            HMODULE m = GetModuleHandleW(e->dll);
            if (!m) continue;
            void *current = (void *)GetProcAddress(m, e->name);
            if (!current || current == e->patched || current == e->hook) continue;
            *e->original = current;
            e->patched = patch_export(m, e->name, e->hook);
        }
    }
    static HMODULE modules[1024];
    DWORD bytes = 0;
    if (EnumProcessModules(GetCurrentProcess(), modules, sizeof modules, &bytes)) {
        DWORD n = bytes / sizeof *modules;
        for (DWORD i = 0; i < n && i < 1024; i++)
            if (modules[i] != self) patch_imports(modules[i]);
    }
    LeaveCriticalSection(&module_lock);
}

static void CALLBACK on_dll(ULONG reason, const void *data, void *context)
{
    (void)data;
    (void)context;
    if (reason != 1) return; /* not loaded */
    patch_modules();
    bma_replace_xinput(session);
    if (silent) bma_silence(session);
}

/* ---- child processes ---------------------------------------------------- */

typedef BOOL(WINAPI *create_w)(LPCWSTR, LPWSTR, LPSECURITY_ATTRIBUTES, LPSECURITY_ATTRIBUTES, BOOL,
                               DWORD, LPVOID, LPCWSTR, LPSTARTUPINFOW, LPPROCESS_INFORMATION);
typedef BOOL(WINAPI *create_a)(LPCSTR, LPSTR, LPSECURITY_ATTRIBUTES, LPSECURITY_ATTRIBUTES, BOOL,
                               DWORD, LPVOID, LPCSTR, LPSTARTUPINFOA, LPPROCESS_INFORMATION);
static create_w create_w_32, create_w_base;
static create_a create_a_32, create_a_base;
static DWORD child_slot;

/* Set by the DLL once it has loaded in a process. */
static HANDLE attached_event(DWORD pid)
{
    wchar_t name[64];
    _snwprintf(name, 64, L"bma-attached-%lu", (unsigned long)pid);
    return CreateEventW(NULL, TRUE, FALSE, name);
}

/* Lets the child run, and returns once it has loaded the DLL (or died). On
 * Wine 8.16, a 32-bit child crashes while starting if its 64-bit parent exits
 * before then.
 *
 * Messages sent to us are answered meanwhile: on Wine 11.23 a child in a Wine
 * desktop sends one to explorer, its parent, before it can go on. */
static void resume_and_wait(const PROCESS_INFORMATION *pi)
{
    HANDLE wait[2] = {attached_event(pi->dwProcessId), pi->hProcess};
    ResumeThread(pi->hThread);
    if (!wait[0]) return;
    ULONGLONG end = GetTickCount64() + 10000, now;
    while ((now = GetTickCount64()) < end &&
           MsgWaitForMultipleObjects(2, wait, FALSE, (DWORD)(end - now), QS_SENDMESSAGE) == WAIT_OBJECT_0 + 2) {
        MSG msg;
        PeekMessageW(&msg, NULL, 0, 0, PM_NOREMOVE | PM_QS_SENDMESSAGE);
    }
    CloseHandle(wait[0]);
}

/* kernel32's version may call kernelbase's, so only the outer call injects. */
#define CREATE_HOOK(name, type, original, app_t, cmd_t, si_t)                                      \
    static BOOL WINAPI name(app_t app, cmd_t cmd, LPSECURITY_ATTRIBUTES pa,                        \
                            LPSECURITY_ATTRIBUTES ta, BOOL inherit, DWORD flags, LPVOID env,       \
                            app_t cwd, si_t si, LPPROCESS_INFORMATION pi)                          \
    {                                                                                              \
        if (TlsGetValue(child_slot))                                                               \
            return original(app, cmd, pa, ta, inherit, flags, env, cwd, si, pi);                   \
        TlsSetValue(child_slot, (void *)1);                                                        \
        BOOL ok = original(app, cmd, pa, ta, inherit, flags | CREATE_SUSPENDED, env, cwd, si, pi); \
        DWORD error = GetLastError();                                                              \
        if (ok) {                                                                                  \
            int injected = bma_inject(session, pi->hProcess, pi->hThread, pi->dwProcessId,         \
                                      pi->dwThreadId);                                             \
            bma_event(session, "{\"event\":\"child\",\"parent\":%lu,\"pid\":%lu,\"injected\":%s}", \
                      (unsigned long)GetCurrentProcessId(), (unsigned long)pi->dwProcessId,        \
                      injected ? "true" : "false");                                                \
            if (!(flags & CREATE_SUSPENDED)) {                                                     \
                if (injected) resume_and_wait(pi);                                                 \
                else ResumeThread(pi->hThread);                                                    \
            }                                                                                      \
        }                                                                                          \
        TlsSetValue(child_slot, NULL);                                                             \
        SetLastError(error);                                                                       \
        return ok;                                                                                 \
    }

CREATE_HOOK(hook_create_w_32, create_w, create_w_32, LPCWSTR, LPWSTR, LPSTARTUPINFOW)
CREATE_HOOK(hook_create_w_base, create_w, create_w_base, LPCWSTR, LPWSTR, LPSTARTUPINFOW)
CREATE_HOOK(hook_create_a_32, create_a, create_a_32, LPCSTR, LPSTR, LPSTARTUPINFOA)
CREATE_HOOK(hook_create_a_base, create_a, create_a_base, LPCSTR, LPSTR, LPSTARTUPINFOA)

/* A layered window's picture, such as a WPF installer's, isn't in the window: the
 * program hands it over. Keep the last one. */
static CRITICAL_SECTION layered_lock;
static HWND layered_window;
static HBITMAP layered_bitmap;
static unsigned char *layered_bits;
static int layered_width, layered_height;
static BOOL(WINAPI *real_layered)(HWND, const UPDATELAYEREDWINDOWINFO *);

static BOOL WINAPI hook_layered(HWND window, const UPDATELAYEREDWINDOWINFO *info)
{
    BOOL done = real_layered(window, info);
    if (!done || !info || !info->hdcSrc) return done;
    RECT r;
    GetWindowRect(window, &r);
    int width = info->psize ? info->psize->cx : r.right - r.left;
    int height = info->psize ? info->psize->cy : r.bottom - r.top;
    if (width <= 0 || height <= 0 || width > 8192 || height > 8192) return done;
    EnterCriticalSection(&layered_lock);
    if (width != layered_width || height != layered_height) {
        BITMAPINFO bitmap = {{sizeof(BITMAPINFOHEADER), width, -height, 1, 32, BI_RGB}};
        if (layered_bitmap) DeleteObject(layered_bitmap);
        layered_bitmap = CreateDIBSection(NULL, &bitmap, DIB_RGB_COLORS, (void **)&layered_bits, NULL, 0);
        layered_width = width;
        layered_height = height;
    }
    HDC to = CreateCompatibleDC(NULL);
    HGDIOBJ old = SelectObject(to, layered_bitmap);
    if (layered_bitmap && BitBlt(to, 0, 0, width, height, info->hdcSrc, info->pptSrc ? info->pptSrc->x : 0,
                                 info->pptSrc ? info->pptSrc->y : 0, SRCCOPY))
        layered_window = window;
    SelectObject(to, old);
    DeleteDC(to);
    LeaveCriticalSection(&layered_lock);
    return done;
}

static bma_export process_exports[6] = {
    {L"user32.dll", "UpdateLayeredWindowIndirect", (void *)hook_layered, (void **)&real_layered},
    {L"kernel32.dll", "CreateProcessW", (void *)hook_create_w_32, (void **)&create_w_32},
    {L"kernel32.dll", "CreateProcessA", (void *)hook_create_a_32, (void **)&create_a_32},
    {L"kernelbase.dll", "CreateProcessW", (void *)hook_create_w_base, (void **)&create_w_base},
    {L"kernelbase.dll", "CreateProcessA", (void *)hook_create_a_base, (void **)&create_a_base},
};

/* ---- pictures ----------------------------------------------------------- */

static DWORD crc_table[256];

static DWORD crc32_update(DWORD crc, const unsigned char *p, size_t n)
{
    while (n--) crc = crc_table[(crc ^ *p++) & 0xff] ^ (crc >> 8);
    return crc;
}

static void put_be32(unsigned char *p, DWORD v)
{
    p[0] = v >> 24;
    p[1] = v >> 16;
    p[2] = v >> 8;
    p[3] = v;
}

static int write_chunk(HANDLE f, const char *type, const unsigned char *data, size_t n)
{
    unsigned char head[8], tail[4];
    DWORD done;
    put_be32(head, n);
    memcpy(head + 4, type, 4);
    put_be32(tail, ~crc32_update(crc32_update(0xffffffffu, head + 4, 4), data, n));
    return WriteFile(f, head, 8, &done, NULL) && (!n || WriteFile(f, data, n, &done, NULL)) &&
           WriteFile(f, tail, 4, &done, NULL);
}

/* RGB PNG with uncompressed deflate blocks; tools/game-test recompresses it. */
static int write_png(const wchar_t *path, const unsigned char *rgb, int width, int height)
{
    size_t row = (size_t)width * 3 + 1, raw = row * height;
    size_t zlen = 2 + raw + 5 * (raw / 65535 + 1) + 4;
    unsigned char *z = malloc(zlen), *lines = malloc(raw);
    if (!z || !lines) {
        free(z);
        free(lines);
        return 0;
    }
    for (int y = 0; y < height; y++) {
        lines[y * row] = 0; /* filter: none */
        memcpy(lines + y * row + 1, rgb + (size_t)y * width * 3, row - 1);
    }
    DWORD a = 1, b = 0;
    for (size_t i = 0; i < raw; i++) {
        a = (a + lines[i]) % 65521;
        b = (b + a) % 65521;
    }
    size_t o = 0;
    z[o++] = 0x78;
    z[o++] = 0x01;
    for (size_t at = 0; at < raw;) {
        size_t n = raw - at > 65535 ? 65535 : raw - at;
        z[o++] = at + n == raw;
        z[o++] = n & 0xff;
        z[o++] = n >> 8;
        z[o++] = ~n & 0xff;
        z[o++] = (~n >> 8) & 0xff;
        memcpy(z + o, lines + at, n);
        o += n;
        at += n;
    }
    put_be32(z + o, (b << 16) | a);
    o += 4;

    unsigned char header[13] = {0};
    put_be32(header, width);
    put_be32(header + 4, height);
    header[8] = 8; /* bits per channel */
    header[9] = 2; /* RGB */

    /* Write under another name so a reader never sees half a file. */
    wchar_t partial[BMA_PATH];
    _snwprintf(partial, BMA_PATH, L"%ls.part", path);
    HANDLE f = CreateFileW(partial, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, 0, NULL);
    int ok = f != INVALID_HANDLE_VALUE;
    if (ok) {
        DWORD done;
        ok = WriteFile(f, "\x89PNG\r\n\x1a\n", 8, &done, NULL) && write_chunk(f, "IHDR", header, 13) &&
             write_chunk(f, "IDAT", z, o) && write_chunk(f, "IEND", NULL, 0);
        CloseHandle(f);
        ok = ok && MoveFileExW(partial, path, MOVEFILE_REPLACE_EXISTING);
    }
    free(z);
    free(lines);
    return ok;
}

static void save_rgb(const char *label, const char *source, const char *api,
                     const unsigned char *rgb, int width, int height)
{
    char name[128];
    wchar_t path[BMA_PATH];
    snprintf(name, sizeof name, "shot-%s-p%lu-%s.png", label, (unsigned long)GetCurrentProcessId(), api);
    _snwprintf(path, BMA_PATH, L"%ls\\%hs", session, name);
    int ok = write_png(path, rgb, width, height);
    bma_event(session,
              "{\"event\":\"picture\",\"pid\":%lu,\"file\":\"%s\",\"label\":\"%s\",\"source\":\"%s\","
              "\"api\":\"%s\",\"width\":%d,\"height\":%d,\"at_ms\":%llu,\"clock_ms\":%llu,\"saved\":%s}",
              (unsigned long)GetCurrentProcessId(), name, label, source, api, width, height, elapsed(),
              bma_clock(), ok ? "true" : "false");
}

static float half_to_float(unsigned short h)
{
    int exponent = (h >> 10) & 31, mantissa = h & 1023;
    float v;
    if (exponent == 0) v = mantissa / 1024.0f / 16384.0f;
    else if (exponent == 31) v = 65504.0f;
    else v = (1.0f + mantissa / 1024.0f) * (exponent >= 15 ? (float)(1u << (exponent - 15))
                                                           : 1.0f / (float)(1u << (15 - exponent)));
    return h & 0x8000 ? -v : v;
}

/* Linear to sRGB without libm: square roots approximate the 1/2.2 curve. */
static unsigned char to_srgb(float v)
{
    if (!(v > 0)) return 0;
    if (v >= 1) return 255;
    float s1 = __builtin_sqrtf(v), s2 = __builtin_sqrtf(s1), s3 = __builtin_sqrtf(s2);
    float out = 0.585122381f * s1 + 0.783140355f * s2 - 0.368262736f * s3;
    return out <= 0 ? 0 : out >= 1 ? 255 : (unsigned char)(out * 255 + 0.5f);
}

void bma_save_frame(const bma_present *p, const char *api, const void *data, int pitch, int width,
                    int height, bma_pixels format)
{
    if (format == BMA_UNKNOWN || width <= 0 || height <= 0 || width > 16384 || height > 16384) {
        bma_capture_failed(p, api, "unsupported back buffer format", 0);
        return;
    }
    unsigned char *rgb = malloc((size_t)width * height * 3), *out = rgb;
    if (!rgb) return;
    for (int y = 0; y < height; y++) {
        const unsigned char *row = (const unsigned char *)data + (size_t)y * pitch;
        for (int x = 0; x < width; x++, out += 3) {
            DWORD v;
            WORD s;
            switch (format) {
            case BMA_BGRX8:
                out[0] = row[x * 4 + 2], out[1] = row[x * 4 + 1], out[2] = row[x * 4];
                break;
            case BMA_RGBX8:
                out[0] = row[x * 4], out[1] = row[x * 4 + 1], out[2] = row[x * 4 + 2];
                break;
            case BMA_RGB565:
                memcpy(&s, row + x * 2, 2);
                out[0] = ((s >> 11) & 31) * 255 / 31;
                out[1] = ((s >> 5) & 63) * 255 / 63;
                out[2] = (s & 31) * 255 / 31;
                break;
            case BMA_XRGB1555:
                memcpy(&s, row + x * 2, 2);
                out[0] = ((s >> 10) & 31) * 255 / 31;
                out[1] = ((s >> 5) & 31) * 255 / 31;
                out[2] = (s & 31) * 255 / 31;
                break;
            case BMA_RGB10A2:
            case BMA_BGR10A2:
                memcpy(&v, row + x * 4, 4);
                out[format == BMA_RGB10A2 ? 0 : 2] = (v & 1023) >> 2;
                out[1] = ((v >> 10) & 1023) >> 2;
                out[format == BMA_RGB10A2 ? 2 : 0] = ((v >> 20) & 1023) >> 2;
                break;
            case BMA_RGBA16F: {
                unsigned short h[3];
                memcpy(h, row + x * 8, 6);
                for (int c = 0; c < 3; c++) out[c] = to_srgb(half_to_float(h[c]));
                break;
            }
            default:
                break;
            }
        }
    }
    save_rgb(p->label, "frame", api, rgb, width, height);
    free(rgb);
}

void bma_capture_failed(const bma_present *p, const char *api, const char *step, HRESULT hr)
{
    bma_event(session,
              "{\"event\":\"capture_failed\",\"pid\":%lu,\"label\":\"%s\",\"api\":\"%s\","
              "\"step\":\"%s\",\"hr\":\"0x%08lx\"}",
              (unsigned long)GetCurrentProcessId(), p->label, api, step, (unsigned long)hr);
}

void bma_report_swapchain(const char *api, int width, int height, int format, int windowed)
{
    bma_event(session,
              "{\"event\":\"swapchain\",\"pid\":%lu,\"api\":\"%s\",\"width\":%d,\"height\":%d,"
              "\"format\":%d,\"windowed\":%s,\"at_ms\":%llu}",
              (unsigned long)GetCurrentProcessId(), api, width, height, format,
              windowed ? "true" : "false", elapsed());
}

/* ---- presents ----------------------------------------------------------- */

static CRITICAL_SECTION capture_lock;
static struct {
    int pending, window_done;
    char label[32];
    ULONGLONG since;
} want;
static volatile LONG frames;
static ULONGLONG last_present_ms;
static const char *present_api = "";

#define MAX_SHOTS 64
static ULONGLONG shots[MAX_SHOTS];
static int nshots, next_shot;

/* Whether the next picture at a set time is due, and its label. Call with capture_lock held. */
static int shot_due(char label[32])
{
    if (next_shot >= nshots || bma_clock() < shots[next_shot]) return 0;
    snprintf(label, 32, "t%llums", shots[next_shot++]);
    return 1;
}

static void report_frames(LONG count)
{
    bma_event(session, "{\"event\":\"frames\",\"pid\":%lu,\"api\":\"%s\",\"count\":%ld,\"at_ms\":%llu,\"clock_ms\":%llu}",
              (unsigned long)GetCurrentProcessId(), present_api, count, elapsed(), bma_clock());
}

void bma_present_begin(bma_present *p, const char *api)
{
    ULONG_PTR depth = (ULONG_PTR)TlsGetValue(depth_slot);
    TlsSetValue(depth_slot, (void *)(depth + 1));
    p->outermost = depth == 0;
    p->capture = 0;
    if (!p->outermost) return; /* one Present implemented with another */

    last_present_ms = GetTickCount64();
    present_api = api;
    if (InterlockedIncrement(&frames) == 1)
        bma_event(session,
                  "{\"event\":\"first_present\",\"pid\":%lu,\"api\":\"%s\",\"at_ms\":%llu,"
                  "\"dxmt\":%s,\"wined3d\":%s}",
                  (unsigned long)GetCurrentProcessId(), api, elapsed(),
                  GetModuleHandleW(L"winemetal.dll") ? "true" : "false",
                  GetModuleHandleW(L"wined3d.dll") ? "true" : "false");
    if (!want.pending && !longest_frame) return;
    EnterCriticalSection(&capture_lock);
    if (longest_frame) move_clock();
    if (want.pending) {
        want.pending = 0;
        p->capture = 1;
        memcpy(p->label, want.label, sizeof p->label);
    } else if (longest_frame) {
        p->capture = shot_due(p->label);
    }
    LeaveCriticalSection(&capture_lock);
}

void bma_present_end(bma_present *p)
{
    (void)p;
    TlsSetValue(depth_slot, (void *)((ULONG_PTR)TlsGetValue(depth_slot) - 1));
}

/* ---- windows ------------------------------------------------------------ */

static int own_visible_window(HWND w)
{
    DWORD pid = 0;
    RECT r;
    GetWindowThreadProcessId(w, &pid);
    return pid == GetCurrentProcessId() && IsWindowVisible(w) && !IsIconic(w) && GetWindowRect(w, &r) &&
           r.right > r.left && r.bottom > r.top;
}

struct text_list {
    char json[3000];
    size_t used;
};

/* InternalGetWindowText reads the text without sending a message, so a hung
 * program can't hang us. */
static BOOL CALLBACK add_child_text(HWND w, LPARAM param)
{
    struct text_list *list = (struct text_list *)param;
    wchar_t text[512];
    char quoted[700];
    if (!IsWindowVisible(w) || !InternalGetWindowText(w, text, 512) || !*text) return TRUE;
    bma_json(quoted, sizeof quoted, text);
    if (list->used + strlen(quoted) + 2 < sizeof list->json)
        list->used += sprintf(list->json + list->used, "%s%s", list->used ? "," : "", quoted);
    return TRUE;
}

static BOOL CALLBACK report_window(HWND w, LPARAM param)
{
    static DWORD seen[128];
    static int next;
    (void)param;
    if (!own_visible_window(w)) return TRUE;
    wchar_t title[256] = {0}, class[128] = {0};
    char title_json[600], class_json[300];
    RECT r;
    GetWindowRect(w, &r);
    InternalGetWindowText(w, title, 256);
    GetClassNameW(w, class, 128);
    struct text_list text = {.used = 0};
    text.json[0] = 0;
    EnumChildWindows(w, add_child_text, (LPARAM)&text);

    char line[4600];
    snprintf(line, sizeof line, "\"title\":%s,\"class\":%s,\"width\":%ld,\"height\":%ld,\"text\":[%s]",
             bma_json(title_json, sizeof title_json, title),
             bma_json(class_json, sizeof class_json, class), r.right - r.left, r.bottom - r.top,
             text.json);
    DWORD hash = 2166136261u ^ (DWORD)(ULONG_PTR)w;
    for (const char *p = line; *p; p++) hash = (hash ^ (unsigned char)*p) * 16777619u;
    for (int i = 0; i < 128; i++)
        if (seen[i] == hash) return TRUE;
    seen[next++ % 128] = hash;
    bma_event(session, "{\"event\":\"window\",\"pid\":%lu,\"at_ms\":%llu,%s}",
              (unsigned long)GetCurrentProcessId(), elapsed(), line);
    return TRUE;
}

static BOOL CALLBACK largest_window(HWND w, LPARAM param)
{
    HWND *best = (HWND *)param;
    RECT r, b = {0};
    if (!own_visible_window(w)) return TRUE;
    GetWindowRect(w, &r);
    if (*best) GetWindowRect(*best, &b);
    if ((r.right - r.left) * (r.bottom - r.top) > (b.right - b.left) * (b.bottom - b.top)) *best = w;
    return TRUE;
}

/* For programs that draw with GDI, such as error dialogs and launchers. Reads
 * what Wine holds for the window; DirectX content doesn't show up here. */
static void capture_window(const char *label)
{
    HWND w = NULL;
    EnumWindows(largest_window, (LPARAM)&w);
    if (!w) return;
    EnterCriticalSection(&layered_lock);
    if (w == layered_window && layered_bits) {
        GdiFlush();
        unsigned char *rgb = malloc((size_t)layered_width * layered_height * 3);
        if (rgb) {
            for (size_t i = 0; i < (size_t)layered_width * layered_height; i++) {
                rgb[i * 3] = layered_bits[i * 4 + 2];
                rgb[i * 3 + 1] = layered_bits[i * 4 + 1];
                rgb[i * 3 + 2] = layered_bits[i * 4];
            }
            save_rgb(label, "layered", "gdi", rgb, layered_width, layered_height);
            free(rgb);
        }
        LeaveCriticalSection(&layered_lock);
        return;
    }
    LeaveCriticalSection(&layered_lock);
    RECT r;
    GetWindowRect(w, &r);
    int width = r.right - r.left, height = r.bottom - r.top;
    if (width > 8192 || height > 8192) return;
    BITMAPINFO info = {{sizeof(BITMAPINFOHEADER), width, -height, 1, 32, BI_RGB}};
    void *bits = NULL;
    HDC from = GetDCEx(w, NULL, DCX_WINDOW | DCX_CACHE);
    HDC to = CreateCompatibleDC(from);
    HBITMAP bitmap = CreateDIBSection(to, &info, DIB_RGB_COLORS, &bits, NULL, 0);
    if (bitmap) {
        HGDIOBJ old = SelectObject(to, bitmap);
        if (BitBlt(to, 0, 0, width, height, from, 0, 0, SRCCOPY)) {
            GdiFlush();
            unsigned char *rgb = malloc((size_t)width * height * 3);
            if (rgb) {
                const unsigned char *p = bits;
                for (size_t i = 0; i < (size_t)width * height; i++) {
                    rgb[i * 3] = p[i * 4 + 2];
                    rgb[i * 3 + 1] = p[i * 4 + 1];
                    rgb[i * 3 + 2] = p[i * 4];
                }
                save_rgb(label, "window", "gdi", rgb, width, height);
                free(rgb);
            }
        }
        SelectObject(to, old);
        DeleteObject(bitmap);
    }
    DeleteDC(to);
    ReleaseDC(w, from);
}

/* ---- the watching thread ------------------------------------------------ */

static int something_to_picture(void)
{
    HWND w = NULL;
    if (frames) return 1;
    EnumWindows(largest_window, (LPARAM)&w);
    return w != NULL;
}

static void ask_for_picture(const char *label)
{
    EnterCriticalSection(&capture_lock);
    want.pending = 1;
    want.window_done = 0;
    want.since = GetTickCount64();
    snprintf(want.label, sizeof want.label, "%s", label);
    LeaveCriticalSection(&capture_lock);
}

/* tools/game-test writes a rising number to `request` to ask for a picture. */
static unsigned long read_request(void)
{
    wchar_t path[BMA_PATH];
    char text[32] = {0};
    DWORD got = 0;
    _snwprintf(path, BMA_PATH, L"%ls\\request", session);
    HANDLE f = CreateFileW(path, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                           NULL, OPEN_EXISTING, 0, NULL);
    if (f == INVALID_HANDLE_VALUE) return 0;
    ReadFile(f, text, sizeof text - 1, &got, NULL);
    CloseHandle(f);
    return strtoul(text, NULL, 10);
}

static DWORD WINAPI watch(void *unused)
{
    (void)unused;
    /* Starts from zero, so a request made while the program was still starting
     * is answered too. */
    unsigned long last_request = 0;
    LONG reported = 0;
    for (unsigned tick = 0;; tick++) {
        /* Keys are due to the millisecond, everything else can wait. With --longest-frame
         * the clock may stand still right before one. */
        ULONGLONG key = frames ? bma_next_key() : ~0ull, at = bma_clock();
        DWORD wait = key <= at ? 1 : key - at < 100 ? (DWORD)(key - at) : 100;
        Sleep(longest_frame && wait < 5 ? 5 : wait);

        /* With --longest-frame, the frame that comes at the right time sees to this. */
        char due[32];
        EnterCriticalSection(&capture_lock);
        if (!want.pending && !(longest_frame && frames) && shot_due(due)) ask_for_picture(due);
        LeaveCriticalSection(&capture_lock);
        /* A request stays unanswered until there is something to picture: this
         * process may still be starting, or may only be starting another one. */
        unsigned long request = read_request();
        if (!want.pending && request > last_request && something_to_picture()) {
            char label[32];
            last_request = request;
            snprintf(label, sizeof label, "request%lu", request);
            ask_for_picture(label);
        }

        /* No Present for two seconds: picture the window instead. The clock is
         * read only now, after want.since may have been set; read any earlier,
         * the unsigned difference could wrap and drop the request at once. */
        ULONGLONG last = last_present_ms, now = GetTickCount64();
        if (want.pending && now - want.since >= 2000) {
            if (!want.window_done && now - last >= 2000) {
                want.window_done = 1;
                capture_window(want.label);
                if (!frames) want.pending = 0;
            }
            if (now - want.since >= 10000) want.pending = 0;
        }

        if (frames && (bma_has_keys() || bma_pad_waits())) {
            HWND w = NULL;
            EnumWindows(largest_window, (LPARAM)&w);
            if (w) bma_press_keys(session, w);
            if (w && bma_pad_waits()) bma_bring_to_front(w);
        }

        if (tick % 5 == 0) EnumWindows(report_window, 0);
        if (tick % 10 == 0 && frames != reported) {
            reported = frames;
            report_frames(reported);
        }
    }
    return 0;
}

/* ---- setup -------------------------------------------------------------- */

static void read_settings(void)
{
    wchar_t path[BMA_PATH];
    char line[16384];
    start_ms = GetTickCount64();
    _snwprintf(path, BMA_PATH, L"%ls\\start", session);
    FILE *f = _wfopen(path, L"rb");
    if (f) {
        if (fgets(line, sizeof line, f)) start_ms = strtoull(line, NULL, 10);
        fclose(f);
    }
    _snwprintf(path, BMA_PATH, L"%ls\\config.txt", session);
    f = _wfopen(path, L"rb");
    if (!f) return;
    while (fgets(line, sizeof line, f)) {
        if (!strncmp(line, "shot_ms=", 8) && nshots < MAX_SHOTS) shots[nshots++] = strtoull(line + 8, NULL, 10);
        if (!strncmp(line, "key=", 4)) bma_add_key(line + 4);
        if (!strncmp(line, "pad=", 4)) bma_add_pad(line + 4);
        if (!strncmp(line, "silent=1", 8)) silent = 1;
        if (!strncmp(line, "longest_frame_ms=", 17)) longest_frame = strtoull(line + 17, NULL, 10) * ticks_per_ms;
        if (!strncmp(line, "first_frame_ms=", 15)) first_frame_at = strtoull(line + 15, NULL, 10);
    }
    fclose(f);
}

BOOL WINAPI DllMain(HINSTANCE instance, DWORD reason, void *reserved)
{
    (void)reserved;
    if (reason == DLL_PROCESS_DETACH && frames) report_frames(frames);
    if (reason != DLL_PROCESS_ATTACH) return TRUE;

    self = instance;
    bma_module_dir(self, session);
    InitializeCriticalSection(&patch_lock);
    InitializeCriticalSection(&module_lock);
        InitializeCriticalSection(&layered_lock);
    InitializeCriticalSection(&capture_lock);
    depth_slot = TlsAlloc();
    child_slot = TlsAlloc();
    for (DWORD i = 0; i < 256; i++) {
        DWORD c = i;
        for (int k = 0; k < 8; k++) c = c & 1 ? 0xedb88320u ^ (c >> 1) : c >> 1;
        crc_table[i] = c;
    }
    LARGE_INTEGER per_second;
    QueryPerformanceFrequency(&per_second);
    ticks_per_ms = per_second.QuadPart / 1000;
    read_settings();

    wchar_t exe[BMA_PATH];
    char quoted[1500];
    GetModuleFileNameW(NULL, exe, BMA_PATH);
    bma_event(session, "{\"event\":\"process\",\"pid\":%lu,\"bits\":%d,\"exe\":%s,\"at_ms\":%llu}",
              (unsigned long)GetCurrentProcessId(), BMA_BITS, bma_json(quoted, sizeof quoted, exe),
              elapsed());

    typedef LONG(NTAPI * register_t)(ULONG, void(CALLBACK *)(ULONG, const void *, void *), void *, void **);
    register_t reg = (register_t)GetProcAddress(GetModuleHandleW(L"ntdll.dll"), "LdrRegisterDllNotification");
    void *cookie;
    if (reg) reg(0, on_dll, NULL, &cookie);
    patch_modules();
    bma_replace_xinput(session);
    if (silent) bma_silence(session);

    CloseHandle(CreateThread(NULL, 0, watch, NULL, 0, NULL));
    /* Our parent may be waiting for this. The handle stays open so that the
     * event lasts as long as we do. */
    HANDLE attached = attached_event(GetCurrentProcessId());
    if (attached) SetEvent(attached);
    return TRUE;
}
