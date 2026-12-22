/* Checks that a program can quit while its shaders are still being compiled.
 *
 * The first time a program draws with a shader, DXMT translates it and Metal compiles it in
 * other threads. DXMT 0.81 freed the shaders while those threads still used them, so a program
 * that quit right after a draw could crash, or hang and stay in the Mac's memory.
 *
 * The probe starts itself several times. Each child draws with shaders that nobody has seen
 * before, so no cache has them, and quits at once. Opens no window.
 */
#define COBJMACROS
#define INITGUID
#include <windows.h>
#include <d3d11.h>
#include <d3dcompiler.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define SHADERS 24
#define ROUNDS 4
#define SECONDS 30

static const char vertex[] =
    "float4 main(uint id : SV_VertexID) : SV_Position {\n"
    "  float2 u = float2((id << 1) & 2, id & 2);\n"
    "  return float4(u * float2(2, -2) + float2(-1, 1), 0, 1);\n"
    "}\n";

/* The numbers make each shader new. The loop gives the compilers something to do. */
static const char pixel[] =
    "float4 main(float4 p : SV_Position) : SV_Target {\n"
    "  float4 c = p * %u.%u;\n"
    "  [unroll] for (int i = 0; i < 24; i++) c = sin(c.yzwx * %u.5 + i) * cos(c.wxyz + p.yxyx) + frac(c.zwxy * i);\n"
    "  return c;\n"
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

static HRESULT create(ID3D11Device **dev, ID3D11DeviceContext **ctx)
{
    return D3D11CreateDevice(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0, NULL, 0, D3D11_SDK_VERSION, dev, NULL, ctx);
}

/* Draws once with each new shader and doesn't wait for anything. */
static int draw(const char *how, unsigned seed)
{
    ID3D11Device *dev;
    ID3D11DeviceContext *ctx;
    ID3DBlob *code, *errors;
    ID3D11VertexShader *vs;
    ID3D11PixelShader *ps[SHADERS];
    ID3D11Texture2D *texture;
    ID3D11RenderTargetView *view;
    D3D11_TEXTURE2D_DESC desc = {64, 64, 1, 1, DXGI_FORMAT_R8G8B8A8_UNORM, {1, 0},
                                 D3D11_USAGE_DEFAULT, D3D11_BIND_RENDER_TARGET, 0, 0};
    D3D11_VIEWPORT viewport = {0, 0, 64, 64, 0, 1};
    char source[1024];
    int i;

    CHECK("D3D11CreateDevice", create(&dev, &ctx));
    CHECK("compile vs", D3DCompile(vertex, sizeof vertex - 1, NULL, NULL, NULL, "main", "vs_4_0", 0, 0, &code, &errors));
    CHECK("CreateVertexShader", ID3D11Device_CreateVertexShader(dev, ID3D10Blob_GetBufferPointer(code),
                                                                ID3D10Blob_GetBufferSize(code), NULL, &vs));
    for (i = 0; i < SHADERS; i++) {
        int length = snprintf(source, sizeof source, pixel, i + 1, seed, i + 2);
        CHECK("compile ps", D3DCompile(source, length, NULL, NULL, NULL, "main", "ps_4_0", 0, 0, &code, &errors));
        CHECK("CreatePixelShader", ID3D11Device_CreatePixelShader(dev, ID3D10Blob_GetBufferPointer(code),
                                                                  ID3D10Blob_GetBufferSize(code), NULL, &ps[i]));
        ID3D10Blob_Release(code);
    }
    CHECK("CreateTexture2D", ID3D11Device_CreateTexture2D(dev, &desc, NULL, &texture));
    CHECK("CreateRenderTargetView", ID3D11Device_CreateRenderTargetView(dev, (ID3D11Resource *)texture, NULL, &view));

    ID3D11DeviceContext_OMSetRenderTargets(ctx, 1, &view, NULL);
    ID3D11DeviceContext_RSSetViewports(ctx, 1, &viewport);
    ID3D11DeviceContext_IASetPrimitiveTopology(ctx, D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
    ID3D11DeviceContext_VSSetShader(ctx, vs, NULL, 0);
    for (i = 0; i < SHADERS; i++) {
        ID3D11DeviceContext_PSSetShader(ctx, ps[i], NULL, 0);
        ID3D11DeviceContext_Draw(ctx, 3, 0);
    }
    ID3D11DeviceContext_Flush(ctx);

    if (!strcmp(how, "releases")) {
        ID3D11DeviceContext_ClearState(ctx);
        for (i = 0; i < SHADERS; i++) ID3D11PixelShader_Release(ps[i]);
        ID3D11VertexShader_Release(vs);
        ID3D11RenderTargetView_Release(view);
        ID3D11Texture2D_Release(texture);
        ID3D11DeviceContext_Release(ctx);
        ID3D11Device_Release(dev);
    }
    return 0;
}

/* A device starts threads that compile. Releasing it at once has to end them. */
static int devices(void)
{
    ID3D11Device *dev;
    ID3D11DeviceContext *ctx;
    int i;

    for (i = 0; i < 100; i++) {
        CHECK("D3D11CreateDevice", create(&dev, &ctx));
        ID3D11DeviceContext_Release(ctx);
        ID3D11Device_Release(dev);
    }
    return 0;
}

int main(int argc, char **argv)
{
    static const char *const ways[] = {"releases", "exits", "devices"};
    char path[MAX_PATH], command[MAX_PATH + 64];
    unsigned way, round, failed = 0;

    if (argc == 3) return strcmp(argv[1], "devices") ? draw(argv[1], atoi(argv[2])) : devices();

    GetModuleFileNameA(NULL, path, sizeof path);
    for (way = 0; way < 3; way++) {
        for (round = 0; round < ROUNDS; round++) {
            STARTUPINFOA startup = {sizeof startup};
            PROCESS_INFORMATION child;
            DWORD status = 1;
            LARGE_INTEGER count;

            QueryPerformanceCounter(&count);
            snprintf(command, sizeof command, "\"%s\" %s %u", path, ways[way], (unsigned)(count.QuadPart % 1000000000));
            if (!CreateProcessA(path, command, NULL, NULL, FALSE, 0, NULL, NULL, &startup, &child)) {
                printf("FAIL CreateProcess: error %lu\n", GetLastError());
                return 1;
            }
            if (WaitForSingleObject(child.hProcess, SECONDS * 1000)) {
                printf("FAIL %s, round %u: still there after %d seconds\n", ways[way], round, SECONDS);
                TerminateProcess(child.hProcess, 1);
                failed++;
            } else if (!GetExitCodeProcess(child.hProcess, &status) || status) {
                printf("FAIL %s, round %u: ended with 0x%08lx\n", ways[way], round, status);
                failed++;
            }
            fflush(stdout);
            CloseHandle(child.hThread);
            CloseHandle(child.hProcess);
            if (status) break; /* one failure is enough, and a hang takes long */
        }
    }
    if (!failed) printf("PASS every program quit\n");
    return failed != 0;
}
