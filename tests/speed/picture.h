/* A window with Direct3D 11, for the small programs that draw. */
#ifndef BMA_PICTURE_H
#define BMA_PICTURE_H

#define COBJMACROS
#include "speed.h"
#include <d3d11.h>
#include <d3dcompiler.h>

#define WIDTH 1280
#define HEIGHT 720

static ID3D11Device *device;
static ID3D11DeviceContext *context;
static IDXGISwapChain *chain;
static ID3D11Texture2D *back, *copy;
static ID3D11RenderTargetView *target;

static inline void must(HRESULT hr, const char *what)
{
    SetLastError(hr);
    check(SUCCEEDED(hr), what);
}

static inline void events(void)
{
    MSG m;
    while (PeekMessageW(&m, NULL, 0, 0, PM_REMOVE)) DispatchMessageW(&m);
}

static inline void open_window(void)
{
    WNDCLASSW c = {.lpfnWndProc = DefWindowProcW, .lpszClassName = L"speed", .hInstance = GetModuleHandleW(NULL)};
    RegisterClassW(&c);
    RECT r = {0, 0, WIDTH, HEIGHT};
    AdjustWindowRect(&r, WS_OVERLAPPED | WS_CAPTION, FALSE);
    HWND w = CreateWindowW(L"speed", L"TEST-do-not-play", WS_OVERLAPPED | WS_CAPTION | WS_VISIBLE, 40, 40,
                           r.right - r.left, r.bottom - r.top, NULL, NULL, c.hInstance, NULL);
    check(w != NULL, "CreateWindow");
    events();
    DXGI_SWAP_CHAIN_DESC d = {
        .BufferDesc = {WIDTH, HEIGHT, {0, 0}, DXGI_FORMAT_R8G8B8A8_UNORM}, .SampleDesc = {1, 0},
        .BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT, .BufferCount = 2, .OutputWindow = w, .Windowed = TRUE};
    must(D3D11CreateDeviceAndSwapChain(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0, NULL, 0, D3D11_SDK_VERSION, &d, &chain,
                                       &device, NULL, &context), "D3D11CreateDeviceAndSwapChain");
    must(IDXGISwapChain_GetBuffer(chain, 0, &IID_ID3D11Texture2D, (void **)&back), "GetBuffer");
    must(ID3D11Device_CreateRenderTargetView(device, (ID3D11Resource *)back, NULL, &target), "CreateRenderTargetView");
    D3D11_TEXTURE2D_DESC t;
    ID3D11Texture2D_GetDesc(back, &t);
    t.Usage = D3D11_USAGE_STAGING, t.BindFlags = t.MiscFlags = 0, t.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    must(ID3D11Device_CreateTexture2D(device, &t, NULL, &copy), "CreateTexture2D");
    D3D11_VIEWPORT v = {0, 0, WIDTH, HEIGHT, 0, 1};
    ID3D11DeviceContext_RSSetViewports(context, 1, &v);
    ID3D11DeviceContext_OMSetRenderTargets(context, 1, &target, NULL);
    /* Triangles count whichever way they face. */
    D3D11_RASTERIZER_DESC r_desc = {.FillMode = D3D11_FILL_SOLID, .CullMode = D3D11_CULL_NONE, .DepthClipEnable = TRUE};
    ID3D11RasterizerState *both_sides;
    must(ID3D11Device_CreateRasterizerState(device, &r_desc, &both_sides), "CreateRasterizerState");
    ID3D11DeviceContext_RSSetState(context, both_sides);
    ID3D11DeviceContext_IASetPrimitiveTopology(context, D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
}

static inline ID3DBlob *compile(const char *source, const char *entry, const char *model)
{
    ID3DBlob *code = NULL, *errors = NULL;
    HRESULT hr = D3DCompile(source, strlen(source), NULL, NULL, NULL, entry, model, 0, 0, &code, &errors);
    if (errors) printf("%s\n", (char *)ID3D10Blob_GetBufferPointer(errors));
    must(hr, "D3DCompile");
    return code;
}

/* Waits until the graphics chip is done and returns what it drew. */
static inline D3D11_MAPPED_SUBRESOURCE read_back(void)
{
    D3D11_MAPPED_SUBRESOURCE m;
    ID3D11DeviceContext_CopyResource(context, (ID3D11Resource *)copy, (ID3D11Resource *)back);
    must(ID3D11DeviceContext_Map(context, (ID3D11Resource *)copy, 0, D3D11_MAP_READ, 0, &m), "reading the picture");
    return m;
}
static inline unsigned pixel(const D3D11_MAPPED_SUBRESOURCE *m, int x, int y)
{
    return *(unsigned *)((char *)m->pData + y * m->RowPitch + x * 4) & 0xffffff;
}
static inline void done_reading(void) { ID3D11DeviceContext_Unmap(context, (ID3D11Resource *)copy, 0); }

static int by_size(const void *a, const void *b)
{
    double x = *(const double *)a, y = *(const double *)b;
    return x < y ? -1 : x > y;
}

/* The average, the slowest 1% and the longest of these times. */
static inline void results(const char *name, double *seconds, int count, const char *unit, double scale)
{
    char text[64];
    double sum = 0, slowest = 0;
    int few = count / 100 ? count / 100 : 1;
    qsort(seconds, count, sizeof *seconds, by_size);
    for (int i = 0; i < count; i++) sum += seconds[i];
    for (int i = count - few; i < count; i++) slowest += seconds[i];
    result(name, sum / count * scale, unit);
    snprintf(text, sizeof text, "%s-slowest-percent", name);
    result(text, slowest / few * scale, unit);
    snprintf(text, sizeof text, "%s-longest", name);
    result(text, seconds[count - 1] * scale, unit);
}

#endif
