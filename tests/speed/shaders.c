/* Shaders that are seen for the first time, one in each frame: how long until its
 * picture is there. Then the same ones again.
 *
 * They're different in every run, so no cache can know them. Each paints a colour of
 * its own, which is checked. Translating them from HLSL isn't measured, because games
 * bring theirs translated. */
#include "picture.h"

#define COUNT 300

int main(void)
{
    static ID3DBlob *code[COUNT];
    static ID3D11PixelShader *shader[COUNT];
    static double first[COUNT], again[COUNT];
    unsigned seed = (unsigned)GetTickCount64() ^ GetCurrentProcessId() << 20;
    open_window();
    /* One triangle that covers everything. */
    ID3DBlob *v = compile("struct V { float4 p : SV_Position; float2 at : AT; };\n"
                          "V vs(uint i : SV_VertexID) {\n"
                          "  V v; v.at = float2(i == 1 ? 2.0 : 0.0, i == 2 ? 2.0 : 0.0);\n"
                          "  v.p = float4(v.at * 2 - 1, 0, 1); return v; }", "vs", "vs_4_0");
    ID3D11VertexShader *vs;
    must(ID3D11Device_CreateVertexShader(device, ID3D10Blob_GetBufferPointer(v), ID3D10Blob_GetBufferSize(v), NULL, &vs), "vertex shader");
    ID3D11DeviceContext_VSSetShader(context, vs, NULL, 0);
    for (int i = 0; i < COUNT; i++) {
        /* Some work of a size that games have. It adds nothing that can be seen, but the
         * compiler can't know that. */
        char text[4096];
        int n = snprintf(text, sizeof text, "struct V { float4 p : SV_Position; float2 at : AT; };\n"
                                            "float4 ps(V v) : SV_Target {\n"
                                            "  float3 s = 0; float2 q = v.at + %u.5;\n", (seed + i * 7919u) % 1000003u);
        for (int k = 0; k < 24; k++)
            n += snprintf(text + n, sizeof text - n, "  s += normalize(float3(sin(q.x * %d.25), cos(q.y + s.x), %d.5 + s.z)) * 0.5; q = q.yx + s.xy;\n",
                          k + 1 + i % 13, k + 2);
        snprintf(text + n, sizeof text - n, "  return float4(%d / 255.0, %d / 255.0, 0.2, 1) + float4(s.xyz, 0) * 1e-9; }", i % 256, i / 256 * 100);
        code[i] = compile(text, "ps", "ps_4_0");
    }
    for (int round = 0; round < 2; round++) {
        for (int i = 0; i < COUNT; i++) {
            double start = now();
            if (!round) must(ID3D11Device_CreatePixelShader(device, ID3D10Blob_GetBufferPointer(code[i]), ID3D10Blob_GetBufferSize(code[i]), NULL, &shader[i]), "pixel shader");
            ID3D11DeviceContext_OMSetRenderTargets(context, 1, &target, NULL);
            ID3D11DeviceContext_PSSetShader(context, shader[i], NULL, 0);
            ID3D11DeviceContext_Draw(context, 3, 0);
            D3D11_MAPPED_SUBRESOURCE m = read_back();
            (round ? again : first)[i] = now() - start;
            unsigned c = pixel(&m, WIDTH / 2, HEIGHT / 2);
            done_reading();
            unsigned wanted = i % 256 | (i / 256 * 100) << 8;
            if ((c & 0xffff) != wanted) printf("shader %d painted %06x, not %04x\n", i, c, wanted);
            check((c & 0xffff) == wanted, "a shader painted the wrong colour");
            must(IDXGISwapChain_Present(chain, 0, 0), "Present");
            events();
        }
    }
    results("new-shader", first, COUNT, "ms", 1000);
    results("known-shader", again, COUNT, "ms", 1000);
    return 0;
}
