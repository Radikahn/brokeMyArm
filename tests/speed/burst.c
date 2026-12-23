/* Many new shaders at once, as when a game gets to a new place: 24 that no cache can know,
 * all in one frame. How long until the picture is there, and how much longer does a thread
 * take meanwhile that works like the game's own, 6 ms of every 16.7? */
#include "picture.h"

#define ROUNDS 12
#define AT_ONCE 24
#define STRIP (WIDTH / AT_ONCE)

static volatile LONG bursting, stop;
static double alone[4000], beside[4000];
static int alone_count, beside_count, work;

static double spin(int n)
{
    volatile double value = 1;
    for (int i = 0; i < n; i++) value = value * 1.0000001 + 0.000001;
    return value;
}

static DWORD WINAPI game(void *data)
{
    (void)data;
    /* How much work is 6 ms here? The quickest of many tries, so that nothing else counts. */
    double best = 1;
    for (int i = 0; i < 100; i++) {
        double start = now();
        spin(500000);
        if (now() - start < best) best = now() - start;
    }
    work = (int)(500000 * 0.006 / best);
    double next = now();
    while (!stop) {
        LONG before = bursting;
        double start = now();
        spin(work);
        double took = now() - start;
        if (before && bursting && beside_count < 4000) beside[beside_count++] = took;
        if (!before && !bursting && alone_count < 4000) alone[alone_count++] = took;
        next += 1 / 60.0;
        while (now() < next) Sleep(1);
    }
    return 0;
}

int main(void)
{
    static ID3DBlob *code[ROUNDS][AT_ONCE];
    static double ready[ROUNDS];
    unsigned seed = (unsigned)GetTickCount64() ^ GetCurrentProcessId() << 20;
    open_window();
    ID3DBlob *v = compile("struct V { float4 p : SV_Position; float2 at : AT; };\n"
                          "V vs(uint i : SV_VertexID) {\n"
                          "  V v; v.at = float2(i == 1 ? 2.0 : 0.0, i == 2 ? 2.0 : 0.0);\n"
                          "  v.p = float4(v.at * 2 - 1, 0, 1); return v; }", "vs", "vs_4_0");
    ID3D11VertexShader *vs;
    must(ID3D11Device_CreateVertexShader(device, ID3D10Blob_GetBufferPointer(v), ID3D10Blob_GetBufferSize(v), NULL, &vs), "vertex shader");
    ID3D11DeviceContext_VSSetShader(context, vs, NULL, 0);
    for (int i = 0; i < ROUNDS * AT_ONCE; i++) { /* like the ones in shaders.c */
        char text[4096];
        int n = snprintf(text, sizeof text, "struct V { float4 p : SV_Position; float2 at : AT; };\n"
                                            "float4 ps(V v) : SV_Target {\n"
                                            "  float3 s = 0; float2 q = v.at + %u.5;\n", (seed + i * 7919u) % 1000003u);
        for (int k = 0; k < 24; k++)
            n += snprintf(text + n, sizeof text - n, "  s += normalize(float3(sin(q.x * %d.25), cos(q.y + s.x), %d.5 + s.z)) * 0.5; q = q.yx + s.xy;\n",
                          k + 1 + i % 13, k + 2);
        snprintf(text + n, sizeof text - n, "  return float4(%d / 255.0, %d / 255.0, 0.2, 1) + float4(s.xyz, 0) * 1e-9; }", i % 256, i / 256 * 100);
        code[i / AT_ONCE][i % AT_ONCE] = compile(text, "ps", "ps_4_0");
    }
    HANDLE thread = CreateThread(NULL, 0, game, NULL, 0, NULL);
    Sleep(1500);
    for (int r = 0; r < ROUNDS; r++) {
        Sleep(400);
        events();
        double start = now();
        bursting = 1;
        ID3D11DeviceContext_OMSetRenderTargets(context, 1, &target, NULL);
        for (int i = 0; i < AT_ONCE; i++) {
            ID3D11PixelShader *ps;
            D3D11_VIEWPORT strip = {i * STRIP, 0, STRIP, HEIGHT, 0, 1};
            must(ID3D11Device_CreatePixelShader(device, ID3D10Blob_GetBufferPointer(code[r][i]), ID3D10Blob_GetBufferSize(code[r][i]), NULL, &ps), "pixel shader");
            ID3D11DeviceContext_RSSetViewports(context, 1, &strip);
            ID3D11DeviceContext_PSSetShader(context, ps, NULL, 0);
            ID3D11DeviceContext_Draw(context, 3, 0);
        }
        D3D11_MAPPED_SUBRESOURCE m = read_back();
        bursting = 0;
        ready[r] = now() - start;
        for (int i = 0; i < AT_ONCE; i++) {
            unsigned all = r * AT_ONCE + i, wanted = all % 256 | (all / 256 * 100) << 8, c = pixel(&m, i * STRIP + STRIP / 2, HEIGHT / 2);
            if ((c & 0xffff) != wanted) printf("shader %u painted %06x, not %04x\n", all, c, wanted);
            check((c & 0xffff) == wanted, "a shader painted the wrong colour");
        }
        done_reading();
    }
    stop = 1;
    check(WaitForSingleObject(thread, 10000) == WAIT_OBJECT_0, "the other thread didn't end");
    check(beside_count >= ROUNDS && alone_count >= 100, "too little work beside the shaders");
    results("all-24-ready", ready, ROUNDS, "ms", 1000);
    results("work-beside", beside, beside_count, "ms", 1000);
    results("work-alone", alone, alone_count, "ms", 1000);
    return 0;
}
