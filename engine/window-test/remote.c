/* Draws with Direct3D 11 from one process into windows of another, the way a
 * Chromium browser does: Steam and the EA app show their pages like this.
 *
 *   remote-64.exe                        opens the windows, and starts the others
 *   remote-NN.exe draw WINDOW RRGGBB RRGGBB NAME
 *                                        draws the first colour into that window
 *   remote-NN.exe local                  draws into child windows of its own
 *
 * The first process goes through what happens to such a window in real life. Its
 * window title says what should be visible, as in window.c, with one more letter:
 * "BMA <step> <rrggbb> <x> <y> <w> <h> <R|N|?>". R means that the colour comes
 * from another process, N that nothing from another process may be shown there.
 * L and M are the same for what this process draws itself.
 * viewspy.m reads that and checks. */
#define COBJMACROS
#define INITGUID
#include <windows.h>
#include <d3d11.h>
#include <dxgi.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define BACKGROUND 0x203040

static void say(const char *format, ...)
{
    va_list args;
    va_start(args, format);
    vprintf(format, args);
    va_end(args);
    printf("\n");
    fflush(stdout);
}

static HANDLE named_event(const char *name, const char *what)
{
    char full[128];
    snprintf(full, sizeof full, "bma-remote-%s-%s", name, what);
    return CreateEventA(NULL, FALSE, FALSE, full);
}

/* ---- The process that draws -------------------------------------------------- */

static ID3D11Device *device;
static ID3D11DeviceContext *context;
static IDXGIFactory *factory;

static HRESULT create_swapchain(HWND window, IDXGISwapChain **chain, SIZE *size)
{
    DXGI_SWAP_CHAIN_DESC desc = {0};
    RECT rect;

    GetClientRect(window, &rect);
    size->cx = rect.right > 0 ? rect.right : 1;
    size->cy = rect.bottom > 0 ? rect.bottom : 1;
    desc.BufferDesc.Width = size->cx;
    desc.BufferDesc.Height = size->cy;
    desc.BufferDesc.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    desc.SampleDesc.Count = 1;
    desc.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
    desc.BufferCount = 2;
    desc.OutputWindow = window;
    desc.Windowed = TRUE;
    return IDXGIFactory_CreateSwapChain(factory, (IUnknown *)device, &desc, chain);
}

static HRESULT present(IDXGISwapChain *chain, unsigned colour)
{
    float rgba[4] = {(colour >> 16) / 255.0f, (colour >> 8 & 255) / 255.0f, (colour & 255) / 255.0f, 1};
    ID3D11Texture2D *buffer;
    ID3D11RenderTargetView *view;
    HRESULT hr;

    if (FAILED(hr = IDXGISwapChain_GetBuffer(chain, 0, &IID_ID3D11Texture2D, (void **)&buffer))) return hr;
    hr = ID3D11Device_CreateRenderTargetView(device, (ID3D11Resource *)buffer, NULL, &view);
    ID3D11Texture2D_Release(buffer);
    if (FAILED(hr)) return hr;
    ID3D11DeviceContext_ClearRenderTargetView(context, view, rgba);
    ID3D11RenderTargetView_Release(view);
    return IDXGISwapChain_Present(chain, 0, 0);
}

#define DRAW_CHECK(call)                                                             \
    do {                                                                             \
        HRESULT hr_ = (call);                                                        \
        if (FAILED(hr_)) {                                                           \
            say("DRAW %s: FAILED %s: 0x%08lx", name, #call, (unsigned long)hr_);     \
            return 2;                                                                \
        }                                                                            \
    } while (0)

static int draw(HWND window, unsigned colour, unsigned second_colour, const char *name)
{
    HANDLE quit = named_event(name, "quit"), again = named_event(name, "again");
    IDXGIDevice *dxgi;
    IDXGIAdapter *adapter;
    IDXGISwapChain *chain;
    unsigned frames = 0;
    SIZE size;
    RECT rect;

    DRAW_CHECK(D3D11CreateDevice(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0, NULL, 0, D3D11_SDK_VERSION, &device, NULL, &context));
    DRAW_CHECK(ID3D11Device_QueryInterface(device, &IID_IDXGIDevice, (void **)&dxgi));
    DRAW_CHECK(IDXGIDevice_GetAdapter(dxgi, &adapter));
    DRAW_CHECK(IDXGIAdapter_GetParent(adapter, &IID_IDXGIFactory, (void **)&factory));
    DRAW_CHECK(create_swapchain(window, &chain, &size));

    for (;;) {
        if (!IsWindow(window)) {
            say("DRAW %s: its window is gone after %u frames", name, frames);
            break;
        }
        if (WaitForSingleObject(quit, 0) == WAIT_OBJECT_0) {
            say("DRAW %s: asked to end after %u frames", name, frames);
            break;
        }
        if (WaitForSingleObject(again, 0) == WAIT_OBJECT_0) {
            /* A browser makes its swap chain again after its GPU process had a problem. */
            IDXGISwapChain_Release(chain);
            ID3D11DeviceContext_ClearState(context);
            ID3D11DeviceContext_Flush(context);
            DRAW_CHECK(create_swapchain(window, &chain, &size));
            colour = second_colour;
        }
        /* Nobody tells this process that the window changed. A browser's own process does
         * that. Here, looking at the window does. */
        if (GetClientRect(window, &rect) && rect.right > 0 && rect.bottom > 0 &&
            (rect.right != size.cx || rect.bottom != size.cy)) {
            ID3D11DeviceContext_ClearState(context);
            ID3D11DeviceContext_Flush(context);
            DRAW_CHECK(IDXGISwapChain_ResizeBuffers(chain, 0, rect.right, rect.bottom, DXGI_FORMAT_UNKNOWN, 0));
            size.cx = rect.right;
            size.cy = rect.bottom;
        }
        /* The window can go away between the look at it and this. */
        if (FAILED(present(chain, colour)) && IsWindow(window)) DRAW_CHECK(present(chain, colour));
        frames++;
        Sleep(15);
    }
    IDXGISwapChain_Release(chain);
    ID3D11DeviceContext_Release(context);
    ID3D11Device_Release(device);
    return frames ? 0 : 3;
}

/* ---- The process with the windows --------------------------------------------- */

static char self[MAX_PATH];
static HWND top;
static int hold = 2000, failed;

static void pump(int milliseconds)
{
    DWORD end = GetTickCount() + milliseconds;
    MSG msg;

    for (;;) {
        while (PeekMessageA(&msg, NULL, 0, 0, PM_REMOVE)) DispatchMessageA(&msg);
        int left = (int)(end - GetTickCount());
        if (left <= 0) break;
        MsgWaitForMultipleObjects(0, NULL, FALSE, left, QS_ALLINPUT);
    }
}

static void result(int ok, const char *what)
{
    say("HOST %s  %s", ok ? "PASS" : "FAIL", what);
    if (!ok) failed = 1;
}

/* Says what should be visible in an area of the window, and leaves time to look. */
static void show_rect(const char *step, unsigned colour, RECT rect, char kind)
{
    char title[160];

    snprintf(title, sizeof title, "BMA %s %06x %ld %ld %ld %ld %c", step, colour, rect.left, rect.top,
             rect.right - rect.left, rect.bottom - rect.top, kind);
    SetWindowTextA(top, title);
    pump(hold);
}

static RECT area_of(HWND window)
{
    RECT rect;
    GetClientRect(window, &rect);
    MapWindowPoints(window, top, (POINT *)&rect, 2);
    return rect;
}

static void show(const char *step, unsigned colour, HWND window, char kind)
{
    show_rect(step, colour, area_of(window), kind);
}

static HANDLE start_drawing(HWND window, int bits, unsigned colour, unsigned second_colour, const char *name)
{
    char program[MAX_PATH], command[MAX_PATH + 128], *dash;
    STARTUPINFOA startup = {.cb = sizeof startup};
    PROCESS_INFORMATION process;

    /* The other one is next to this one: remote-32.exe and remote-64.exe. */
    strcpy(program, self);
    if ((dash = strrchr(program, '-')) && strlen(dash) >= 3) memcpy(dash + 1, bits == 32 ? "32" : "64", 2);
    snprintf(command, sizeof command, "\"%s\" draw %llu %06x %06x %s", program, (unsigned long long)(ULONG_PTR)window,
             colour, second_colour, name);
    if (!CreateProcessA(NULL, command, NULL, NULL, TRUE, 0, NULL, NULL, &startup, &process)) {
        say("HOST FAIL  starting %s: error %lu", command, GetLastError());
        failed = 1;
        return NULL;
    }
    CloseHandle(process.hThread);
    return process.hProcess;
}

/* Waits for a process that should end by itself, and says how it ended. */
static void expect_end(HANDLE process, const char *what)
{
    DWORD end = GetTickCount() + 5000, code = STILL_ACTIVE;
    char text[160];

    if (!process) return;
    while (WaitForSingleObject(process, 0) != WAIT_OBJECT_0 && GetTickCount() < end) pump(50);
    GetExitCodeProcess(process, &code);
    if (code == STILL_ACTIVE) {
        snprintf(text, sizeof text, "%s: it still runs after 5 seconds", what);
        TerminateProcess(process, 9);
    } else {
        snprintf(text, sizeof text, "%s: it ended with %lu", what, code);
    }
    result(code == 0, text);
    CloseHandle(process);
}

static void expect_running(HANDLE process, const char *what)
{
    DWORD code = 0;
    char text[160];

    if (!process) return;
    GetExitCodeProcess(process, &code);
    snprintf(text, sizeof text, "%s%s", what, code == STILL_ACTIVE ? "" : ": it ended early");
    result(code == STILL_ACTIVE, text);
}

static LRESULT CALLBACK window_proc(HWND window, UINT message, WPARAM wp, LPARAM lp)
{
    return DefWindowProcA(window, message, wp, lp);
}

static int host(void)
{
    WNDCLASSA class = {0};
    HANDLE first, second, third, fourth;
    HWND panel, page, other;
    RECT rect = {0, 0, 640, 480}, where;

    if (getenv("BMA_STEP_MS")) hold = atoi(getenv("BMA_STEP_MS"));

    class.lpfnWndProc = window_proc;
    class.hInstance = GetModuleHandleA(NULL);
    class.lpszClassName = "bma-remote-test";
    class.hbrBackground = CreateSolidBrush(RGB(BACKGROUND >> 16, BACKGROUND >> 8 & 255, BACKGROUND & 255));
    RegisterClassA(&class);
    class.lpszClassName = "bma-remote-page";
    class.hbrBackground = NULL;
    RegisterClassA(&class);

    AdjustWindowRect(&rect, WS_OVERLAPPEDWINDOW, FALSE);
    top = CreateWindowA("bma-remote-test", "", WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN, 120, 120, rect.right - rect.left,
                        rect.bottom - rect.top, 0, 0, class.hInstance, NULL);
    /* As in a browser, the window that gets the picture is inside another child window. */
    panel = CreateWindowA("bma-remote-test", "", WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN, 20, 20, 360, 260, top, 0, class.hInstance, NULL);
    page = CreateWindowA("bma-remote-page", "", WS_CHILD | WS_VISIBLE, 20, 10, 320, 200, panel, 0, class.hInstance, NULL);
    ShowWindow(top, SW_SHOWNOACTIVATE);
    pump(200);

    first = start_drawing(page, 64, 0xff0000, 0x00ff00, "first");
    pump(1500);
    show("child", 0xff0000, page, 'R');
    expect_running(first, "a 64-bit process draws into a child window of this one");

    SetWindowPos(panel, 0, 240, 150, 0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
    show("parent-moved", 0xff0000, page, 'R');

    SetWindowPos(page, 0, 60, 40, 240, 180, SWP_NOZORDER | SWP_NOACTIVATE);
    show("resized", 0xff0000, page, 'R');

    where = area_of(page);
    ShowWindow(panel, SW_HIDE);
    show_rect("parent-hidden", BACKGROUND, where, 'N');
    ShowWindow(panel, SW_SHOWNA);
    show("parent-shown", 0xff0000, page, 'R');

    ShowWindow(page, SW_HIDE);
    show_rect("hidden", BACKGROUND, where, 'N');
    ShowWindow(page, SW_SHOWNA);
    show("shown", 0xff0000, page, 'R');

    SetEvent(named_event("first", "again"));
    show("swapchain-again", 0x00ff00, page, 'R');
    expect_running(first, "it made its swap chain again for the same window");

    other = CreateWindowA("bma-remote-page", "", WS_CHILD | WS_VISIBLE, 30, 40, 180, 140, top, 0, class.hInstance, NULL);
    second = start_drawing(other, 32, 0x0000ff, 0x0000ff, "second");
    pump(1500);
    show("second-window", 0x0000ff, other, 'R');
    show("first-still-there", 0x00ff00, page, 'R');
    expect_running(second, "a 32-bit process draws into a second window at the same time");

    /* A crash releases nothing. The picture has to go, and the next process has to get the window. */
    if (second) TerminateProcess(second, 7);
    pump(300);
    show("drawer-crashed", BACKGROUND, other, '?');
    third = start_drawing(other, 64, 0xffff00, 0xffff00, "third");
    pump(1500);
    show("drawer-restarted", 0xffff00, other, 'R');

    SetEvent(named_event("third", "quit"));
    expect_end(third, "a process that releases its swap chain");
    show("released", BACKGROUND, other, 'N');

    where = area_of(page);
    DestroyWindow(panel);
    show_rect("closed", BACKGROUND, where, 'N');
    expect_end(first, "the process whose window closed");
    DestroyWindow(other);

    fourth = start_drawing(top, 64, 0xff00ff, 0xff00ff, "fourth");
    pump(1500);
    show("toplevel", 0xff00ff, top, 'R');
    expect_running(fourth, "a process draws into a toplevel window of this one");

    /* The last one finds out by itself that this process is gone. The script waits for it. */
    say(failed ? "HOST FAILED" : "HOST DONE");
    return failed;
}

/* What a program draws into a child window of its own, as a browser does that has its GPU code in
 * the same process, is shown by a view that knows nothing about the windows in between. */
static int local(void)
{
    WNDCLASSA class = {0};
    IDXGISwapChain *chain, *late_chain;
    IDXGIAdapter *adapter;
    IDXGIDevice *dxgi;
    HWND panel, page, late;
    RECT rect = {0, 0, 640, 480}, where;
    const char *name = "local";
    SIZE size;

    if (getenv("BMA_STEP_MS")) hold = atoi(getenv("BMA_STEP_MS"));
    DRAW_CHECK(D3D11CreateDevice(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0, NULL, 0, D3D11_SDK_VERSION, &device, NULL, &context));
    DRAW_CHECK(ID3D11Device_QueryInterface(device, &IID_IDXGIDevice, (void **)&dxgi));
    DRAW_CHECK(IDXGIDevice_GetAdapter(dxgi, &adapter));
    DRAW_CHECK(IDXGIAdapter_GetParent(adapter, &IID_IDXGIFactory, (void **)&factory));

    class.lpfnWndProc = window_proc;
    class.hInstance = GetModuleHandleA(NULL);
    class.lpszClassName = "bma-remote-test";
    class.hbrBackground = CreateSolidBrush(RGB(BACKGROUND >> 16, BACKGROUND >> 8 & 255, BACKGROUND & 255));
    RegisterClassA(&class);
    class.lpszClassName = "bma-remote-page";
    class.hbrBackground = NULL;
    RegisterClassA(&class);

    AdjustWindowRect(&rect, WS_OVERLAPPEDWINDOW, FALSE);
    top = CreateWindowA("bma-remote-test", "", WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN, 120, 120, rect.right - rect.left,
                        rect.bottom - rect.top, 0, 0, class.hInstance, NULL);
    panel = CreateWindowA("bma-remote-test", "", WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN, 20, 20, 300, 220, top, 0, class.hInstance, NULL);
    page = CreateWindowA("bma-remote-page", "", WS_CHILD | WS_VISIBLE, 20, 10, 240, 180, panel, 0, class.hInstance, NULL);
    ShowWindow(top, SW_SHOWNOACTIVATE);
    pump(200);

    DRAW_CHECK(create_swapchain(page, &chain, &size));
    DRAW_CHECK(present(chain, 0xff0000));
    show("local", 0xff0000, page, 'L');

    SetWindowPos(panel, 0, 240, 30, 0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
    show("local-parent-moved", 0xff0000, page, 'L');

    where = area_of(page);
    ShowWindow(page, SW_HIDE);
    show_rect("local-hidden", BACKGROUND, where, 'M');
    ShowWindow(page, SW_SHOWNA);
    DRAW_CHECK(present(chain, 0xff0000));
    show("local-shown", 0xff0000, page, 'L');

    ShowWindow(panel, SW_HIDE);
    show_rect("local-parent-hidden", BACKGROUND, where, 'M');
    ShowWindow(panel, SW_SHOWNA);
    DRAW_CHECK(present(chain, 0xff0000));
    show("local-parent-shown", 0xff0000, page, 'L');

    ShowWindow(top, SW_HIDE);
    pump(200);
    ShowWindow(top, SW_SHOWNOACTIVATE);
    DRAW_CHECK(present(chain, 0xff0000));
    show("local-window-shown-again", 0xff0000, page, 'L');

    /* Some programs make a window visible without telling anyone. Its picture shows all the same. */
    late = CreateWindowA("bma-remote-page", "", WS_CHILD, 30, 290, 200, 150, top, 0, class.hInstance, NULL);
    DRAW_CHECK(create_swapchain(late, &late_chain, &size));
    SetWindowLongA(late, GWL_STYLE, WS_CHILD | WS_VISIBLE);
    DRAW_CHECK(present(late_chain, 0x00ff00));
    show("local-visible-by-style", 0x00ff00, late, 'L');

    /* A window can close before the program gives up what it draws there. Changes to the windows
     * around it must leave its view alone, which is gone. */
    DestroyWindow(late);
    SetWindowPos(top, 0, 150, 150, 0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
    SetWindowPos(panel, 0, 200, 60, 0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
    show("local-other-closed", 0xff0000, page, 'L');

    IDXGISwapChain_Release(late_chain);
    IDXGISwapChain_Release(chain);
    say(failed ? "HOST FAILED" : "HOST DONE");
    return failed;
}

int main(int argc, char **argv)
{
    GetModuleFileNameA(NULL, self, sizeof self);
    if (argc == 6 && !strcmp(argv[1], "draw"))
        return draw((HWND)(ULONG_PTR)strtoull(argv[2], NULL, 10), strtoul(argv[3], NULL, 16), strtoul(argv[4], NULL, 16), argv[5]);
    if (argc == 2 && !strcmp(argv[1], "local")) return local();
    return host();
}
