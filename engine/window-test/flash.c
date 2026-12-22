/* Paints a window with GDI again and again, while Direct3D 11 or OpenGL draws into
 * it. Programs with their own title bar do this, among them the EA app.
 *
 *   flash-64.exe                 goes through all cases
 *   flash-64.exe draw WINDOW     draws into that window with Direct3D 11
 *
 * Prints "CASE <name>" before and "END <frames>" after each case. flashspy.m says in
 * between what macOS was told to hide, and flash-test.sh compares. */
#define COBJMACROS
#define INITGUID
#include <windows.h>
#include <d3d11.h>
#include <dxgi.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static ID3D11Device *device;
static ID3D11DeviceContext *context;
static IDXGISwapChain *chain;

static void check(HRESULT hr, const char *what)
{
    if (SUCCEEDED(hr)) return;
    printf("FAIL  %s: 0x%08lx\n", what, (unsigned long)hr);
    fflush(stdout);
    ExitProcess(2);
}

static void d3d_start(HWND window)
{
    DXGI_SWAP_CHAIN_DESC desc = {0};
    RECT rect;

    GetClientRect(window, &rect);
    desc.BufferDesc.Width = rect.right;
    desc.BufferDesc.Height = rect.bottom;
    desc.BufferDesc.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    desc.SampleDesc.Count = 1;
    desc.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
    desc.BufferCount = 2;
    desc.OutputWindow = window;
    desc.Windowed = TRUE;
    check(D3D11CreateDeviceAndSwapChain(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0, NULL, 0, D3D11_SDK_VERSION, &desc,
                                        &chain, &device, NULL, &context), "creating a swap chain");
}

static void d3d_frame(void)
{
    static const float red[4] = {1, 0, 0, 1};
    ID3D11RenderTargetView *view;
    ID3D11Texture2D *buffer;

    check(IDXGISwapChain_GetBuffer(chain, 0, &IID_ID3D11Texture2D, (void **)&buffer), "GetBuffer");
    check(ID3D11Device_CreateRenderTargetView(device, (ID3D11Resource *)buffer, NULL, &view), "CreateRenderTargetView");
    ID3D11Texture2D_Release(buffer);
    ID3D11DeviceContext_ClearRenderTargetView(context, view, red);
    ID3D11RenderTargetView_Release(view);
    check(IDXGISwapChain_Present(chain, 0, 0), "Present");
}

static void d3d_end(void)
{
    IDXGISwapChain_Release(chain);
    ID3D11DeviceContext_Release(context);
    ID3D11Device_Release(device);
}

static HDC gl_start(HWND window)
{
    PIXELFORMATDESCRIPTOR format = {.nSize = sizeof format, .nVersion = 1, .cColorBits = 32,
                                    .dwFlags = PFD_DRAW_TO_WINDOW | PFD_SUPPORT_OPENGL | PFD_DOUBLEBUFFER};
    HDC dc = GetDC(window);
    HGLRC gl;

    if (!SetPixelFormat(dc, ChoosePixelFormat(dc, &format), &format) || !(gl = wglCreateContext(dc)) || !wglMakeCurrent(dc, gl))
        check(E_FAIL, "starting OpenGL");
    return dc;
}

static void pump(int milliseconds)
{
    DWORD end = GetTickCount() + milliseconds;
    MSG msg;

    do {
        while (PeekMessageA(&msg, NULL, 0, 0, PM_REMOVE)) DispatchMessageA(&msg);
        Sleep(5);
    } while ((int)(end - GetTickCount()) > 0);
}

/* what: d for Direct3D 11 in this process, o in another process, g for OpenGL */
static void run_case(const char *name, char what, BOOL child)
{
    HWND top, target;
    HDC dc, gl = NULL;
    RECT strip = {0, 0, 480, 30};
    HANDLE process = NULL;
    DWORD code = STILL_ACTIVE;
    int i;

    top = CreateWindowA("bma-flash-test", "TEST-do-not-play", WS_POPUP | WS_CLIPCHILDREN, 150, 150, 480, 320, 0, 0, 0, NULL);
    target = child ? CreateWindowA("bma-flash-test", "", WS_CHILD | WS_VISIBLE, 0, 30, 480, 290, top, 0, 0, NULL) : top;
    ShowWindow(top, SW_SHOWNOACTIVATE);
    pump(200);

    if (what == 'd') d3d_start(target);
    if (what == 'g') gl = gl_start(target);
    if (what == 'o') {
        char self[MAX_PATH], command[MAX_PATH + 64];
        STARTUPINFOA startup = {.cb = sizeof startup};
        PROCESS_INFORMATION info;
        GetModuleFileNameA(NULL, self, sizeof self);
        snprintf(command, sizeof command, "\"%s\" draw %llu", self, (unsigned long long)(ULONG_PTR)target);
        if (!CreateProcessA(NULL, command, NULL, NULL, TRUE, 0, NULL, NULL, &startup, &info)) check(E_FAIL, "starting the other process");
        CloseHandle(info.hThread);
        process = info.hProcess;
        pump(1500);
    }

    dc = GetDC(top);
    for (i = 0; i < 160; i++) {
        /* The first frames may still show and hide things to set the window up. */
        if (i == 40) {
            printf("CASE %s\n", name);
            fflush(stdout);
        }
        HBRUSH brush = CreateSolidBrush(RGB(i, 255 - i, 128));
        FillRect(dc, &strip, brush);
        DeleteObject(brush);
        GdiFlush();
        pump(10);
        if (what == 'd') d3d_frame();
        if (what == 'g') SwapBuffers(gl);
        pump(10);
    }
    if (process) GetExitCodeProcess(process, &code);
    printf("END %s\n", code == STILL_ACTIVE ? "ok" : "the other process ended early");
    fflush(stdout);
    ReleaseDC(top, dc);

    if (what == 'd') d3d_end();
    if (what == 'g') {
        HGLRC current = wglGetCurrentContext();
        wglMakeCurrent(NULL, NULL);
        wglDeleteContext(current);
        ReleaseDC(target, gl);
    }
    DestroyWindow(top);
    if (process) {
        if (WaitForSingleObject(process, 5000) != WAIT_OBJECT_0) TerminateProcess(process, 9);
        CloseHandle(process);
    }
    pump(200);
}

int main(int argc, char **argv)
{
    WNDCLASSA class = {.lpfnWndProc = DefWindowProcA, .lpszClassName = "bma-flash-test", .style = CS_OWNDC};

    if (argc == 3 && !strcmp(argv[1], "draw")) {
        HWND window = (HWND)(ULONG_PTR)strtoull(argv[2], NULL, 10);
        d3d_start(window);
        while (IsWindow(window)) {
            d3d_frame();
            Sleep(15);
        }
        d3d_end();
        return 0;
    }
    class.hInstance = GetModuleHandleA(NULL);
    RegisterClassA(&class);
    run_case("d3d11-window", 'd', FALSE);
    run_case("d3d11-child", 'd', TRUE);
    run_case("other-process-window", 'o', FALSE);
    run_case("other-process-child", 'o', TRUE);
    run_case("opengl-window", 'g', FALSE);
    run_case("opengl-child", 'g', TRUE);
    printf("DONE\n");
    return 0;
}
