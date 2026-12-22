/* Windowed Direct3D 9, reached through LoadLibrary and GetProcAddress.
 *
 *   --ex     use Direct3D 9Ex and PresentEx
 *   --msaa   use a multisampled back buffer
 */
#define COBJMACROS
#include "testwin.h"
#include <d3d9.h>

static IDirect3DDevice9 *device;
static IDirect3DDevice9Ex *device_ex;

static int frame(DWORD background)
{
    D3DRECT orange = {orange_rect.left, orange_rect.top, orange_rect.right, orange_rect.bottom};
    D3DRECT green = {green_rect.left, green_rect.top, green_rect.right, green_rect.bottom};
    IDirect3DDevice9_Clear(device, 0, NULL, D3DCLEAR_TARGET, 0xff000000 | background, 1, 0);
    IDirect3DDevice9_Clear(device, 1, &orange, D3DCLEAR_TARGET, 0xff000000 | ORANGE, 1, 0);
    IDirect3DDevice9_Clear(device, 1, &green, D3DCLEAR_TARGET, 0xff000000 | GREEN, 1, 0);
    HRESULT hr = device_ex ? IDirect3DDevice9Ex_PresentEx(device_ex, NULL, NULL, NULL, NULL, 0)
                           : IDirect3DDevice9_Present(device, NULL, NULL, NULL, NULL);
    return SUCCEEDED(hr);
}

int main(int argc, char **argv)
{
    HWND window = open_window(argc, argv, "BrokeMyArm test: Direct3D 9");
    HMODULE dll = LoadLibraryA("d3d9.dll");
    if (!dll) return printf("FAIL no d3d9.dll\n"), 1;

    D3DPRESENT_PARAMETERS pp = {0};
    pp.Windowed = TRUE;
    pp.SwapEffect = D3DSWAPEFFECT_DISCARD;
    pp.BackBufferFormat = D3DFMT_X8R8G8B8;
    pp.BackBufferWidth = WIDTH;
    pp.BackBufferHeight = HEIGHT;
    pp.hDeviceWindow = window;
    if (option(argc, argv, "--msaa")) pp.MultiSampleType = D3DMULTISAMPLE_4_SAMPLES;
    DWORD flags = D3DCREATE_SOFTWARE_VERTEXPROCESSING;
    HRESULT hr;
    if (option(argc, argv, "--ex")) {
        HRESULT(WINAPI * create)(UINT, IDirect3D9Ex **) =
            (void *)GetProcAddress(dll, "Direct3DCreate9Ex");
        IDirect3D9Ex *d3d = NULL;
        hr = create(D3D_SDK_VERSION, &d3d);
        if (SUCCEEDED(hr))
            hr = IDirect3D9Ex_CreateDeviceEx(d3d, 0, D3DDEVTYPE_HAL, window, flags, &pp, NULL, &device_ex);
        device = (IDirect3DDevice9 *)device_ex;
    } else {
        IDirect3D9 *(WINAPI * create)(UINT) = (void *)GetProcAddress(dll, "Direct3DCreate9");
        IDirect3D9 *d3d = create(D3D_SDK_VERSION);
        if (!d3d) return printf("FAIL Direct3DCreate9\n"), 1;
        hr = IDirect3D9_CreateDevice(d3d, 0, D3DDEVTYPE_HAL, window, flags, &pp, &device);
    }
    if (FAILED(hr)) return printf("FAIL CreateDevice 0x%08lx\n", (unsigned long)hr), 1;
    return frame_loop(frame);
}
