/* Can Direct3D 11 present to a window? The other probes render off screen, so
 * this is the one that needs the graphics method to reach the Mac's window
 * system. Opens a small window for a moment.
 *
 * It checks that a swap chain can be made, that frames can be presented and
 * that the back buffer holds what was drawn. It can't check that the window on
 * screen actually shows it. */
#define COBJMACROS
#define INITGUID
#include <windows.h>
#include <d3d11.h>
#include <stdio.h>

#define CHECK(what, hr)                                                        \
    do {                                                                       \
        HRESULT _hr = (hr);                                                    \
        if (FAILED(_hr)) {                                                     \
            printf("FAIL %s hr=0x%08lx\n", what, (unsigned long)_hr);          \
            fflush(stdout);                                                    \
            return 1;                                                          \
        }                                                                      \
    } while (0)

int main(void)
{
    /* "Default" on the Mac's own screen, or the name of a Wine desktop. */
    char desktop[64] = "";
    GetUserObjectInformationA(GetThreadDesktop(GetCurrentThreadId()), UOI_NAME, desktop, sizeof desktop, NULL);
    printf("desktop=%s\n", desktop);

    WNDCLASSA wc = {0};
    wc.lpfnWndProc = DefWindowProcA;
    wc.hInstance = GetModuleHandleA(NULL);
    wc.lpszClassName = "probe11w";
    RegisterClassA(&wc);
    HWND window = CreateWindowA("probe11w", "probe11w", WS_OVERLAPPEDWINDOW, 0, 0, 256, 256, NULL,
                                NULL, wc.hInstance, NULL);
    ShowWindow(window, SW_SHOWNOACTIVATE);
    printf("pointer_bits=%d\n", (int)sizeof(void *) * 8);
    fflush(stdout);

    DXGI_SWAP_CHAIN_DESC sd = {0};
    sd.BufferDesc.Width = sd.BufferDesc.Height = 64;
    sd.BufferDesc.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    sd.SampleDesc.Count = 1;
    sd.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
    sd.BufferCount = 1;
    sd.OutputWindow = window;
    sd.Windowed = TRUE;

    ID3D11Device *device = NULL;
    ID3D11DeviceContext *context = NULL;
    IDXGISwapChain *chain = NULL;
    CHECK("D3D11CreateDeviceAndSwapChain",
          D3D11CreateDeviceAndSwapChain(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0, NULL, 0,
                                        D3D11_SDK_VERSION, &sd, &chain, &device, NULL, &context));

    ID3D11Texture2D *back = NULL, *staging = NULL;
    ID3D11RenderTargetView *view = NULL;
    CHECK("GetBuffer", IDXGISwapChain_GetBuffer(chain, 0, &IID_ID3D11Texture2D, (void **)&back));
    CHECK("CreateRenderTargetView",
          ID3D11Device_CreateRenderTargetView(device, (ID3D11Resource *)back, NULL, &view));
    D3D11_TEXTURE2D_DESC td;
    ID3D11Texture2D_GetDesc(back, &td);
    td.Usage = D3D11_USAGE_STAGING;
    td.BindFlags = td.MiscFlags = 0;
    td.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    CHECK("CreateTexture2D", ID3D11Device_CreateTexture2D(device, &td, NULL, &staging));

    float colour[4] = {1.0f, 0.5f, 0.0f, 1.0f};
    for (int frame = 0; frame < 30; frame++) {
        MSG msg;
        while (PeekMessageA(&msg, NULL, 0, 0, PM_REMOVE)) DispatchMessageA(&msg);
        ID3D11DeviceContext_ClearRenderTargetView(context, view, colour);
        if (frame == 29)
            ID3D11DeviceContext_CopyResource(context, (ID3D11Resource *)staging, (ID3D11Resource *)back);
        CHECK("Present", IDXGISwapChain_Present(chain, 1, 0));
    }

    D3D11_MAPPED_SUBRESOURCE map;
    CHECK("Map", ID3D11DeviceContext_Map(context, (ID3D11Resource *)staging, 0, D3D11_MAP_READ, 0, &map));
    unsigned char *p = (unsigned char *)map.pData + 32 * map.RowPitch + 4 * 32;
    int ok = p[0] == 255 && abs(p[1] - 128) <= 1 && p[2] == 0;
    printf("presented=30 pixel=%d,%d,%d\n%s\n", p[0], p[1], p[2],
           ok ? "PASS presented to a window" : "FAIL wrong pixels");
    fflush(stdout);
    ID3D11DeviceContext_Unmap(context, (ID3D11Resource *)staging, 0);
    return ok ? 0 : 2;
}
