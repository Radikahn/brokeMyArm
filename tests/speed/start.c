/* Shows one picture, and says when. tools/speed-test knows when it started Wine. */
#include "picture.h"

int main(void)
{
    open_window();
    float red[4] = {1, 0, 0, 1};
    ID3D11DeviceContext_ClearRenderTargetView(context, target, red);
    D3D11_MAPPED_SUBRESOURCE m = read_back();
    check(pixel(&m, 100, 100) == 0x0000ff, "the picture isn't red");
    done_reading();
    must(IDXGISwapChain_Present(chain, 1, 0), "Present");
    FILETIME t;
    GetSystemTimeAsFileTime(&t);
    double ms = (((ULONGLONG)t.dwHighDateTime << 32) | t.dwLowDateTime) / 1e4 - 11644473600000.0;
    printf("first picture: %.1f\n", ms); /* milliseconds since 1970 */
    return 0;
}
