/* A pretend game for scale-test.sh: one window without a frame that covers the
 * whole Windows screen, the way a game in a Wine desktop does. It draws a
 * picture whose corners can be told apart, and writes down every size and mouse
 * message it gets, so the test can tell what the Windows side noticed.
 *
 *   --draw gdi|d3d9|d3d11   how to draw (default gdi)
 *   --seconds N             run for N seconds (default 20)
 *   --log PATH              where to write (default: standard output)
 *   --title TEXT            the window's title
 *   --exclusive y           ask Direct3D for exclusive full screen
 *
 * A right click makes it hold the pointer in the middle quarter of the window
 * and move it to the centre, as a game does for mouse look. The next right
 * click lets it go again. In exclusive full screen it moves it there for each
 * frame.
 */
#define COBJMACROS
#define INITGUID
#include <windows.h>
#include <d3d9.h>
#include <d3d11.h>
#include <dxgi.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define BACKGROUND 0x2040c0
#define ORANGE 0xff8000
#define GREEN 0x00c864

static FILE *out;
static ULONGLONG start;
static int width, height, holding, exclusive;
static IDXGISwapChain *chain;

static void note(const char *format, ...)
{
    va_list args;
    fprintf(out, "%7.3f ", (GetTickCount64() - start) / 1000.0);
    va_start(args, format);
    vfprintf(out, format, args);
    va_end(args);
    fputc('\n', out);
    fflush(out);
}

static const char *argument(int argc, char **argv, const char *name, const char *otherwise)
{
    for (int i = 1; i + 1 < argc; i++)
        if (!strcmp(argv[i], name)) return argv[i + 1];
    return otherwise;
}

/* Orange near the top left, green near the bottom right, each an eighth of the
 * window from its corner and a quarter of it in size. */
static RECT block(int which)
{
    RECT r;
    if (!which) SetRect(&r, width / 8, height / 8, width * 3 / 8, height * 3 / 8);
    else SetRect(&r, width * 5 / 8, height * 5 / 8, width * 7 / 8, height * 7 / 8);
    return r;
}

static LRESULT CALLBACK window_proc(HWND window, UINT message, WPARAM wp, LPARAM lp)
{
    POINT cursor = {-1, -1};
    switch (message) {
    case WM_MOUSEMOVE:
    case WM_LBUTTONDOWN:
    case WM_LBUTTONUP:
    case WM_RBUTTONDOWN:
    case WM_RBUTTONUP:
        GetCursorPos(&cursor);
        note("%s client %d %d cursor %ld %ld",
             message == WM_MOUSEMOVE ? "MOVE" : message == WM_LBUTTONDOWN ? "LEFT-DOWN" :
             message == WM_LBUTTONUP ? "LEFT-UP" : message == WM_RBUTTONDOWN ? "RIGHT-DOWN" : "RIGHT-UP",
             (short)LOWORD(lp), (short)HIWORD(lp), cursor.x, cursor.y);
        if (message == WM_RBUTTONDOWN) {
            RECT hold = {width / 4, height / 4, width * 3 / 4, height * 3 / 4};
            holding = !holding;
            if (holding) {
                note("ClipCursor %ld %ld %ld %ld -> %d", hold.left, hold.top, hold.right, hold.bottom, ClipCursor(&hold));
                note("SetCursorPos %d %d -> %d", width / 2, height / 2, SetCursorPos(width / 2, height / 2));
                GetCursorPos(&cursor);
                note("HOLDING cursor %ld %ld", cursor.x, cursor.y);
            } else
                note("ClipCursor none -> %d", ClipCursor(NULL));
        }
        return 0;
    case WM_MOUSEWHEEL:
        note("WHEEL %d screen %d %d", (short)HIWORD(wp), (short)LOWORD(lp), (short)HIWORD(lp));
        return 0;
    case WM_INPUT: {
        RAWINPUT raw;
        UINT size = sizeof raw;
        if (GetRawInputData((HRAWINPUT)lp, RID_INPUT, &raw, &size, sizeof(RAWINPUTHEADER)) != (UINT)-1 &&
            raw.header.dwType == RIM_TYPEMOUSE)
            note("RAW %s %ld %ld", raw.data.mouse.usFlags & MOUSE_MOVE_ABSOLUTE ? "absolute" : "relative",
                 raw.data.mouse.lLastX, raw.data.mouse.lLastY);
        break;
    }
    case WM_SIZE:
        note("SIZE %d %d kind %d", LOWORD(lp), HIWORD(lp), (int)wp);
        break;
    case WM_MOVE:
        note("MOVED %d %d", (short)LOWORD(lp), (short)HIWORD(lp));
        break;
    case WM_DISPLAYCHANGE:
        note("DISPLAYCHANGE %d %d", LOWORD(lp), HIWORD(lp));
        break;
    case WM_ACTIVATEAPP:
        note("ACTIVATEAPP %d", (int)wp);
        /* As Need for Speed: Most Wanted does it, which doesn't go back by itself later. With
         * Direct3D 9, Direct3D leaves full screen and minimizes the window. */
        if (!wp && exclusive && chain) {
            DXGI_MODE_DESC mode = {width, height, {60, 1}, DXGI_FORMAT_R8G8B8A8_UNORM};
            IDXGISwapChain_ResizeTarget(chain, &mode);
            note("SetFullscreenState 0 -> %lx", (unsigned long)IDXGISwapChain_SetFullscreenState(chain, FALSE, NULL));
        }
        break;
    case WM_KEYDOWN:
        if (!(lp & 0x40000000)) note("KEY-DOWN %d", (int)wp); /* not when it repeats */
        break;
    case WM_KEYUP:
        note("KEY-UP %d", (int)wp);
        break;
    case WM_SYSCOMMAND:
        note("SYSCOMMAND %04x", (unsigned)wp & 0xfff0);
        break;
    case WM_CLOSE:
        note("CLOSE");
        PostQuitMessage(0);
        return 0;
    }
    return DefWindowProcA(window, message, wp, lp);
}

/* ---- drawing ---- */

static void draw_gdi(HWND window)
{
    HDC dc = GetDC(window);
    RECT all = {0, 0, width, height}, o = block(0), g = block(1);
    HBRUSH b = CreateSolidBrush(RGB(BACKGROUND >> 16, BACKGROUND >> 8 & 255, BACKGROUND & 255));
    HBRUSH bo = CreateSolidBrush(RGB(ORANGE >> 16, ORANGE >> 8 & 255, ORANGE & 255));
    HBRUSH bg = CreateSolidBrush(RGB(GREEN >> 16, GREEN >> 8 & 255, GREEN & 255));
    FillRect(dc, &all, b);
    FillRect(dc, &o, bo);
    FillRect(dc, &g, bg);
    DeleteObject(b);
    DeleteObject(bo);
    DeleteObject(bg);
    ReleaseDC(window, dc);
    GdiFlush();
}

static IDirect3DDevice9 *device9;

static int start_d3d9(HWND window)
{
    D3DPRESENT_PARAMETERS pp = {0};
    IDirect3D9 *d3d = Direct3DCreate9(D3D_SDK_VERSION);
    if (!d3d) return 0;
    pp.Windowed = !exclusive;
    pp.SwapEffect = D3DSWAPEFFECT_DISCARD;
    pp.BackBufferFormat = D3DFMT_X8R8G8B8;
    pp.BackBufferWidth = width;
    pp.BackBufferHeight = height;
    pp.hDeviceWindow = window;
    return SUCCEEDED(IDirect3D9_CreateDevice(d3d, 0, D3DDEVTYPE_HAL, window,
                                             D3DCREATE_SOFTWARE_VERTEXPROCESSING, &pp, &device9));
}

static void draw_d3d9(void)
{
    RECT o = block(0), g = block(1);
    D3DRECT orange = {o.left, o.top, o.right, o.bottom}, green = {g.left, g.top, g.right, g.bottom};
    IDirect3DDevice9_Clear(device9, 0, NULL, D3DCLEAR_TARGET, 0xff000000 | BACKGROUND, 1, 0);
    IDirect3DDevice9_Clear(device9, 1, &orange, D3DCLEAR_TARGET, 0xff000000 | ORANGE, 1, 0);
    IDirect3DDevice9_Clear(device9, 1, &green, D3DCLEAR_TARGET, 0xff000000 | GREEN, 1, 0);
    IDirect3DDevice9_Present(device9, NULL, NULL, NULL, NULL);
}

static ID3D11Device *device11;
static ID3D11DeviceContext *context11;
static ID3D11Texture2D *picture;

static int start_d3d11(HWND window)
{
    DXGI_SWAP_CHAIN_DESC desc = {0};
    D3D11_TEXTURE2D_DESC td = {0};
    D3D11_SUBRESOURCE_DATA data = {0};
    RECT o = block(0), g = block(1);
    DWORD *pixels = malloc(width * height * 4);

    desc.BufferDesc.Width = width;
    desc.BufferDesc.Height = height;
    desc.BufferDesc.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    desc.SampleDesc.Count = 1;
    desc.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
    desc.BufferCount = 2;
    desc.OutputWindow = window;
    desc.Windowed = TRUE;
    if (FAILED(D3D11CreateDeviceAndSwapChain(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0, NULL, 0, D3D11_SDK_VERSION,
                                             &desc, &chain, &device11, NULL, &context11)))
        return 0;
    if (exclusive && FAILED(IDXGISwapChain_SetFullscreenState(chain, TRUE, NULL))) return 0;

    /* Red and blue are swapped in this format. */
#define SWAP(c) (0xff000000 | ((c) & 0xff00) | ((c) >> 16 & 255) | ((c) & 255) << 16)
    for (int y = 0; y < height; y++)
        for (int x = 0; x < width; x++) {
            POINT p = {x, y};
            pixels[y * width + x] = PtInRect(&o, p) ? SWAP(ORANGE) : PtInRect(&g, p) ? SWAP(GREEN) : SWAP(BACKGROUND);
        }
    td.Width = width;
    td.Height = height;
    td.MipLevels = td.ArraySize = 1;
    td.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    td.SampleDesc.Count = 1;
    data.pSysMem = pixels;
    data.SysMemPitch = width * 4;
    return SUCCEEDED(ID3D11Device_CreateTexture2D(device11, &td, &data, &picture));
}

static void draw_d3d11(void)
{
    ID3D11Texture2D *buffer;
    if (FAILED(IDXGISwapChain_GetBuffer(chain, 0, &IID_ID3D11Texture2D, (void **)&buffer))) return;
    ID3D11DeviceContext_CopyResource(context11, (ID3D11Resource *)buffer, (ID3D11Resource *)picture);
    ID3D11Texture2D_Release(buffer);
    IDXGISwapChain_Present(chain, 1, 0);
}

int main(int argc, char **argv)
{
    const char *draw = argument(argc, argv, "--draw", "gdi");
    const char *log = argument(argc, argv, "--log", NULL);
    double seconds = atof(argument(argc, argv, "--seconds", "20"));
    RAWINPUTDEVICE raw = {1, 2, 0, NULL};
    WNDCLASSA class = {0};
    RECT rect;
    HWND window;
    int frames = 0;

    out = log ? fopen(log, "w") : stdout;
    if (!out) return 2;
    exclusive = argument(argc, argv, "--exclusive", "n")[0] == 'y';
    start = GetTickCount64();
    width = GetSystemMetrics(SM_CXSCREEN);
    height = GetSystemMetrics(SM_CYSCREEN);
    note("SCREEN %d %d", width, height);

    class.lpfnWndProc = window_proc;
    class.hInstance = GetModuleHandleA(NULL);
    class.lpszClassName = "bma-pretend-game";
    // A pointer of its own, 32x32 with the hot spot at 8,8, as many games have.
    BYTE opaque[128] = {0}, white[128];
    memset(white, 0xff, sizeof(white));
    class.hCursor = CreateCursor(NULL, 8, 8, 32, 32, opaque, white);
    class.hbrBackground = GetStockObject(BLACK_BRUSH);
    RegisterClassA(&class);
    window = CreateWindowA("bma-pretend-game", argument(argc, argv, "--title", "TEST-do-not-play"),
                           exclusive ? WS_CAPTION | WS_SYSMENU | WS_MINIMIZEBOX : WS_POPUP,
                           0, 0, width, height, 0, 0, class.hInstance, NULL);
    ShowWindow(window, SW_SHOW);
    SetForegroundWindow(window);
    raw.hwndTarget = window;
    RegisterRawInputDevices(&raw, 1, sizeof raw);

    if (!strcmp(draw, "d3d9") && !start_d3d9(window)) return note("FAIL no Direct3D 9"), 1;
    if (!strcmp(draw, "d3d11") && !start_d3d11(window)) return note("FAIL no Direct3D 11"), 1;
    note("DRAWING %s", draw);

    for (;;) {
        MSG msg;
        double t;
        while (PeekMessageA(&msg, NULL, 0, 0, PM_REMOVE)) {
            if (msg.message == WM_QUIT) goto done;
            DispatchMessageA(&msg);
        }
        t = (GetTickCount64() - start) / 1000.0;
        if (t >= seconds) break;
        /* Windows lets go when another program comes to the front, so games ask again and again. */
        if (holding && GetForegroundWindow() == window) {
            RECT hold = {width / 4, height / 4, width * 3 / 4, height * 3 / 4};
            ClipCursor(&hold);
            if (exclusive) SetCursorPos(width / 2, height / 2);
        }
        if (!strcmp(draw, "d3d9")) draw_d3d9();
        else if (!strcmp(draw, "d3d11")) draw_d3d11();
        else draw_gdi(window);
        if (!(++frames % 60)) {
            RECT client;
            POINT cursor = {-1, -1};
            GetWindowRect(window, &rect);
            GetClientRect(window, &client);
            GetCursorPos(&cursor);
            note("STATE frames %d window %ld %ld %ld %ld client %ld %ld screen %d %d foreground %d cursor %ld %ld", frames,
                 rect.left, rect.top, rect.right, rect.bottom, client.right, client.bottom,
                 GetSystemMetrics(SM_CXSCREEN), GetSystemMetrics(SM_CYSCREEN), GetForegroundWindow() == window,
                 cursor.x, cursor.y);
        }
        Sleep(15);
    }
done:
    note("DONE frames %d", frames);
    return 0;
}
