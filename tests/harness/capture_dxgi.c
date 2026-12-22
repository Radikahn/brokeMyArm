/* Direct3D 10 and 11 present through DXGI. A swap chain can come from a DXGI
 * factory or from D3D1x...CreateDeviceAndSwapChain, so hook both. */
#define COBJMACROS
#include "hook.h"
#include <d3d11.h>
#include <d3d10_1.h>
#include <dxgi1_2.h>

static bma_pixels pixels(DXGI_FORMAT f)
{
    switch (f) {
    case DXGI_FORMAT_R8G8B8A8_UNORM:
    case DXGI_FORMAT_R8G8B8A8_UNORM_SRGB: return BMA_RGBX8;
    case DXGI_FORMAT_B8G8R8A8_UNORM:
    case DXGI_FORMAT_B8G8R8A8_UNORM_SRGB:
    case DXGI_FORMAT_B8G8R8X8_UNORM:
    case DXGI_FORMAT_B8G8R8X8_UNORM_SRGB: return BMA_BGRX8;
    case DXGI_FORMAT_R10G10B10A2_UNORM: return BMA_RGB10A2;
    case DXGI_FORMAT_R16G16B16A16_FLOAT: return BMA_RGBA16F;
    case DXGI_FORMAT_B5G6R5_UNORM: return BMA_RGB565;
    default: return BMA_UNKNOWN;
    }
}

static void capture11(const bma_present *p, IDXGISwapChain *chain, ID3D11Device *device, const char *api)
{
    ID3D11Texture2D *back = NULL, *resolved = NULL, *staging = NULL;
    ID3D11DeviceContext *context = NULL;
    D3D11_TEXTURE2D_DESC desc;
    D3D11_MAPPED_SUBRESOURCE map;
    HRESULT hr = IDXGISwapChain_GetBuffer(chain, 0, &IID_ID3D11Texture2D, (void **)&back);
    if (FAILED(hr)) {
        bma_capture_failed(p, api, "GetBuffer", hr);
        return;
    }
    ID3D11Device_GetImmediateContext(device, &context);
    ID3D11Texture2D_GetDesc(back, &desc);
    ID3D11Resource *source = (ID3D11Resource *)back;
    desc.MipLevels = desc.ArraySize = 1;
    desc.BindFlags = desc.MiscFlags = desc.CPUAccessFlags = 0;
    if (desc.SampleDesc.Count > 1) {
        desc.SampleDesc.Count = 1;
        desc.SampleDesc.Quality = 0;
        desc.Usage = D3D11_USAGE_DEFAULT;
        hr = ID3D11Device_CreateTexture2D(device, &desc, NULL, &resolved);
        if (SUCCEEDED(hr)) {
            ID3D11DeviceContext_ResolveSubresource(context, (ID3D11Resource *)resolved, 0, source, 0, desc.Format);
            source = (ID3D11Resource *)resolved;
        }
    }
    desc.Usage = D3D11_USAGE_STAGING;
    desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    if (SUCCEEDED(hr)) hr = ID3D11Device_CreateTexture2D(device, &desc, NULL, &staging);
    if (SUCCEEDED(hr)) {
        ID3D11DeviceContext_CopySubresourceRegion(context, (ID3D11Resource *)staging, 0, 0, 0, 0, source, 0, NULL);
        hr = ID3D11DeviceContext_Map(context, (ID3D11Resource *)staging, 0, D3D11_MAP_READ, 0, &map);
    }
    if (SUCCEEDED(hr)) {
        bma_save_frame(p, api, map.pData, map.RowPitch, desc.Width, desc.Height, pixels(desc.Format));
        ID3D11DeviceContext_Unmap(context, (ID3D11Resource *)staging, 0);
    } else {
        bma_capture_failed(p, api, "copy back buffer", hr);
    }
    if (staging) ID3D11Texture2D_Release(staging);
    if (resolved) ID3D11Texture2D_Release(resolved);
    if (context) ID3D11DeviceContext_Release(context);
    ID3D11Texture2D_Release(back);
}

static void capture10(const bma_present *p, IDXGISwapChain *chain, ID3D10Device *device)
{
    ID3D10Texture2D *back = NULL, *resolved = NULL, *staging = NULL;
    D3D10_TEXTURE2D_DESC desc;
    D3D10_MAPPED_TEXTURE2D map;
    HRESULT hr = IDXGISwapChain_GetBuffer(chain, 0, &IID_ID3D10Texture2D, (void **)&back);
    if (FAILED(hr)) {
        bma_capture_failed(p, "d3d10", "GetBuffer", hr);
        return;
    }
    ID3D10Texture2D_GetDesc(back, &desc);
    ID3D10Resource *source = (ID3D10Resource *)back;
    desc.MipLevels = desc.ArraySize = 1;
    desc.BindFlags = desc.MiscFlags = desc.CPUAccessFlags = 0;
    if (desc.SampleDesc.Count > 1) {
        desc.SampleDesc.Count = 1;
        desc.SampleDesc.Quality = 0;
        desc.Usage = D3D10_USAGE_DEFAULT;
        hr = ID3D10Device_CreateTexture2D(device, &desc, NULL, &resolved);
        if (SUCCEEDED(hr)) {
            ID3D10Device_ResolveSubresource(device, (ID3D10Resource *)resolved, 0, source, 0, desc.Format);
            source = (ID3D10Resource *)resolved;
        }
    }
    desc.Usage = D3D10_USAGE_STAGING;
    desc.CPUAccessFlags = D3D10_CPU_ACCESS_READ;
    if (SUCCEEDED(hr)) hr = ID3D10Device_CreateTexture2D(device, &desc, NULL, &staging);
    if (SUCCEEDED(hr)) {
        ID3D10Device_CopySubresourceRegion(device, (ID3D10Resource *)staging, 0, 0, 0, 0, source, 0, NULL);
        hr = ID3D10Texture2D_Map(staging, 0, D3D10_MAP_READ, 0, &map);
    }
    if (SUCCEEDED(hr)) {
        bma_save_frame(p, "d3d10", map.pData, map.RowPitch, desc.Width, desc.Height, pixels(desc.Format));
        ID3D10Texture2D_Unmap(staging, 0);
    } else {
        bma_capture_failed(p, "d3d10", "copy back buffer", hr);
    }
    if (staging) ID3D10Texture2D_Release(staging);
    if (resolved) ID3D10Texture2D_Release(resolved);
    ID3D10Texture2D_Release(back);
}

/* DXMT runs Direct3D 10 on its Direct3D 11 device, which no longer answers to
 * Direct3D 10. So remember which devices were made as Direct3D 10 ones. */
static void *d3d10_devices[8];
static unsigned nd3d10;

static void remember_d3d10(void *device)
{
    IUnknown *identity = NULL;
    if (device && SUCCEEDED(IUnknown_QueryInterface((IUnknown *)device, &IID_IUnknown, (void **)&identity))) {
        d3d10_devices[nd3d10++ % 8] = identity;
        IUnknown_Release(identity);
    }
}

static int made_as_d3d10(IDXGISwapChain *chain)
{
    IUnknown *device = NULL;
    int found = 0;
    if (FAILED(IDXGISwapChain_GetDevice(chain, &IID_IUnknown, (void **)&device))) return 0;
    for (int i = 0; i < 8; i++)
        if (d3d10_devices[i] == device) found = 1;
    IUnknown_Release(device);
    return found;
}

/* The API the program presents with, for reports. */
static const char *api_of(IDXGISwapChain *chain)
{
    IUnknown *device = NULL;
    if (made_as_d3d10(chain)) return "d3d10";
    /* A D3D10 device in Wine also answers to D3D11, but not the reverse. */
    if (SUCCEEDED(IDXGISwapChain_GetDevice(chain, &IID_ID3D10Device, (void **)&device))) {
        IUnknown_Release(device);
        return "d3d10";
    }
    if (SUCCEEDED(IDXGISwapChain_GetDevice(chain, &IID_ID3D11Device, (void **)&device))) {
        IUnknown_Release(device);
        return "d3d11";
    }
    return "dxgi"; /* Direct3D 12, which we can't capture */
}

static void capture(const bma_present *p, IDXGISwapChain *chain)
{
    ID3D11Device *d11 = NULL;
    ID3D10Device *d10 = NULL;
    if (SUCCEEDED(IDXGISwapChain_GetDevice(chain, &IID_ID3D11Device, (void **)&d11))) {
        capture11(p, chain, d11, api_of(chain));
        ID3D11Device_Release(d11);
    } else if (SUCCEEDED(IDXGISwapChain_GetDevice(chain, &IID_ID3D10Device, (void **)&d10))) {
        capture10(p, chain, d10);
        ID3D10Device_Release(d10);
    } else {
        bma_capture_failed(p, "dxgi", "no Direct3D 10 or 11 device", E_NOINTERFACE);
    }
}

static HRESULT WINAPI hook_present(IDXGISwapChain *chain, UINT interval, UINT flags)
{
    if (flags & DXGI_PRESENT_TEST)
        return BMA_ORIGINAL(chain, Present, hook_present)(chain, interval, flags);
    bma_present p;
    bma_present_begin(&p, api_of(chain));
    if (p.capture) capture(&p, chain);
    HRESULT hr = BMA_ORIGINAL(chain, Present, hook_present)(chain, interval, flags);
    bma_present_end(&p);
    return hr;
}

static HRESULT WINAPI hook_present1(IDXGISwapChain1 *chain, UINT interval, UINT flags,
                                    const DXGI_PRESENT_PARAMETERS *params)
{
    if (flags & DXGI_PRESENT_TEST)
        return BMA_ORIGINAL(chain, Present1, hook_present1)(chain, interval, flags, params);
    bma_present p;
    bma_present_begin(&p, api_of((IDXGISwapChain *)chain));
    if (p.capture) capture(&p, (IDXGISwapChain *)chain);
    HRESULT hr = BMA_ORIGINAL(chain, Present1, hook_present1)(chain, interval, flags, params);
    bma_present_end(&p);
    return hr;
}

static void hook_swapchain(IDXGISwapChain *chain)
{
    IDXGISwapChain1 *chain1 = NULL;
    DXGI_SWAP_CHAIN_DESC desc;
    BMA_PATCH(chain, Present, hook_present);
    if (SUCCEEDED(IDXGISwapChain_QueryInterface(chain, &IID_IDXGISwapChain1, (void **)&chain1))) {
        BMA_PATCH(chain1, Present1, hook_present1);
        IDXGISwapChain1_Release(chain1);
    }
    if (SUCCEEDED(IDXGISwapChain_GetDesc(chain, &desc)))
        bma_report_swapchain(api_of(chain), desc.BufferDesc.Width, desc.BufferDesc.Height,
                             desc.BufferDesc.Format, desc.Windowed);
}

static HRESULT WINAPI hook_create_swapchain(IDXGIFactory *factory, IUnknown *device,
                                            DXGI_SWAP_CHAIN_DESC *desc, IDXGISwapChain **chain)
{
    HRESULT hr = BMA_ORIGINAL(factory, CreateSwapChain, hook_create_swapchain)(factory, device, desc, chain);
    if (SUCCEEDED(hr) && chain && *chain) hook_swapchain(*chain);
    return hr;
}

static HRESULT WINAPI hook_for_hwnd(IDXGIFactory2 *factory, IUnknown *device, HWND window,
                                    const DXGI_SWAP_CHAIN_DESC1 *desc,
                                    const DXGI_SWAP_CHAIN_FULLSCREEN_DESC *fullscreen,
                                    IDXGIOutput *output, IDXGISwapChain1 **chain)
{
    HRESULT hr = BMA_ORIGINAL(factory, CreateSwapChainForHwnd, hook_for_hwnd)(factory, device, window,
                                                                              desc, fullscreen, output, chain);
    if (SUCCEEDED(hr) && chain && *chain) hook_swapchain((IDXGISwapChain *)*chain);
    return hr;
}

static HRESULT WINAPI hook_for_composition(IDXGIFactory2 *factory, IUnknown *device,
                                           const DXGI_SWAP_CHAIN_DESC1 *desc, IDXGIOutput *output,
                                           IDXGISwapChain1 **chain)
{
    HRESULT hr = BMA_ORIGINAL(factory, CreateSwapChainForComposition, hook_for_composition)(factory, device,
                                                                                            desc, output, chain);
    if (SUCCEEDED(hr) && chain && *chain) hook_swapchain((IDXGISwapChain *)*chain);
    return hr;
}

static void hook_factory(IUnknown *any)
{
    IDXGIFactory *factory = NULL;
    IDXGIFactory2 *factory2 = NULL;
    if (SUCCEEDED(IUnknown_QueryInterface(any, &IID_IDXGIFactory, (void **)&factory))) {
        BMA_PATCH(factory, CreateSwapChain, hook_create_swapchain);
        IDXGIFactory_Release(factory);
    }
    if (SUCCEEDED(IUnknown_QueryInterface(any, &IID_IDXGIFactory2, (void **)&factory2))) {
        BMA_PATCH(factory2, CreateSwapChain, hook_create_swapchain);
        BMA_PATCH(factory2, CreateSwapChainForHwnd, hook_for_hwnd);
        BMA_PATCH(factory2, CreateSwapChainForComposition, hook_for_composition);
        IDXGIFactory2_Release(factory2);
    }
}

/* A program that makes a device first gets the factory from its adapter. */
static void hook_device(void *any)
{
    IDXGIDevice *device = NULL;
    IDXGIAdapter *adapter = NULL;
    IUnknown *factory = NULL;
    if (!any || FAILED(IUnknown_QueryInterface((IUnknown *)any, &IID_IDXGIDevice, (void **)&device))) return;
    if (SUCCEEDED(IDXGIDevice_GetAdapter(device, &adapter))) {
        if (SUCCEEDED(IDXGIAdapter_GetParent(adapter, &IID_IDXGIFactory, (void **)&factory))) {
            hook_factory(factory);
            IUnknown_Release(factory);
        }
        IDXGIAdapter_Release(adapter);
    }
    IDXGIDevice_Release(device);
}

#define FACTORY_HOOK(name, real)                                               \
    static HRESULT(WINAPI *real)(REFIID, void **);                             \
    static HRESULT WINAPI name(REFIID id, void **out)                          \
    {                                                                          \
        HRESULT hr = real(id, out);                                            \
        if (SUCCEEDED(hr) && out && *out) hook_factory((IUnknown *)*out);      \
        return hr;                                                             \
    }
FACTORY_HOOK(hook_factory0, real_factory0)
FACTORY_HOOK(hook_factory1, real_factory1)

static HRESULT(WINAPI *real_factory2)(UINT, REFIID, void **);
static HRESULT WINAPI hook_factory2(UINT flags, REFIID id, void **out)
{
    HRESULT hr = real_factory2(flags, id, out);
    if (SUCCEEDED(hr) && out && *out) hook_factory((IUnknown *)*out);
    return hr;
}

/* After any of the device functions: hook what they returned. */
static void created(HRESULT hr, IDXGISwapChain **chain, void *device, int d3d10)
{
    if (FAILED(hr)) return;
    if (d3d10) remember_d3d10(device);
    if (device) hook_device(device);
    if (chain && *chain) hook_swapchain(*chain);
}

static PFN_D3D11_CREATE_DEVICE real_d3d11;
static HRESULT WINAPI hook_d3d11(IDXGIAdapter *adapter, D3D_DRIVER_TYPE type, HMODULE software,
                                 UINT flags, const D3D_FEATURE_LEVEL *levels, UINT nlevels, UINT sdk,
                                 ID3D11Device **device, D3D_FEATURE_LEVEL *level,
                                 ID3D11DeviceContext **context)
{
    HRESULT hr = real_d3d11(adapter, type, software, flags, levels, nlevels, sdk, device, level, context);
    created(hr, NULL, device ? *device : NULL, 0);
    return hr;
}

static PFN_D3D11_CREATE_DEVICE_AND_SWAP_CHAIN real_d3d11_chain;
static HRESULT WINAPI hook_d3d11_chain(IDXGIAdapter *adapter, D3D_DRIVER_TYPE type, HMODULE software,
                                       UINT flags, const D3D_FEATURE_LEVEL *levels, UINT nlevels,
                                       UINT sdk, const DXGI_SWAP_CHAIN_DESC *desc,
                                       IDXGISwapChain **chain, ID3D11Device **device,
                                       D3D_FEATURE_LEVEL *level, ID3D11DeviceContext **context)
{
    HRESULT hr = real_d3d11_chain(adapter, type, software, flags, levels, nlevels, sdk, desc, chain,
                                  device, level, context);
    created(hr, chain, device ? *device : NULL, 0);
    return hr;
}

static HRESULT(WINAPI *real_d3d10)(IDXGIAdapter *, D3D10_DRIVER_TYPE, HMODULE, UINT, UINT, ID3D10Device **);
static HRESULT WINAPI hook_d3d10(IDXGIAdapter *adapter, D3D10_DRIVER_TYPE type, HMODULE software,
                                 UINT flags, UINT sdk, ID3D10Device **device)
{
    HRESULT hr = real_d3d10(adapter, type, software, flags, sdk, device);
    created(hr, NULL, device ? *device : NULL, 1);
    return hr;
}

static HRESULT(WINAPI *real_d3d10_chain)(IDXGIAdapter *, D3D10_DRIVER_TYPE, HMODULE, UINT, UINT,
                                         DXGI_SWAP_CHAIN_DESC *, IDXGISwapChain **, ID3D10Device **);
static HRESULT WINAPI hook_d3d10_chain(IDXGIAdapter *adapter, D3D10_DRIVER_TYPE type, HMODULE software,
                                       UINT flags, UINT sdk, DXGI_SWAP_CHAIN_DESC *desc,
                                       IDXGISwapChain **chain, ID3D10Device **device)
{
    HRESULT hr = real_d3d10_chain(adapter, type, software, flags, sdk, desc, chain, device);
    created(hr, chain, device ? *device : NULL, 1);
    return hr;
}

static HRESULT(WINAPI *real_d3d10_1)(IDXGIAdapter *, D3D10_DRIVER_TYPE, HMODULE, UINT,
                                     D3D10_FEATURE_LEVEL1, UINT, ID3D10Device1 **);
static HRESULT WINAPI hook_d3d10_1(IDXGIAdapter *adapter, D3D10_DRIVER_TYPE type, HMODULE software,
                                   UINT flags, D3D10_FEATURE_LEVEL1 level, UINT sdk, ID3D10Device1 **device)
{
    HRESULT hr = real_d3d10_1(adapter, type, software, flags, level, sdk, device);
    created(hr, NULL, device ? *device : NULL, 1);
    return hr;
}

static HRESULT(WINAPI *real_d3d10_1_chain)(IDXGIAdapter *, D3D10_DRIVER_TYPE, HMODULE, UINT,
                                           D3D10_FEATURE_LEVEL1, UINT, DXGI_SWAP_CHAIN_DESC *,
                                           IDXGISwapChain **, ID3D10Device1 **);
static HRESULT WINAPI hook_d3d10_1_chain(IDXGIAdapter *adapter, D3D10_DRIVER_TYPE type, HMODULE software,
                                         UINT flags, D3D10_FEATURE_LEVEL1 level, UINT sdk,
                                         DXGI_SWAP_CHAIN_DESC *desc, IDXGISwapChain **chain,
                                         ID3D10Device1 **device)
{
    HRESULT hr = real_d3d10_1_chain(adapter, type, software, flags, level, sdk, desc, chain, device);
    created(hr, chain, device ? *device : NULL, 1);
    return hr;
}

#define EXPORT(dll, name, hook, real) {dll, name, (void *)hook, (void **)&real}
bma_export bma_dxgi_exports[] = {
    EXPORT(L"dxgi.dll", "CreateDXGIFactory", hook_factory0, real_factory0),
    EXPORT(L"dxgi.dll", "CreateDXGIFactory1", hook_factory1, real_factory1),
    EXPORT(L"dxgi.dll", "CreateDXGIFactory2", hook_factory2, real_factory2),
    EXPORT(L"d3d11.dll", "D3D11CreateDevice", hook_d3d11, real_d3d11),
    EXPORT(L"d3d11.dll", "D3D11CreateDeviceAndSwapChain", hook_d3d11_chain, real_d3d11_chain),
    EXPORT(L"d3d10.dll", "D3D10CreateDevice", hook_d3d10, real_d3d10),
    EXPORT(L"d3d10.dll", "D3D10CreateDeviceAndSwapChain", hook_d3d10_chain, real_d3d10_chain),
    EXPORT(L"d3d10_1.dll", "D3D10CreateDevice1", hook_d3d10_1, real_d3d10_1),
    EXPORT(L"d3d10_1.dll", "D3D10CreateDeviceAndSwapChain1", hook_d3d10_1_chain, real_d3d10_1_chain),
    {0},
};
