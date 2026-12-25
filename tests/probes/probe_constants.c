/* What a shader gets when it reads past the end of a constant buffer: Direct3D says 0. Need for
 * Speed: Most Wanted does that for the bones of a car that don't count, and multiplies what it
 * gets by 0. If the memory there holds something that isn't a number, the product isn't one
 * either, and that part of the car isn't drawn. Opens no window. */
#define COBJMACROS
#define INITGUID
#include <windows.h>
#include <d3d11_1.h>
#include <d3dcompiler.h>
#include <stdio.h>
#include <string.h>

/* How many registers the big buffer has and a small one, and one that is past the end of both. */
enum { ALL = 4096, FEW = 256, NEIGHBOURS = 48, UPDATES = 12, PAST = 765 };

static const char hlsl[] =
    "cbuffer Which : register(b0) { uint4 bone; float4 weight; };\n"
    "cbuffer Bones : register(b1) { float4 bones[16]; };\n"
    "float4 vs(uint id : SV_VertexID) : SV_Position {\n"
    "  return float4((id & 1) * 4.0 - 1, 1 - (id >> 1) * 4.0, 0.5, 1) + bones[bone.x] * weight.x;\n"
    "}\n"
    "float4 ps(float4 p : SV_Position) : SV_Target { return float4(0, 1, 0, 0) + bones[bone.y] * weight.y; }\n";

#define CHECK(what, call)                                                      \
    do {                                                                       \
        HRESULT hr = (call);                                                   \
        if (FAILED(hr)) {                                                      \
            printf("FAIL %s 0x%08lx\n", what, (unsigned long)hr);              \
            exit(1);                                                           \
        }                                                                      \
    } while (0)

struct which {
    UINT vertex_bone, pixel_bone, unused[2];
    float vertex_weight, pixel_weight, more[2];
};

static ID3D11Device *device;
static ID3D11DeviceContext *context;
static ID3D11Buffer *which;
static ID3D11Texture2D *target, *back;
static ID3D11RenderTargetView *view;
static int wrong;

static ID3D11Buffer *buffer(UINT bytes)
{
    D3D11_BUFFER_DESC description = {bytes, D3D11_USAGE_DEFAULT, D3D11_BIND_CONSTANT_BUFFER};
    ID3D11Buffer *made;
    CHECK("buffer", ID3D11Device_CreateBuffer(device, &description, NULL, &made));
    return made;
}

/* Draws all of the picture, and looks at its color. */
static void draw(const char *name, struct which values, unsigned wanted)
{
    const float red[4] = {1, 0, 0, 0};
    D3D11_MAPPED_SUBRESOURCE map;
    ID3D11DeviceContext_UpdateSubresource(context, (ID3D11Resource *)which, 0, NULL, &values, 0, 0);
    ID3D11DeviceContext_ClearRenderTargetView(context, view, red);
    ID3D11DeviceContext_Draw(context, 3, 0);
    ID3D11DeviceContext_CopyResource(context, (ID3D11Resource *)back, (ID3D11Resource *)target);
    CHECK("map", ID3D11DeviceContext_Map(context, (ID3D11Resource *)back, 0, D3D11_MAP_READ, 0, &map));
    unsigned got = *(unsigned *)map.pData & 0xffffff;
    ID3D11DeviceContext_Unmap(context, (ID3D11Resource *)back, 0);
    if (got == wanted) return;
    if (wrong++ < 8) printf("%s: %06x, not %06x\n", name, got, wanted);
}

int main(void)
{
    static float all[ALL][4], few[FEW][4], none[FEW][4];
    const float nan = (float)(1e300 * 1e300 * 0.0);
    ID3D11DeviceContext1 *context1;
    CHECK("device", D3D11CreateDevice(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0, NULL, 0, D3D11_SDK_VERSION, &device, NULL, &context));
    CHECK("context 1", ID3D11DeviceContext_QueryInterface(context, &IID_ID3D11DeviceContext1, (void **)&context1));
    ID3DBlob *code[2], *errors = NULL;
    ID3D11VertexShader *vs;
    ID3D11PixelShader *ps;
    CHECK("compile vs", D3DCompile(hlsl, sizeof hlsl - 1, NULL, NULL, NULL, "vs", "vs_4_0", 0, 0, &code[0], &errors));
    CHECK("compile ps", D3DCompile(hlsl, sizeof hlsl - 1, NULL, NULL, NULL, "ps", "ps_4_0", 0, 0, &code[1], &errors));
    CHECK("vs", ID3D11Device_CreateVertexShader(device, ID3D10Blob_GetBufferPointer(code[0]), ID3D10Blob_GetBufferSize(code[0]), NULL, &vs));
    CHECK("ps", ID3D11Device_CreatePixelShader(device, ID3D10Blob_GetBufferPointer(code[1]), ID3D10Blob_GetBufferSize(code[1]), NULL, &ps));

    D3D11_TEXTURE2D_DESC picture = {4, 4, 1, 1, DXGI_FORMAT_R8G8B8A8_UNORM, {1, 0}, D3D11_USAGE_DEFAULT, D3D11_BIND_RENDER_TARGET};
    CHECK("target", ID3D11Device_CreateTexture2D(device, &picture, NULL, &target));
    CHECK("view", ID3D11Device_CreateRenderTargetView(device, (ID3D11Resource *)target, NULL, &view));
    picture.Usage = D3D11_USAGE_STAGING, picture.BindFlags = 0, picture.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    CHECK("picture", ID3D11Device_CreateTexture2D(device, &picture, NULL, &back));
    D3D11_VIEWPORT viewport = {0, 0, 4, 4, 0, 1};
    ID3D11DeviceContext_OMSetRenderTargets(context, 1, &view, NULL);
    ID3D11DeviceContext_RSSetViewports(context, 1, &viewport);
    ID3D11DeviceContext_IASetPrimitiveTopology(context, D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
    ID3D11DeviceContext_VSSetShader(context, vs, NULL, 0);
    ID3D11DeviceContext_PSSetShader(context, ps, NULL, 0);
    which = buffer(sizeof(struct which));
    ID3D11DeviceContext_VSSetConstantBuffers(context, 0, 1, &which);
    ID3D11DeviceContext_PSSetConstantBuffers(context, 0, 1, &which);

    /* The registers 16 to 31 of a big buffer, with no numbers before and after them. */
    ID3D11Buffer *big = buffer(sizeof all);
    UINT first = 16, count = 16;
    for (int i = 0; i < ALL; i++)
        for (int j = 0; j < 4; j++) all[i][j] = i >= 16 && i < 32 ? 0 : nan;
    all[16 + 3][0] = 1; /* red */
    memcpy(all[PAST], (float[4]){0, 0, 1, 0}, sizeof all[0]); /* blue */
    ID3D11DeviceContext_UpdateSubresource(context, (ID3D11Resource *)big, 0, NULL, all, 0, 0);
    ID3D11DeviceContext1_VSSetConstantBuffers1(context1, 1, 1, &big, &first, &count);
    ID3D11DeviceContext1_PSSetConstantBuffers1(context1, 1, 1, &big, &first, &count);
    draw("in a range", (struct which){2, 3, {0}, 1, 1}, 0x00ffff);
    for (UINT past = 16; past < ALL; past = past * 3 + 1) {
        draw("past a range, vertex", (struct which){past, 2, {0}, 0, 0}, 0x00ff00);
        draw("past a range, pixel", (struct which){2, past, {0}, 0, 1}, 0x00ff00);
    }
    draw("before a range, vertex", (struct which){-1, 2, {0}, 0, 0}, 0x00ff00);
    draw("before a range, pixel", (struct which){2, -1, {0}, 0, 1}, 0x00ff00);

    /* The same buffer, now all of it. The shader says it has 16 registers, but the buffer counts. */
    ID3D11DeviceContext_VSSetConstantBuffers(context, 1, 1, &big);
    ID3D11DeviceContext_PSSetConstantBuffers(context, 1, 1, &big);
    draw("all of the buffer", (struct which){20, PAST, {0}, 1, 1}, 0xffff00);
    ID3D11DeviceContext_VSSetConstantBuffers(context, 1, 1, &(ID3D11Buffer *){NULL});
    ID3D11DeviceContext_PSSetConstantBuffers(context, 1, 1, &(ID3D11Buffer *){NULL});
    draw("no buffer", (struct which){20, 20, {0}, 1, 1}, 0x00ff00);

    /* Small ones that change often, which may be side by side in memory: one with zeros, and no
     * numbers in all others. */
    ID3D11Buffer *small[NEIGHBOURS];
    for (int i = 0; i < FEW; i++)
        for (int j = 0; j < 4; j++) none[i][j] = nan;
    for (int i = 0; i < NEIGHBOURS; i++) small[i] = buffer(sizeof few);
    for (int round = 0; round < UPDATES + NEIGHBOURS; round++) {
        int now = round - UPDATES;
        for (int i = 0; i < NEIGHBOURS; i++)
            ID3D11DeviceContext_UpdateSubresource(context, (ID3D11Resource *)small[i], 0, NULL, i == now ? few : none, 0, 0);
        if (now < 0) continue;
        ID3D11DeviceContext_VSSetConstantBuffers(context, 1, 1, &small[now]);
        ID3D11DeviceContext_PSSetConstantBuffers(context, 1, 1, &small[now]);
        draw("past a small buffer, vertex", (struct which){PAST, 2, {0}, 0, 0}, 0x00ff00);
        draw("past a small buffer, pixel", (struct which){2, PAST, {0}, 0, 1}, 0x00ff00);
    }
    printf("%s %d wrong\n", wrong ? "FAIL" : "PASS", wrong);
    fflush(stdout);
    return wrong != 0;
}
