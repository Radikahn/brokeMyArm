/* Feasibility probe: does D3D11 rendering work end to end, offscreen, for this
 * process's pointer width? Draws with real shaders, reads the pixels back and
 * checks them. Opens no window. */
#define COBJMACROS
#define INITGUID
#include <windows.h>
#include <d3d11.h>
#include <dxgi.h>
#include <d3dcompiler.h>
#include <stdio.h>

static const char hlsl[] =
    "cbuffer C : register(b0) { float4 tint; };\n"
    "float4 vs(uint id : SV_VertexID) : SV_Position {\n"
    "  float2 u = float2((id << 1) & 2, id & 2);\n"
    "  return float4(u * float2(2, -2) + float2(-1, 1), 0, 1);\n"
    "}\n"
    "float4 ps(float4 p : SV_Position) : SV_Target {\n"
    "  return p.x < 32 ? tint : tint * 0.5;\n"
    "}\n";

#define CHECK(what, hr)                                                        \
    do {                                                                       \
        HRESULT _hr = (hr);                                                    \
        if (FAILED(_hr)) {                                                     \
            printf("FAIL %s hr=0x%08lx\n", what, (unsigned long)_hr);          \
            fflush(stdout);                                                    \
            return 1;                                                          \
        }                                                                      \
    } while (0)

int main(void)
{
    BOOL wow = FALSE;
    IsWow64Process(GetCurrentProcess(), &wow);
    printf("pointer_bits=%d wow64=%d\n", (int)sizeof(void *) * 8, wow);
    fflush(stdout);

    ID3D11Device *dev = NULL;
    ID3D11DeviceContext *ctx = NULL;
    D3D_FEATURE_LEVEL want[] = {D3D_FEATURE_LEVEL_11_1, D3D_FEATURE_LEVEL_11_0,
                                D3D_FEATURE_LEVEL_10_1, D3D_FEATURE_LEVEL_10_0};
    D3D_FEATURE_LEVEL got = 0;
    CHECK("D3D11CreateDevice",
          D3D11CreateDevice(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0, want, 4,
                            D3D11_SDK_VERSION, &dev, &got, &ctx));

    IDXGIDevice *dxgi = NULL;
    IDXGIAdapter *adapter = NULL;
    DXGI_ADAPTER_DESC desc;
    CHECK("QI IDXGIDevice", ID3D11Device_QueryInterface(dev, &IID_IDXGIDevice, (void **)&dxgi));
    CHECK("GetAdapter", IDXGIDevice_GetAdapter(dxgi, &adapter));
    CHECK("GetDesc", IDXGIAdapter_GetDesc(adapter, &desc));
    printf("feature_level=0x%x adapter=\"%ls\" dxmt_loaded=%d\n", got, desc.Description,
           GetModuleHandleA("winemetal.dll") != NULL);

    struct { DXGI_FORMAT f; const char *n; } fmts[] = {
        {DXGI_FORMAT_BC1_UNORM, "BC1"}, {DXGI_FORMAT_BC3_UNORM, "BC3"},
        {DXGI_FORMAT_BC5_UNORM, "BC5"}, {DXGI_FORMAT_BC7_UNORM, "BC7"},
        {DXGI_FORMAT_D24_UNORM_S8_UINT, "D24S8"}, {DXGI_FORMAT_R11G11B10_FLOAT, "R11G11B10F"}};
    printf("formats:");
    for (int i = 0; i < 6; i++) {
        UINT s = 0;
        HRESULT hr = ID3D11Device_CheckFormatSupport(dev, fmts[i].f, &s);
        printf(" %s=%s", fmts[i].n, SUCCEEDED(hr) && s ? "yes" : "NO");
    }
    printf("\n");
    fflush(stdout);

    ID3DBlob *vsb = NULL, *psb = NULL, *err = NULL;
    CHECK("compile vs", D3DCompile(hlsl, sizeof hlsl - 1, NULL, NULL, NULL, "vs", "vs_4_0", 0, 0, &vsb, &err));
    CHECK("compile ps", D3DCompile(hlsl, sizeof hlsl - 1, NULL, NULL, NULL, "ps", "ps_4_0", 0, 0, &psb, &err));
    ID3D11VertexShader *vs = NULL;
    ID3D11PixelShader *ps = NULL;
    CHECK("CreateVertexShader", ID3D11Device_CreateVertexShader(dev, ID3D10Blob_GetBufferPointer(vsb), ID3D10Blob_GetBufferSize(vsb), NULL, &vs));
    CHECK("CreatePixelShader", ID3D11Device_CreatePixelShader(dev, ID3D10Blob_GetBufferPointer(psb), ID3D10Blob_GetBufferSize(psb), NULL, &ps));

    D3D11_TEXTURE2D_DESC td = {64, 64, 1, 1, DXGI_FORMAT_R8G8B8A8_UNORM, {1, 0},
                               D3D11_USAGE_DEFAULT, D3D11_BIND_RENDER_TARGET, 0, 0};
    ID3D11Texture2D *rt = NULL, *staging = NULL;
    ID3D11RenderTargetView *rtv = NULL;
    CHECK("CreateTexture2D rt", ID3D11Device_CreateTexture2D(dev, &td, NULL, &rt));
    CHECK("CreateRTV", ID3D11Device_CreateRenderTargetView(dev, (ID3D11Resource *)rt, NULL, &rtv));
    td.Usage = D3D11_USAGE_STAGING;
    td.BindFlags = 0;
    td.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    CHECK("CreateTexture2D staging", ID3D11Device_CreateTexture2D(dev, &td, NULL, &staging));

    float tint[4] = {1.0f, 0.5f, 0.25f, 1.0f};
    D3D11_BUFFER_DESC bd = {sizeof tint, D3D11_USAGE_IMMUTABLE, D3D11_BIND_CONSTANT_BUFFER, 0, 0, 0};
    D3D11_SUBRESOURCE_DATA init = {tint, 0, 0};
    ID3D11Buffer *cb = NULL;
    CHECK("CreateBuffer", ID3D11Device_CreateBuffer(dev, &bd, &init, &cb));

    float black[4] = {0, 0, 0, 0};
    D3D11_VIEWPORT vp = {0, 0, 64, 64, 0, 1};
    ID3D11DeviceContext_ClearRenderTargetView(ctx, rtv, black);
    ID3D11DeviceContext_OMSetRenderTargets(ctx, 1, &rtv, NULL);
    ID3D11DeviceContext_RSSetViewports(ctx, 1, &vp);
    ID3D11DeviceContext_IASetPrimitiveTopology(ctx, D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
    ID3D11DeviceContext_VSSetShader(ctx, vs, NULL, 0);
    ID3D11DeviceContext_PSSetShader(ctx, ps, NULL, 0);
    ID3D11DeviceContext_PSSetConstantBuffers(ctx, 0, 1, &cb);
    ID3D11DeviceContext_Draw(ctx, 3, 0);
    ID3D11DeviceContext_CopyResource(ctx, (ID3D11Resource *)staging, (ID3D11Resource *)rt);

    D3D11_MAPPED_SUBRESOURCE m;
    CHECK("Map", ID3D11DeviceContext_Map(ctx, (ID3D11Resource *)staging, 0, D3D11_MAP_READ, 0, &m));
    unsigned char *l = (unsigned char *)m.pData + 32 * m.RowPitch + 4 * 8;
    unsigned char *r = (unsigned char *)m.pData + 32 * m.RowPitch + 4 * 56;
    printf("left=%d,%d,%d,%d right=%d,%d,%d,%d\n", l[0], l[1], l[2], l[3], r[0], r[1], r[2], r[3]);
    int ok = l[0] == 255 && abs(l[1] - 128) <= 1 && abs(l[2] - 64) <= 1 &&
             abs(r[0] - 128) <= 1 && abs(r[1] - 64) <= 1 && abs(r[2] - 32) <= 1;
    ID3D11DeviceContext_Unmap(ctx, (ID3D11Resource *)staging, 0);
    printf("%s\n", ok ? "PASS shaders ran and pixels are correct" : "FAIL wrong pixels");
    fflush(stdout);
    return ok ? 0 : 2;
}
