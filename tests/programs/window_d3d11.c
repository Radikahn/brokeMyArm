/* Windowed Direct3D 11.
 *
 *   (default)   D3D11CreateDeviceAndSwapChain, then Present
 *   --factory   D3D11CreateDevice, the adapter's factory,
 *               CreateSwapChainForHwnd with a flip model, then Present1
 *   --msaa      multisampled back buffer (default path only)
 */
#define COBJMACROS
#define INITGUID
#include "testwin.h"
#include <d3d11.h>
#include <dxgi1_2.h>

static ID3D11Device *device;
static ID3D11DeviceContext *context;
static IDXGISwapChain *chain;
static IDXGISwapChain1 *chain1;
static int msaa;

/* Paints a block of one colour by copying pixels into the texture. */
static void fill(ID3D11Texture2D *to, const RECT *r, DWORD rgb)
{
    static DWORD pixels[80 * 48];
    DWORD rgba = 0xff000000 | (rgb & 0x00ff00) | (rgb >> 16 & 0xff) | (rgb & 0xff) << 16;
    for (int i = 0; i < 80 * 48; i++) pixels[i] = rgba;
    D3D11_BOX box = {r->left, r->top, 0, r->right, r->bottom, 1};
    ID3D11DeviceContext_UpdateSubresource(context, (ID3D11Resource *)to, 0, &box, pixels, 80 * 4, 0);
}

static int frame(DWORD background)
{
    ID3D11Texture2D *back = NULL;
    ID3D11RenderTargetView *view = NULL;
    if (FAILED(IDXGISwapChain_GetBuffer(chain, 0, &IID_ID3D11Texture2D, (void **)&back))) return 0;
    ID3D11Device_CreateRenderTargetView(device, (ID3D11Resource *)back, NULL, &view);
    float colour[4] = {(background >> 16 & 0xff) / 255.0f, (background >> 8 & 0xff) / 255.0f,
                       (background & 0xff) / 255.0f, 1};
    ID3D11DeviceContext_ClearRenderTargetView(context, view, colour);
    /* Multisampled textures can't be written to directly, so clear only. */
    if (!msaa) {
        fill(back, &orange_rect, ORANGE);
        fill(back, &green_rect, GREEN);
    }
    ID3D11RenderTargetView_Release(view);
    ID3D11Texture2D_Release(back);
    if (chain1) {
        DXGI_PRESENT_PARAMETERS params = {0};
        return SUCCEEDED(IDXGISwapChain1_Present1(chain1, 1, 0, &params));
    }
    return SUCCEEDED(IDXGISwapChain_Present(chain, 1, 0));
}

int main(int argc, char **argv)
{
    HWND window = open_window(argc, argv, "BrokeMyArm test: Direct3D 11");
    msaa = option(argc, argv, "--msaa") != 0;
    D3D_FEATURE_LEVEL levels[] = {D3D_FEATURE_LEVEL_11_0, D3D_FEATURE_LEVEL_10_1,
                                  D3D_FEATURE_LEVEL_10_0};
    HRESULT hr;
    if (option(argc, argv, "--factory")) {
        hr = D3D11CreateDevice(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0, levels, 3, D3D11_SDK_VERSION,
                               &device, NULL, &context);
        if (FAILED(hr)) return printf("FAIL D3D11CreateDevice 0x%08lx\n", (unsigned long)hr), 1;
        IDXGIDevice *dxgi = NULL;
        IDXGIAdapter *adapter = NULL;
        IDXGIFactory2 *factory = NULL;
        ID3D11Device_QueryInterface(device, &IID_IDXGIDevice, (void **)&dxgi);
        IDXGIDevice_GetAdapter(dxgi, &adapter);
        hr = IDXGIAdapter_GetParent(adapter, &IID_IDXGIFactory2, (void **)&factory);
        if (FAILED(hr)) return printf("FAIL no IDXGIFactory2\n"), 1;
        DXGI_SWAP_CHAIN_DESC1 desc = {0};
        desc.Width = WIDTH;
        desc.Height = HEIGHT;
        desc.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
        desc.SampleDesc.Count = 1;
        desc.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
        desc.BufferCount = 2;
        desc.SwapEffect = DXGI_SWAP_EFFECT_FLIP_SEQUENTIAL;
        hr = IDXGIFactory2_CreateSwapChainForHwnd(factory, (IUnknown *)device, window, &desc, NULL,
                                                  NULL, &chain1);
        if (FAILED(hr)) return printf("FAIL CreateSwapChainForHwnd 0x%08lx\n", (unsigned long)hr), 1;
        chain = (IDXGISwapChain *)chain1;
    } else {
        DXGI_SWAP_CHAIN_DESC desc = {0};
        desc.BufferDesc.Width = WIDTH;
        desc.BufferDesc.Height = HEIGHT;
        desc.BufferDesc.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
        desc.SampleDesc.Count = msaa ? 4 : 1;
        desc.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
        desc.BufferCount = 1;
        desc.OutputWindow = window;
        desc.Windowed = TRUE;
        hr = D3D11CreateDeviceAndSwapChain(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0, levels, 3,
                                           D3D11_SDK_VERSION, &desc, &chain, &device, NULL, &context);
        if (FAILED(hr)) return printf("FAIL D3D11CreateDeviceAndSwapChain 0x%08lx\n", (unsigned long)hr), 1;
    }
    return frame_loop(frame);
}
