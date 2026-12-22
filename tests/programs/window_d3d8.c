/* Windowed Direct3D 8, linked statically against d3d8.dll. */
#define COBJMACROS
#include "testwin.h"
#include <d3d8.h>

static IDirect3DDevice8 *device;

static int frame(DWORD background)
{
    D3DRECT orange = {orange_rect.left, orange_rect.top, orange_rect.right, orange_rect.bottom};
    D3DRECT green = {green_rect.left, green_rect.top, green_rect.right, green_rect.bottom};
    IDirect3DDevice8_Clear(device, 0, NULL, D3DCLEAR_TARGET, 0xff000000 | background, 1, 0);
    IDirect3DDevice8_Clear(device, 1, &orange, D3DCLEAR_TARGET, 0xff000000 | ORANGE, 1, 0);
    IDirect3DDevice8_Clear(device, 1, &green, D3DCLEAR_TARGET, 0xff000000 | GREEN, 1, 0);
    return SUCCEEDED(IDirect3DDevice8_Present(device, NULL, NULL, NULL, NULL));
}

int main(int argc, char **argv)
{
    HWND window = open_window(argc, argv, "BrokeMyArm test: Direct3D 8");
    IDirect3D8 *d3d = Direct3DCreate8(D3D_SDK_VERSION);
    if (!d3d) return printf("FAIL Direct3DCreate8\n"), 1;
    D3DDISPLAYMODE mode;
    IDirect3D8_GetAdapterDisplayMode(d3d, 0, &mode);
    D3DPRESENT_PARAMETERS pp = {0};
    pp.Windowed = TRUE;
    pp.SwapEffect = D3DSWAPEFFECT_DISCARD;
    pp.BackBufferFormat = mode.Format;
    pp.BackBufferWidth = WIDTH;
    pp.BackBufferHeight = HEIGHT;
    pp.hDeviceWindow = window;
    HRESULT hr = IDirect3D8_CreateDevice(d3d, 0, D3DDEVTYPE_HAL, window,
                                         D3DCREATE_SOFTWARE_VERTEXPROCESSING, &pp, &device);
    if (FAILED(hr)) return printf("FAIL CreateDevice 0x%08lx\n", (unsigned long)hr), 1;
    return frame_loop(frame);
}
