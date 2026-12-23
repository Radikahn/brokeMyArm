/* Whether a program can go back to the default frame latency, as Need for Speed: Most
 * Wanted does. DXMT 0.81 took 0 literally: each Present then waited until the graphics
 * chip had finished that same frame. Opens no window. */
#define COBJMACROS
#define INITGUID
#include <windows.h>
#include <d3d11.h>
#include <dxgi.h>
#include <stdio.h>

static IDXGIDevice1 *dxgi;
static int failed;

/* Asks for a latency, and checks the answer and what it is afterwards. */
static void ask(UINT latency, HRESULT expected, UINT afterwards)
{
    UINT now = 0;
    HRESULT hr = IDXGIDevice1_SetMaximumFrameLatency(dxgi, latency);
    IDXGIDevice1_GetMaximumFrameLatency(dxgi, &now);
    if (hr == expected && now == afterwards) return;
    printf("wrong: asked for %u, got 0x%08lx and a latency of %u, not 0x%08lx and %u\n", latency, (unsigned long)hr, now,
           (unsigned long)expected, afterwards);
    failed = 1;
}

int main(void)
{
    ID3D11Device *device = NULL;
    HRESULT hr = D3D11CreateDevice(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0, NULL, 0, D3D11_SDK_VERSION, &device, NULL, NULL);
    if (SUCCEEDED(hr)) hr = ID3D11Device_QueryInterface(device, &IID_IDXGIDevice1, (void **)&dxgi);
    if (FAILED(hr)) {
        printf("no device: 0x%08lx\n", (unsigned long)hr);
        return 1;
    }
    ask(1, S_OK, 1);
    ask(0, S_OK, 3);
    ask(16, S_OK, 16);
    ask(17, DXGI_ERROR_INVALID_CALL, 16);
    ask(0, S_OK, 3);
    printf("%s\n", failed ? "FAIL" : "PASS");
    fflush(stdout);
    return failed;
}
