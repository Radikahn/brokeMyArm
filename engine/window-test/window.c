/* Draws solid colours into a real window with Direct3D 11, through the situations
 * that can leave Wine's view of the picture hidden or misplaced. The window title
 * says which colour should be on screen and where: "BMA <step> <rrggbb> <x> <y>
 * <w> <h>", relative to the client area. viewspy.m reads that and checks. */
#define COBJMACROS
#define INITGUID
#include <windows.h>
#include <d3d11.h>
#include <dxgi.h>
#include <stdio.h>
#include <stdlib.h>

static ID3D11Device *device;
static ID3D11DeviceContext *context;
static IDXGIFactory *factory;

#define CHECK(call)                                                            \
    do {                                                                       \
        HRESULT hr_ = (call);                                                  \
        if (FAILED(hr_)) {                                                     \
            printf("FAIL  %s: 0x%08lx\n", #call, (unsigned long)hr_);          \
            fflush(stdout);                                                    \
            ExitProcess(1);                                                    \
        }                                                                      \
    } while (0)

static LRESULT CALLBACK window_proc(HWND window, UINT message, WPARAM wp, LPARAM lp)
{
    return DefWindowProcA(window, message, wp, lp);
}

static IDXGISwapChain *create_swapchain(HWND window)
{
    RECT rect;
    IDXGISwapChain *chain;
    DXGI_SWAP_CHAIN_DESC desc = {0};

    GetClientRect(window, &rect);
    desc.BufferDesc.Width = rect.right;
    desc.BufferDesc.Height = rect.bottom;
    desc.BufferDesc.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    desc.SampleDesc.Count = 1;
    desc.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
    desc.BufferCount = 2;
    desc.OutputWindow = window;
    desc.Windowed = TRUE;
    CHECK(IDXGIFactory_CreateSwapChain(factory, (IUnknown *)device, &desc, &chain));
    return chain;
}

static void resize_buffers(IDXGISwapChain *chain)
{
    ID3D11DeviceContext_ClearState(context);
    ID3D11DeviceContext_Flush(context);
    CHECK(IDXGISwapChain_ResizeBuffers(chain, 0, 0, 0, DXGI_FORMAT_UNKNOWN, 0));
}

static void present(IDXGISwapChain *chain, unsigned colour)
{
    float rgba[4] = {(colour >> 16) / 255.0f, (colour >> 8 & 255) / 255.0f, (colour & 255) / 255.0f, 1};
    ID3D11Texture2D *buffer;
    ID3D11RenderTargetView *view;

    CHECK(IDXGISwapChain_GetBuffer(chain, 0, &IID_ID3D11Texture2D, (void **)&buffer));
    CHECK(ID3D11Device_CreateRenderTargetView(device, (ID3D11Resource *)buffer, NULL, &view));
    ID3D11DeviceContext_ClearRenderTargetView(context, view, rgba);
    CHECK(IDXGISwapChain_Present(chain, 1, 0));
    ID3D11RenderTargetView_Release(view);
    ID3D11Texture2D_Release(buffer);
}

/* Announces what should be visible and keeps presenting it for two seconds. */
static void show(const char *step, HWND top, HWND window, IDXGISwapChain *chain, unsigned colour)
{
    char title[128];
    RECT rect;
    MSG msg;
    DWORD end = GetTickCount() + 2000;

    GetClientRect(window, &rect);
    MapWindowPoints(window, top, (POINT *)&rect, 2);
    present(chain, colour);
    sprintf(title, "BMA %s %06x %ld %ld %ld %ld", step, colour, rect.left, rect.top,
            rect.right - rect.left, rect.bottom - rect.top);
    SetWindowTextA(top, title);
    while (GetTickCount() < end) {
        while (PeekMessageA(&msg, NULL, 0, 0, PM_REMOVE)) DispatchMessageA(&msg);
        present(chain, colour);
        Sleep(15);
    }
}

static void set_client_size(HWND window, int width, int height)
{
    RECT rect = {0, 0, width, height};
    AdjustWindowRect(&rect, GetWindowLongA(window, GWL_STYLE), FALSE);
    SetWindowPos(window, 0, 0, 0, rect.right - rect.left, rect.bottom - rect.top,
                 SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
}

static void paint_with_gdi(HWND window)
{
    RECT rect;
    HDC dc = GetDC(window);
    GetClientRect(window, &rect);
    FillRect(dc, &rect, GetStockObject(WHITE_BRUSH));
    ReleaseDC(window, dc);
    GdiFlush();
}

int main(void)
{
    WNDCLASSA class = {0};
    IDXGIDevice *dxgi;
    IDXGIAdapter *adapter;
    IDXGISwapChain *first, *second, *third, *child_chain;
    HWND top, child;

    class.lpfnWndProc = window_proc;
    class.hInstance = GetModuleHandleA(NULL);
    class.lpszClassName = "bma-window-test";
    class.hbrBackground = GetStockObject(BLACK_BRUSH);
    RegisterClassA(&class);
    top = CreateWindowA("bma-window-test", "", WS_OVERLAPPEDWINDOW, 120, 120, 400, 300, 0, 0, class.hInstance, NULL);
    set_client_size(top, 400, 300);
    ShowWindow(top, SW_SHOWNOACTIVATE);

    CHECK(D3D11CreateDevice(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0, NULL, 0, D3D11_SDK_VERSION, &device, NULL, &context));
    CHECK(ID3D11Device_QueryInterface(device, &IID_IDXGIDevice, (void **)&dxgi));
    CHECK(IDXGIDevice_GetAdapter(dxgi, &adapter));
    CHECK(IDXGIAdapter_GetParent(adapter, &IID_IDXGIFactory, (void **)&factory));

    first = create_swapchain(top);
    show("first-frame", top, top, first, 0xff0000);

    set_client_size(top, 640, 480);
    resize_buffers(first);
    show("resize", top, top, first, 0x00ff00);

    SetWindowPos(top, 0, 260, 200, 0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
    show("move", top, top, first, 0x0000ff);

    paint_with_gdi(top);
    show("after-gdi", top, top, first, 0xff00ff);

    second = create_swapchain(top);
    show("second-swapchain", top, top, second, 0xffff00);

    /* A game may make a swap chain only to look at it. */
    third = create_swapchain(top);
    IDXGISwapChain_Release(third);
    show("third-released", top, top, second, 0x00ffff);

    IDXGISwapChain_Release(second);
    show("back-to-first", top, top, first, 0xff8000);
    IDXGISwapChain_Release(first);

    child = CreateWindowA("bma-window-test", "", WS_CHILD | WS_VISIBLE, 40, 60, 200, 160, top, 0, class.hInstance, NULL);
    child_chain = create_swapchain(child);
    show("child", top, child, child_chain, 0x8000ff);

    SetWindowPos(child, 0, 100, 40, 360, 300, SWP_NOZORDER | SWP_NOACTIVATE);
    resize_buffers(child_chain);
    show("child-resize", top, child, child_chain, 0x80ff00);

    IDXGISwapChain_Release(child_chain);
    DestroyWindow(top);
    printf("DONE\n");
    fflush(stdout);
    return 0;
}
