# Feasibility results

Tested on 2026-12-21 on a Mac mini (Apple M6, 32 GB) running macOS 27.3, using Wine 11.23 (Gcenx's x86_64 build under Rosetta 2) and DXMT 0.81.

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

## What this does not show

Each graphics test draws one triangle off screen and checks two pixels. Nothing here covers performance, windows and full screen, sound, input, video playback, or any real game.

## Reproduce

```sh
engine=$(tools/fetch-prebuilt-engine.sh)
tests/run-probes.sh "$engine"
```

This covers the passing rows. For the failing rows, use an engine without the DXMT files and set `WINE_D3D_CONFIG` to `renderer=gl` or `renderer=vulkan`.
