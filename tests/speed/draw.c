/* Many small draw calls, each with constants of its own, as in a game's street full of
 * things. Each paints one square of a grid in a colour of its own, and the picture is
 * checked at the end. */
#include "picture.h"

#define COLUMNS 80
#define ROWS 45
#define DRAWS (COLUMNS * ROWS)
#define SECONDS 3.0

static const char source[] =
    "cbuffer C : register(b0) { float4 place; float4 colour; };\n"
    "float4 vs(uint i : SV_VertexID) : SV_Position {\n"
    /* Two triangles that make a square. */
    "  float2 c = float2((i == 1 || i >= 4) ? 1.0 : 0.0, (i == 2 || i == 3 || i == 5) ? 1.0 : 0.0);\n"
    "  return float4(place.xy + c * place.zw, 0, 1); }\n"
    "float4 ps() : SV_Target { return colour; }\n";

static unsigned colour_of(int i, int frame) { return ((unsigned)(i * 2654435761u) ^ (unsigned)frame * 40503u) & 0xffffff; }

int main(void)
{
    ID3D11VertexShader *vs;
    ID3D11PixelShader *ps;
    ID3D11Buffer *constants;
    open_window();
    ID3DBlob *v = compile(source, "vs", "vs_4_0"), *p = compile(source, "ps", "ps_4_0");
    must(ID3D11Device_CreateVertexShader(device, ID3D10Blob_GetBufferPointer(v), ID3D10Blob_GetBufferSize(v), NULL, &vs), "vertex shader");
    must(ID3D11Device_CreatePixelShader(device, ID3D10Blob_GetBufferPointer(p), ID3D10Blob_GetBufferSize(p), NULL, &ps), "pixel shader");
    D3D11_BUFFER_DESC d = {32, D3D11_USAGE_DYNAMIC, D3D11_BIND_CONSTANT_BUFFER, D3D11_CPU_ACCESS_WRITE};
    must(ID3D11Device_CreateBuffer(device, &d, NULL, &constants), "constants");
    ID3D11DeviceContext_VSSetShader(context, vs, NULL, 0);
    ID3D11DeviceContext_PSSetShader(context, ps, NULL, 0);

    static double frame_time[100000], draw_time[100000];
    int frames = 0;
    double begin = now(), last = begin;
    /* The first half second doesn't count. */
    for (int frame = 0; now() < begin + 0.5 + SECONDS && frames < 100000; frame++) {
        double start = now();
        ID3D11DeviceContext_OMSetRenderTargets(context, 1, &target, NULL);
        for (int i = 0; i < DRAWS; i++) {
            D3D11_MAPPED_SUBRESOURCE m;
            unsigned c = colour_of(i, frame);
            must(ID3D11DeviceContext_Map(context, (ID3D11Resource *)constants, 0, D3D11_MAP_WRITE_DISCARD, 0, &m), "Map");
            float *f = m.pData;
            f[0] = -1 + 2.0f * (i % COLUMNS) / COLUMNS, f[1] = 1 - 2.0f * (i / COLUMNS + 1) / ROWS;
            f[2] = 2.0f / COLUMNS, f[3] = 2.0f / ROWS;
            f[4] = (c & 255) / 255.0f, f[5] = (c >> 8 & 255) / 255.0f, f[6] = (c >> 16) / 255.0f, f[7] = 1;
            ID3D11DeviceContext_Unmap(context, (ID3D11Resource *)constants, 0);
            ID3D11DeviceContext_VSSetConstantBuffers(context, 0, 1, &constants);
            ID3D11DeviceContext_PSSetConstantBuffers(context, 0, 1, &constants);
            ID3D11DeviceContext_Draw(context, 6, 0);
        }
        double drawn = now();
        int wrong = 0, ending = drawn > begin + 0.4 + SECONDS && frames && !draw_time[99999];
        if (ending) { /* once, near the end */
            D3D11_MAPPED_SUBRESOURCE m = read_back();
            for (int i = 0; i < DRAWS; i++)
                wrong += pixel(&m, (i % COLUMNS) * 16 + 8, (i / COLUMNS) * 16 + 8) != colour_of(i, frame);
            done_reading();
            check(!wrong, "some of the squares have the wrong colour");
            draw_time[99999] = 1;
        }
        must(IDXGISwapChain_Present(chain, 0, 0), "Present");
        events();
        double end = now();
        if (start > begin + 0.5 && !ending) {
            frame_time[frames] = end - last;
            draw_time[frames++] = drawn - start;
        }
        last = end;
    }
    check(frames > 10, "too few frames");
    check(draw_time[99999] == 1, "the picture was never checked");
    double drawing = 0;
    for (int i = 0; i < frames; i++) drawing += draw_time[i];
    result("draw-call", drawing / frames / DRAWS * 1e9, "ns");
    results("frame", frame_time, frames, "ms", 1000);
    return 0;
}
