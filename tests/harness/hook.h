/* Interface between hook.c (patching, timing, saving) and the capture_*.c files
 * (one per DirectX family). */
#ifndef BMA_HOOK_H
#define BMA_HOOK_H

#include "common.h"

/* A DLL export to replace. `original` receives the real function before the
 * hook can run. Tables end with a zeroed entry. */
typedef struct {
    const wchar_t *dll;
    const char *name;
    void *hook;
    void **original;
    void *patched; /* what GetProcAddress returns once we've patched it */
} bma_export;

extern bma_export bma_d3d8_exports[], bma_d3d9_exports[], bma_dxgi_exports[];

/* Replaces one COM method in an object's vtable, once per vtable. */
#define BMA_PATCH(object, method, hook) bma_patch_method((void *)&(object)->lpVtbl->method, (void *)(hook))
/* The method that BMA_PATCH replaced for this object. */
#define BMA_ORIGINAL(object, method, hook)                                     \
    ((__typeof__((object)->lpVtbl->method))bma_original((void *)&(object)->lpVtbl->method, (void *)(hook)))
void bma_patch_method(void *slot, void *hook);
void *bma_original(void *slot, void *hook);

/* Wraps one Present call. If `capture` is set, save the back buffer before
 * calling the original. */
typedef struct {
    int outermost;
    int capture;
    char label[32];
} bma_present;
void bma_present_begin(bma_present *p, const char *api);
void bma_present_end(bma_present *p);

typedef enum {
    BMA_UNKNOWN,
    BMA_BGRX8,
    BMA_RGBX8,
    BMA_RGB565,
    BMA_XRGB1555,
    BMA_RGB10A2, /* red in the low bits */
    BMA_BGR10A2, /* blue in the low bits */
    BMA_RGBA16F
} bma_pixels;

void bma_save_frame(const bma_present *p, const char *api, const void *data, int pitch, int width,
                    int height, bma_pixels format);
void bma_capture_failed(const bma_present *p, const char *api, const char *step, HRESULT hr);
void bma_add_key(const char *text);
int bma_has_keys(void);
ULONGLONG bma_next_key(void);
void bma_press_keys(const wchar_t *session, HWND window);
void bma_silence(const wchar_t *session);
int bma_bring_to_front(HWND window);
void bma_add_pad(const char *text);
int bma_pad_waits(void);
void bma_replace_xinput(const wchar_t *folder);
ULONGLONG bma_elapsed(void); /* milliseconds since the start */
ULONGLONG bma_clock(void);   /* the same, but see --longest-frame */
void bma_report_swapchain(const char *api, int width, int height, int format, int windowed);

#endif
