/* Windowed Direct3D 10 with a BGRA back buffer. */
#define COBJMACROS
#define INITGUID
#include "testwin.h"
#include <d3d10.h>

static ID3D10Device *device;
static IDXGISwapChain *chain;

static void fill(ID3D10Texture2D *to, const RECT *r, DWORD rgb)
{
    static DWORD pixels[80 * 48];
    for (int i = 0; i < 80 * 48; i++) pixels[i] = 0xff000000 | rgb;
    D3D10_BOX box = {r->left, r->top, 0, r->right, r->bottom, 1};
    ID3D10Device_UpdateSubresource(device, (ID3D10Resource *)to, 0, &box, pixels, 80 * 4, 0);
}

static int frame(DWORD background)
{
    ID3D10Texture2D *back = NULL;
    ID3D10RenderTargetView *view = NULL;
    if (FAILED(IDXGISwapChain_GetBuffer(chain, 0, &IID_ID3D10Texture2D, (void **)&back))) return 0;
    ID3D10Device_CreateRenderTargetView(device, (ID3D10Resource *)back, NULL, &view);
    float colour[4] = {(background >> 16 & 0xff) / 255.0f, (background >> 8 & 0xff) / 255.0f,
                       (background & 0xff) / 255.0f, 1};
    ID3D10Device_ClearRenderTargetView(device, view, colour);
    fill(back, &orange_rect, ORANGE);
    fill(back, &green_rect, GREEN);
    ID3D10RenderTargetView_Release(view);
    ID3D10Texture2D_Release(back);
    return SUCCEEDED(IDXGISwapChain_Present(chain, 1, 0));
}

int main(int argc, char **argv)
{
    HWND window = open_window(argc, argv, "BrokeMyArm test: Direct3D 10");
    DXGI_SWAP_CHAIN_DESC desc = {0};
    desc.BufferDesc.Width = WIDTH;
    desc.BufferDesc.Height = HEIGHT;
    desc.BufferDesc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
    desc.SampleDesc.Count = 1;
    desc.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
    desc.BufferCount = 1;
    desc.OutputWindow = window;
    desc.Windowed = TRUE;
    HRESULT hr = D3D10CreateDeviceAndSwapChain(NULL, D3D10_DRIVER_TYPE_HARDWARE, NULL, 0,
                                               D3D10_SDK_VERSION, &desc, &chain, &device);
    if (FAILED(hr)) return printf("FAIL D3D10CreateDeviceAndSwapChain 0x%08lx\n", (unsigned long)hr), 1;
    return frame_loop(frame);
}
