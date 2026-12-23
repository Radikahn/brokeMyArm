/* Whether each draw and copy sees what UpdateSubresource wrote right before it. Need for Speed:
 * Most Wanted changes its constants like that all the time, and in 32 bits DXMT gives such a
 * buffer memory of another kind after a few times. Many updates wait for the graphics chip here,
 * so memory that is used again too early shows up as well. Opens no window. */
#define COBJMACROS
#define INITGUID
#include <windows.h>
#include <d3d11.h>
#include <d3dcompiler.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { SIDE = 64, FRAMES = 40, BYTES = 512 * 1024, SMALL = 240, COPIES = FRAMES * SIDE * SIDE / 16 };

/* One pixel for each draw, in the color that its constants say. */
static const char hlsl[] =
    "cbuffer C : register(b0) { float4 color; float4 place; float4 rest[14]; };\n"
    "float4 vs(uint id : SV_VertexID) : SV_Position {\n"
    "  return float4(place.x + (id & 1) * place.z, place.y - (id >> 1) * place.z, 0, 1);\n"
    "}\n"
    "float4 ps(float4 p : SV_Position) : SV_Target { return color + rest[13] - rest[13]; }\n";

#define CHECK(what, call)                                                      \
    do {                                                                       \
        HRESULT hr = (call);                                                   \
        if (FAILED(hr)) {                                                      \
            printf("FAIL %s 0x%08lx\n", what, (unsigned long)hr);              \
            return 1;                                                          \
        }                                                                      \
    } while (0)

static unsigned char bytes[BYTES], news[BYTES], small_bytes[COPIES][SMALL];

static unsigned random_number(void)
{
    static unsigned state = 1;
    state = state * 1664525u + 1013904223u;
    return state >> 8;
}

static unsigned color_of(int frame, int draw) { return (frame * 7919u + draw * 104729u) & 0xffffff; }

int main(void)
{
    ID3D11Device *device;
    ID3D11DeviceContext *immediate, *deferred;
    CHECK("device", D3D11CreateDevice(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0, NULL, 0, D3D11_SDK_VERSION, &device, NULL, &immediate));
    ID3DBlob *code[2], *errors = NULL;
    ID3D11VertexShader *vs;
    ID3D11PixelShader *ps;
    CHECK("compile vs", D3DCompile(hlsl, sizeof hlsl - 1, NULL, NULL, NULL, "vs", "vs_4_0", 0, 0, &code[0], &errors));
    CHECK("compile ps", D3DCompile(hlsl, sizeof hlsl - 1, NULL, NULL, NULL, "ps", "ps_4_0", 0, 0, &code[1], &errors));
    CHECK("vs", ID3D11Device_CreateVertexShader(device, ID3D10Blob_GetBufferPointer(code[0]), ID3D10Blob_GetBufferSize(code[0]), NULL, &vs));
    CHECK("ps", ID3D11Device_CreatePixelShader(device, ID3D10Blob_GetBufferPointer(code[1]), ID3D10Blob_GetBufferSize(code[1]), NULL, &ps));

    D3D11_BUFFER_DESC description = {256, D3D11_USAGE_DEFAULT, D3D11_BIND_CONSTANT_BUFFER};
    ID3D11Buffer *constants[2], *parts, *parts_back;
    CHECK("constants", ID3D11Device_CreateBuffer(device, &description, NULL, &constants[0]));
    description.ByteWidth = 1024;
    CHECK("more constants", ID3D11Device_CreateBuffer(device, &description, NULL, &constants[1]));
    description.ByteWidth = BYTES, description.BindFlags = D3D11_BIND_VERTEX_BUFFER;
    D3D11_SUBRESOURCE_DATA first = {bytes};
    CHECK("buffer", ID3D11Device_CreateBuffer(device, &description, &first, &parts));
    description.Usage = D3D11_USAGE_STAGING, description.BindFlags = 0, description.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    CHECK("buffer to read", ID3D11Device_CreateBuffer(device, &description, NULL, &parts_back));
    ID3D11Buffer *small, *copies, *copies_back;
    description.ByteWidth = sizeof small_bytes;
    CHECK("copies to read", ID3D11Device_CreateBuffer(device, &description, NULL, &copies_back));
    description.Usage = D3D11_USAGE_DEFAULT, description.BindFlags = D3D11_BIND_VERTEX_BUFFER, description.CPUAccessFlags = 0;
    CHECK("copies", ID3D11Device_CreateBuffer(device, &description, NULL, &copies));
    description.ByteWidth = SMALL;
    CHECK("small buffer", ID3D11Device_CreateBuffer(device, &description, NULL, &small));

    D3D11_TEXTURE2D_DESC picture = {SIDE, SIDE, 1, 1, DXGI_FORMAT_R8G8B8A8_UNORM, {1, 0}, D3D11_USAGE_DEFAULT, D3D11_BIND_RENDER_TARGET};
    ID3D11Texture2D *target, *back[FRAMES];
    ID3D11RenderTargetView *view;
    CHECK("target", ID3D11Device_CreateTexture2D(device, &picture, NULL, &target));
    CHECK("view", ID3D11Device_CreateRenderTargetView(device, (ID3D11Resource *)target, NULL, &view));
    picture.Usage = D3D11_USAGE_STAGING, picture.BindFlags = 0, picture.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    for (int i = 0; i < FRAMES; i++) CHECK("picture", ID3D11Device_CreateTexture2D(device, &picture, NULL, &back[i]));

    D3D11_VIEWPORT viewport = {0, 0, SIDE, SIDE, 0, 1};
    CHECK("deferred context", ID3D11Device_CreateDeferredContext(device, 0, &deferred));

    for (int frame = 0; frame < FRAMES; frame++) {
        /* Every fifth frame through a command list. */
        ID3D11DeviceContext *context = frame % 5 == 4 ? deferred : immediate;
        ID3D11DeviceContext_OMSetRenderTargets(context, 1, &view, NULL);
        ID3D11DeviceContext_RSSetViewports(context, 1, &viewport);
        ID3D11DeviceContext_IASetPrimitiveTopology(context, D3D11_PRIMITIVE_TOPOLOGY_TRIANGLESTRIP);
        ID3D11DeviceContext_VSSetShader(context, vs, NULL, 0);
        ID3D11DeviceContext_PSSetShader(context, ps, NULL, 0);
        for (int draw = 0; draw < SIDE * SIDE; draw++) {
            unsigned color = color_of(frame, draw);
            ID3D11Buffer **now_constants = &constants[draw / 8 % 2];
            ID3D11DeviceContext_VSSetConstantBuffers(context, 0, 1, now_constants);
            ID3D11DeviceContext_PSSetConstantBuffers(context, 0, 1, now_constants);
            float values[256] = {(color & 255) / 255.f, (color >> 8 & 255) / 255.f, (color >> 16) / 255.f, 1,
                                draw % SIDE * 2.f / SIDE - 1, 1 - draw / SIDE * 2.f / SIDE, 2.f / SIDE};
            ID3D11DeviceContext_UpdateSubresource(context, (ID3D11Resource *)*now_constants, 0, NULL, values, 0, 0);
            memset(values, 0x55, sizeof values); /* it has to have its copy by now */
            ID3D11DeviceContext_Draw(context, 4, 0);
            if (draw % 16) continue;
            /* Mostly small parts, and now and then one of more than 64 KB. */
            unsigned size = 1 + random_number() % (draw % 1024 ? 2000 : 200000), at = random_number() % (BYTES - size);
            for (unsigned i = 0; i < size; i++) news[i] = random_number();
            D3D11_BOX box = {at, 0, 0, at + size, 1, 1};
            ID3D11DeviceContext_UpdateSubresource(context, (ID3D11Resource *)parts, 0, &box, news, 0, 0);
            memcpy(bytes + at, news, size);

            /* All of a small buffer, then a part of it, then a part from another buffer. */
            if (draw % 1024 == 0) { /* its old memory is still in use */
                ID3D11Buffer_Release(small);
                CHECK("next small buffer", ID3D11Device_CreateBuffer(device, &description, NULL, &small));
            }
            unsigned char *now = small_bytes[(frame * SIDE * SIDE + draw) / 16];
            for (int i = 0; i < SMALL; i++) now[i] = random_number();
            ID3D11DeviceContext_UpdateSubresource(context, (ID3D11Resource *)small, 0, NULL, now, 0, 0);
            D3D11_BOX part = {20, 0, 0, 50, 1, 1}, other = {at & ~3u, 0, 0, (at & ~3u) + 4, 1, 1}, all = {0, 0, 0, SMALL, 1, 1};
            for (int i = 20; i < 50; i++) now[i] = random_number();
            ID3D11DeviceContext_UpdateSubresource(context, (ID3D11Resource *)small, 0, &part, now + 20, 0, 0);
            ID3D11DeviceContext_CopySubresourceRegion(context, (ID3D11Resource *)small, 0, 100, 0, 0, (ID3D11Resource *)parts, 0, &other);
            memcpy(now + 100, bytes + other.left, 4);
            ID3D11DeviceContext_CopySubresourceRegion(context, (ID3D11Resource *)copies, 0, now - small_bytes[0], 0, 0, (ID3D11Resource *)small, 0, &all);
        }
        ID3D11DeviceContext_CopyResource(context, (ID3D11Resource *)back[frame], (ID3D11Resource *)target);
        if (context == deferred) {
            ID3D11CommandList *list;
            CHECK("command list", ID3D11DeviceContext_FinishCommandList(deferred, FALSE, &list));
            ID3D11DeviceContext_ExecuteCommandList(immediate, list, FALSE);
            ID3D11CommandList_Release(list);
        }
        /* Seldom, so that megabytes of updates wait for the graphics chip. */
        if (frame % 4 == 3) ID3D11DeviceContext_Flush(immediate);
    }
    ID3D11DeviceContext_CopyResource(immediate, (ID3D11Resource *)parts_back, (ID3D11Resource *)parts);
    ID3D11DeviceContext_CopyResource(immediate, (ID3D11Resource *)copies_back, (ID3D11Resource *)copies);

    int wrong = 0;
    D3D11_MAPPED_SUBRESOURCE map;
    for (int frame = 0; frame < FRAMES; frame++) {
        CHECK("read picture", ID3D11DeviceContext_Map(immediate, (ID3D11Resource *)back[frame], 0, D3D11_MAP_READ, 0, &map));
        for (int draw = 0; draw < SIDE * SIDE; draw++) {
            unsigned got = ((unsigned *)((char *)map.pData + draw / SIDE * map.RowPitch))[draw % SIDE] & 0xffffff;
            if (got != color_of(frame, draw) && !wrong++)
                printf("frame %d, draw %d: %06x, not %06x\n", frame, draw, got, color_of(frame, draw));
        }
        ID3D11DeviceContext_Unmap(immediate, (ID3D11Resource *)back[frame], 0);
    }
    CHECK("read buffer", ID3D11DeviceContext_Map(immediate, (ID3D11Resource *)parts_back, 0, D3D11_MAP_READ, 0, &map));
    int wrong_bytes = 0;
    for (int i = 0; i < BYTES; i++) wrong_bytes += ((unsigned char *)map.pData)[i] != bytes[i];
    CHECK("read copies", ID3D11DeviceContext_Map(immediate, (ID3D11Resource *)copies_back, 0, D3D11_MAP_READ, 0, &map));
    int wrong_copies = 0;
    for (int i = 0; i < COPIES; i++) wrong_copies += memcmp((char *)map.pData + i * SMALL, small_bytes[i], SMALL) != 0;
    int bad = wrong || wrong_bytes || wrong_copies;
    printf("%s wrong: %d of %d draws, %d of %d bytes, %d of %d copies\n", bad ? "FAIL" : "PASS", wrong, FRAMES * SIDE * SIDE,
           wrong_bytes, BYTES, wrong_copies, COPIES);
    fflush(stdout);
    return bad;
}
