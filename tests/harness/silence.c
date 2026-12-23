/* Makes the program play silence, for tests. Unlike a prefix without a sound
 * driver, the program still has a sound device, so its sound code does all its
 * work.
 *
 * All of Wine's ways to play sound end in IAudioRenderClient, so mark each buffer
 * that goes through it as silent. The program's own volume (ISimpleAudioVolume)
 * doesn't help: Wine's driver for macOS tries to set the volume of the Mac's sound
 * device instead, which fails, and the program stays as loud as it was. */
#define COBJMACROS
#include "hook.h"
#include <initguid.h>
#include <mmdeviceapi.h>
#include <audioclient.h>

static HRESULT WINAPI hook_release(IAudioRenderClient *client, UINT32 frames, DWORD flags)
{
    return BMA_ORIGINAL(client, ReleaseBuffer, hook_release)(client, frames, flags | AUDCLNT_BUFFERFLAGS_SILENT);
}

/* Every client in this process has the same methods, so one of our own will do. */
static HRESULT patch(IMMDevice *device)
{
    IAudioClient *audio = NULL;
    IAudioRenderClient *render = NULL;
    WAVEFORMATEX *format = NULL;
    HRESULT hr = IMMDevice_Activate(device, &IID_IAudioClient, CLSCTX_ALL, NULL, (void **)&audio);
    if (FAILED(hr)) return hr;
    hr = IAudioClient_GetMixFormat(audio, &format);
    if (SUCCEEDED(hr)) hr = IAudioClient_Initialize(audio, AUDCLNT_SHAREMODE_SHARED, 0, 1000000, 0, format, NULL);
    if (SUCCEEDED(hr)) hr = IAudioClient_GetService(audio, &IID_IAudioRenderClient, (void **)&render);
    if (SUCCEEDED(hr)) {
        BMA_PATCH(render, ReleaseBuffer, hook_release);
        IAudioRenderClient_Release(render);
    }
    IAudioClient_Release(audio);
    return hr;
}

static DWORD WINAPI silence(void *session)
{
    /* Loaded only now, so that programs without sound don't get ole32 from us. */
    HMODULE ole32 = LoadLibraryW(L"ole32.dll");
    __typeof__(&CoInitializeEx) initialize = (void *)GetProcAddress(ole32, "CoInitializeEx");
    __typeof__(&CoCreateInstance) create = (void *)GetProcAddress(ole32, "CoCreateInstance");
    IMMDeviceEnumerator *enumerator = NULL;
    IMMDevice *device = NULL;
    initialize(NULL, COINIT_MULTITHREADED);
    HRESULT hr = create(&CLSID_MMDeviceEnumerator, NULL, CLSCTX_ALL, &IID_IMMDeviceEnumerator, (void **)&enumerator);
    if (SUCCEEDED(hr)) hr = IMMDeviceEnumerator_GetDefaultAudioEndpoint(enumerator, eRender, eConsole, &device);
    if (SUCCEEDED(hr)) hr = patch(device);
    bma_event(session, "{\"event\":\"silenced\",\"pid\":%lu,\"hr\":\"0x%08lx\"}",
              (unsigned long)GetCurrentProcessId(), (unsigned long)hr);
    /* Nothing here is released, so that COM isn't shut down under the program. */
    return 0;
}

/* Call this whenever a DLL was loaded. */
void bma_silence(const wchar_t *session)
{
    static LONG started;
    if (GetModuleHandleW(L"mmdevapi.dll") && !InterlockedExchange(&started, 1))
        CloseHandle(CreateThread(NULL, 0, silence, (void *)session, 0, NULL));
}
