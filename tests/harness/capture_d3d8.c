/* Direct3D 8: Direct3DCreate8 -> CreateDevice -> Present. */
#define COBJMACROS
#include "hook.h"
#include <d3d8.h>

static bma_pixels pixels(D3DFORMAT f)
{
    switch (f) {
    case D3DFMT_A8R8G8B8:
    case D3DFMT_X8R8G8B8: return BMA_BGRX8;
    case D3DFMT_R5G6B5: return BMA_RGB565;
    case D3DFMT_X1R5G5B5:
    case D3DFMT_A1R5G5B5: return BMA_XRGB1555;
    default: return BMA_UNKNOWN;
    }
}

static void capture(const bma_present *p, IDirect3DDevice8 *device, IDirect3DSurface8 *back)
{
    D3DSURFACE_DESC desc;
    IDirect3DSurface8 *copy = NULL;
    D3DLOCKED_RECT locked;
    HRESULT hr = IDirect3DSurface8_GetDesc(back, &desc);
    if (FAILED(hr)) {
        bma_capture_failed(p, "d3d8", "GetDesc", hr);
        return;
    }
    hr = IDirect3DDevice8_CreateImageSurface(device, desc.Width, desc.Height, desc.Format, &copy);
    if (SUCCEEDED(hr)) hr = IDirect3DDevice8_CopyRects(device, back, NULL, 0, copy, NULL);
    if (SUCCEEDED(hr)) hr = IDirect3DSurface8_LockRect(copy, &locked, NULL, D3DLOCK_READONLY);
    if (SUCCEEDED(hr)) {
        bma_save_frame(p, "d3d8", locked.pBits, locked.Pitch, desc.Width, desc.Height, pixels(desc.Format));
        IDirect3DSurface8_UnlockRect(copy);
    } else {
        bma_capture_failed(p, "d3d8", "copy back buffer", hr);
    }
    if (copy) IDirect3DSurface8_Release(copy);
}

static HRESULT WINAPI hook_present(IDirect3DDevice8 *device, const RECT *src, const RECT *dst,
                                   HWND window, const RGNDATA *dirty)
{
    bma_present p;
    bma_present_begin(&p, "d3d8");
    if (p.capture) {
        IDirect3DSurface8 *back = NULL;
        HRESULT hr = IDirect3DDevice8_GetBackBuffer(device, 0, D3DBACKBUFFER_TYPE_MONO, &back);
        if (SUCCEEDED(hr)) {
            capture(&p, device, back);
            IDirect3DSurface8_Release(back);
        } else {
            bma_capture_failed(&p, "d3d8", "GetBackBuffer", hr);
        }
    }
    HRESULT hr = BMA_ORIGINAL(device, Present, hook_present)(device, src, dst, window, dirty);
    bma_present_end(&p);
    return hr;
}

static HRESULT WINAPI hook_swapchain_present(IDirect3DSwapChain8 *chain, const RECT *src,
                                             const RECT *dst, HWND window, const RGNDATA *dirty)
{
    bma_present p;
    bma_present_begin(&p, "d3d8");
    if (p.capture) {
        IDirect3DSurface8 *back = NULL;
        IDirect3DDevice8 *device = NULL;
        HRESULT hr = IDirect3DSwapChain8_GetBackBuffer(chain, 0, D3DBACKBUFFER_TYPE_MONO, &back);
        if (SUCCEEDED(hr)) hr = IDirect3DSurface8_GetDevice(back, &device);
        if (SUCCEEDED(hr)) capture(&p, device, back);
        else bma_capture_failed(&p, "d3d8", "swap chain back buffer", hr);
        if (device) IDirect3DDevice8_Release(device);
        if (back) IDirect3DSurface8_Release(back);
    }
    HRESULT hr = BMA_ORIGINAL(chain, Present, hook_swapchain_present)(chain, src, dst, window, dirty);
    bma_present_end(&p);
    return hr;
}

static HRESULT WINAPI hook_additional_swapchain(IDirect3DDevice8 *device, D3DPRESENT_PARAMETERS *params,
                                                IDirect3DSwapChain8 **chain)
{
    HRESULT hr = BMA_ORIGINAL(device, CreateAdditionalSwapChain, hook_additional_swapchain)(device, params, chain);
    if (SUCCEEDED(hr)) BMA_PATCH(*chain, Present, hook_swapchain_present);
    return hr;
}

static HRESULT WINAPI hook_create_device(IDirect3D8 *d3d, UINT adapter, D3DDEVTYPE type, HWND focus,
                                         DWORD flags, D3DPRESENT_PARAMETERS *params,
                                         IDirect3DDevice8 **device)
{
    HRESULT hr = BMA_ORIGINAL(d3d, CreateDevice, hook_create_device)(d3d, adapter, type, focus, flags,
                                                                     params, device);
    if (SUCCEEDED(hr)) {
        BMA_PATCH(*device, Present, hook_present);
        BMA_PATCH(*device, CreateAdditionalSwapChain, hook_additional_swapchain);
        bma_report_swapchain("d3d8", params->BackBufferWidth, params->BackBufferHeight,
                             params->BackBufferFormat, params->Windowed);
    }
    return hr;
}

static IDirect3D8 *(WINAPI *real_create)(UINT);

static IDirect3D8 *WINAPI hook_create(UINT version)
{
    IDirect3D8 *d3d = real_create(version);
    if (d3d) BMA_PATCH(d3d, CreateDevice, hook_create_device);
    return d3d;
}

bma_export bma_d3d8_exports[] = {
    {L"d3d8.dll", "Direct3DCreate8", (void *)hook_create, (void **)&real_create},
    {0},
};
