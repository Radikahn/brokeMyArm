/* Direct3D 9 and 9Ex: Direct3DCreate9[Ex] -> CreateDevice[Ex] -> Present,
 * PresentEx and swap chain Present. */
#define COBJMACROS
#include "hook.h"
#include <d3d9.h>

static bma_pixels pixels(D3DFORMAT f)
{
    switch (f) {
    case D3DFMT_A8R8G8B8:
    case D3DFMT_X8R8G8B8: return BMA_BGRX8;
    case D3DFMT_A8B8G8R8:
    case D3DFMT_X8B8G8R8: return BMA_RGBX8;
    case D3DFMT_R5G6B5: return BMA_RGB565;
    case D3DFMT_X1R5G5B5:
    case D3DFMT_A1R5G5B5: return BMA_XRGB1555;
    case D3DFMT_A2B10G10R10: return BMA_RGB10A2;
    case D3DFMT_A2R10G10B10: return BMA_BGR10A2;
    case D3DFMT_A16B16G16R16F: return BMA_RGBA16F;
    default: return BMA_UNKNOWN;
    }
}

static void capture(const bma_present *p, IDirect3DDevice9 *device, IDirect3DSurface9 *back)
{
    D3DSURFACE_DESC desc;
    IDirect3DSurface9 *resolved = NULL, *copy = NULL, *source = back;
    D3DLOCKED_RECT locked;
    HRESULT hr = IDirect3DSurface9_GetDesc(back, &desc);
    if (FAILED(hr)) {
        bma_capture_failed(p, "d3d9", "GetDesc", hr);
        return;
    }
    if (desc.MultiSampleType != D3DMULTISAMPLE_NONE) {
        hr = IDirect3DDevice9_CreateRenderTarget(device, desc.Width, desc.Height, desc.Format,
                                                 D3DMULTISAMPLE_NONE, 0, FALSE, &resolved, NULL);
        if (SUCCEEDED(hr))
            hr = IDirect3DDevice9_StretchRect(device, back, NULL, resolved, NULL, D3DTEXF_NONE);
        source = resolved;
    }
    if (SUCCEEDED(hr))
        hr = IDirect3DDevice9_CreateOffscreenPlainSurface(device, desc.Width, desc.Height, desc.Format,
                                                          D3DPOOL_SYSTEMMEM, &copy, NULL);
    if (SUCCEEDED(hr)) hr = IDirect3DDevice9_GetRenderTargetData(device, source, copy);
    if (SUCCEEDED(hr)) hr = IDirect3DSurface9_LockRect(copy, &locked, NULL, D3DLOCK_READONLY);
    if (SUCCEEDED(hr)) {
        bma_save_frame(p, "d3d9", locked.pBits, locked.Pitch, desc.Width, desc.Height, pixels(desc.Format));
        IDirect3DSurface9_UnlockRect(copy);
    } else {
        bma_capture_failed(p, "d3d9", "copy back buffer", hr);
    }
    if (copy) IDirect3DSurface9_Release(copy);
    if (resolved) IDirect3DSurface9_Release(resolved);
}

static void capture_device(const bma_present *p, IDirect3DDevice9 *device)
{
    IDirect3DSurface9 *back = NULL;
    HRESULT hr = IDirect3DDevice9_GetBackBuffer(device, 0, 0, D3DBACKBUFFER_TYPE_MONO, &back);
    if (FAILED(hr)) {
        bma_capture_failed(p, "d3d9", "GetBackBuffer", hr);
        return;
    }
    capture(p, device, back);
    IDirect3DSurface9_Release(back);
}

static HRESULT WINAPI hook_present(IDirect3DDevice9 *device, const RECT *src, const RECT *dst,
                                   HWND window, const RGNDATA *dirty)
{
    bma_present p;
    bma_present_begin(&p, "d3d9");
    if (p.capture) capture_device(&p, device);
    HRESULT hr = BMA_ORIGINAL(device, Present, hook_present)(device, src, dst, window, dirty);
    bma_present_end(&p);
    return hr;
}

static HRESULT WINAPI hook_present_ex(IDirect3DDevice9Ex *device, const RECT *src, const RECT *dst,
                                      HWND window, const RGNDATA *dirty, DWORD flags)
{
    bma_present p;
    bma_present_begin(&p, "d3d9");
    if (p.capture) capture_device(&p, (IDirect3DDevice9 *)device);
    HRESULT hr = BMA_ORIGINAL(device, PresentEx, hook_present_ex)(device, src, dst, window, dirty, flags);
    bma_present_end(&p);
    return hr;
}

static HRESULT WINAPI hook_swapchain_present(IDirect3DSwapChain9 *chain, const RECT *src,
                                             const RECT *dst, HWND window, const RGNDATA *dirty,
                                             DWORD flags)
{
    bma_present p;
    bma_present_begin(&p, "d3d9");
    if (p.capture) {
        IDirect3DSurface9 *back = NULL;
        IDirect3DDevice9 *device = NULL;
        HRESULT hr = IDirect3DSwapChain9_GetBackBuffer(chain, 0, D3DBACKBUFFER_TYPE_MONO, &back);
        if (SUCCEEDED(hr)) hr = IDirect3DSwapChain9_GetDevice(chain, &device);
        if (SUCCEEDED(hr)) capture(&p, device, back);
        else bma_capture_failed(&p, "d3d9", "swap chain back buffer", hr);
        if (device) IDirect3DDevice9_Release(device);
        if (back) IDirect3DSurface9_Release(back);
    }
    HRESULT hr = BMA_ORIGINAL(chain, Present, hook_swapchain_present)(chain, src, dst, window, dirty, flags);
    bma_present_end(&p);
    return hr;
}

static HRESULT WINAPI hook_additional_swapchain(IDirect3DDevice9 *device, D3DPRESENT_PARAMETERS *params,
                                                IDirect3DSwapChain9 **chain)
{
    HRESULT hr = BMA_ORIGINAL(device, CreateAdditionalSwapChain, hook_additional_swapchain)(device, params, chain);
    if (SUCCEEDED(hr)) BMA_PATCH(*chain, Present, hook_swapchain_present);
    return hr;
}

static void hook_device(IDirect3DDevice9 *device, const D3DPRESENT_PARAMETERS *params)
{
    IDirect3DSwapChain9 *chain = NULL;
    IDirect3DDevice9Ex *ex = NULL;
    BMA_PATCH(device, Present, hook_present);
    BMA_PATCH(device, CreateAdditionalSwapChain, hook_additional_swapchain);
    if (SUCCEEDED(IDirect3DDevice9_GetSwapChain(device, 0, &chain))) {
        BMA_PATCH(chain, Present, hook_swapchain_present);
        IDirect3DSwapChain9_Release(chain);
    }
    if (SUCCEEDED(IDirect3DDevice9_QueryInterface(device, &IID_IDirect3DDevice9Ex, (void **)&ex))) {
        BMA_PATCH(ex, PresentEx, hook_present_ex);
        IDirect3DDevice9Ex_Release(ex);
    }
    bma_report_swapchain("d3d9", params->BackBufferWidth, params->BackBufferHeight,
                         params->BackBufferFormat, params->Windowed);
}

static HRESULT WINAPI hook_create_device(IDirect3D9 *d3d, UINT adapter, D3DDEVTYPE type, HWND focus,
                                         DWORD flags, D3DPRESENT_PARAMETERS *params,
                                         IDirect3DDevice9 **device)
{
    HRESULT hr = BMA_ORIGINAL(d3d, CreateDevice, hook_create_device)(d3d, adapter, type, focus, flags,
                                                                     params, device);
    if (SUCCEEDED(hr)) hook_device(*device, params);
    return hr;
}

static HRESULT WINAPI hook_create_device_ex(IDirect3D9Ex *d3d, UINT adapter, D3DDEVTYPE type,
                                            HWND focus, DWORD flags, D3DPRESENT_PARAMETERS *params,
                                            D3DDISPLAYMODEEX *mode, IDirect3DDevice9Ex **device)
{
    HRESULT hr = BMA_ORIGINAL(d3d, CreateDeviceEx, hook_create_device_ex)(d3d, adapter, type, focus,
                                                                          flags, params, mode, device);
    if (SUCCEEDED(hr)) hook_device((IDirect3DDevice9 *)*device, params);
    return hr;
}

static IDirect3D9 *(WINAPI *real_create)(UINT);
static HRESULT(WINAPI *real_create_ex)(UINT, IDirect3D9Ex **);

static IDirect3D9 *WINAPI hook_create(UINT version)
{
    IDirect3D9 *d3d = real_create(version);
    if (d3d) BMA_PATCH(d3d, CreateDevice, hook_create_device);
    return d3d;
}

static HRESULT WINAPI hook_create_ex(UINT version, IDirect3D9Ex **d3d)
{
    HRESULT hr = real_create_ex(version, d3d);
    if (SUCCEEDED(hr)) {
        BMA_PATCH(*d3d, CreateDevice, hook_create_device);
        BMA_PATCH(*d3d, CreateDeviceEx, hook_create_device_ex);
    }
    return hr;
}

bma_export bma_d3d9_exports[] = {
    {L"d3d9.dll", "Direct3DCreate9", (void *)hook_create, (void **)&real_create},
    {L"d3d9.dll", "Direct3DCreate9Ex", (void *)hook_create_ex, (void **)&real_create_ex},
    {0},
};
