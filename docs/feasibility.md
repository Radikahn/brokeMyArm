# Feasibility results

Tested on 2026-12-21 on a Mac mini (Apple M6, 32 GB) running macOS 27.3. Unless a row names another engine, tests used Wine 11.23 (Gcenx's x86_64 build under Rosetta 2) and DXMT 0.81, which is what `tools/fetch-prebuilt-engine.sh` installs.

## Drawing off screen

| Test program | Graphics method | Result |
|---|---|---|
| 32-bit DirectX 11 | DXMT | Pass, feature level 11_1 |
| 64-bit DirectX 11 | DXMT | Pass, feature level 11_1 |
| 32-bit DirectX 8 | Wine built-in, OpenGL | Pass |
| 32-bit DirectX 8 | Wine built-in, Vulkan | Fails: exits with code 3 before drawing |
| 32-bit DirectX 11 | Wine built-in, OpenGL | Fails: `D3D11CreateDevice` returns 0x80004005 |
| 32-bit DirectX 11 | Wine built-in, Vulkan | Fails: `D3D11CreateDevice` returns 0x80004005 |
| 64-bit DirectX 11 | Wine built-in, default | Fails: `D3D11CreateDevice` returns 0x80004005 |

DXMT also reports support for the BC1, BC3, BC5 and BC7 texture formats, D24S8 depth and R11G11B10 render targets, in both 32-bit and 64-bit programs.

The passing tests give the same result inside `tools/sandbox/sandboxed-wine`. The sandbox blocks reading, listing and writing the user's files, and connecting to the network.

## Drawing in a window

| Test program | Engine, with DXMT 0.81 | Result |
|---|---|---|
| 32-bit and 64-bit DirectX 11 | Wine 11.23 (Gcenx) | Fails: `Failed to create metal view` |
| 32-bit and 64-bit DirectX 11 | Wine 8.16 (3Shain, DXMT's author) | Pass: presented about 350 frames in 3 seconds |

**DirectX 10 and 11 games can't show a picture through DXMT on the Wine 11.23 engine.** DXMT needs Wine's Mac driver to give it a view to draw in, and upstream Wine doesn't offer one. Engines we build from source need a Wine patch for this.

The Wine 8.16 engine is only a stopgap for DirectX 10 and 11: **32-bit DirectX 8 and 9 programs crash at startup on it.** 64-bit DirectX 9 runs.

To check whether an engine supports it, look for the text `macdrv_functions` in `lib/wine/x86_64-unix/winemac.so`.

## What this does not show

- Each off-screen test draws one triangle and checks two pixels.
- The window tests only show that frames were presented. Nobody has checked the picture on the screen itself, because our tools aren't allowed to record it.
- Nothing here covers game performance, full screen, sound, input, video playback, or any real game.

## Reproduce

```sh
engine=$(tools/fetch-prebuilt-engine.sh)
tests/run-probes.sh "$engine"
```

This covers the passing off-screen rows and the window tests; the ones that fail on Wine 11.23 print as `KNOWN`. For the Wine 8.16 rows, pass `wine-8.16-3shain` to the fetch script. For the failing off-screen rows, use an engine without the DXMT files and set `WINE_D3D_CONFIG` to `renderer=gl` or `renderer=vulkan`.
