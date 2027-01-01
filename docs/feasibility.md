# Feasibility results

Tested on 2026-12-21 on a Mac mini (Apple M6, 32 GB) running macOS 27.3. Unless a row names another engine, tests used Wine 11.23 (Gcenx's x86_64 build under Rosetta 2) and DXMT 0.81, which is what `tools/fetch-prebuilt-engine.sh` installs.

## Drawing off screen

| Test program | Graphics method | Result |
|---|---|---|
| 32-bit DirectX 11 | DXMT | Pass, feature level 11_1 |
| 64-bit DirectX 11 | DXMT | Pass, feature level 11_1 |
| 32-bit DirectX 8 | Wine built-in, OpenGL | Pass, but crashes at random on engines without our fix (see below) |
| 32-bit DirectX 8 | Wine built-in, Vulkan | Fails: exits with code 3 before drawing |
| 32-bit DirectX 11 | Wine built-in, OpenGL | Fails: `D3D11CreateDevice` returns 0x80004005 |
| 32-bit DirectX 11 | Wine built-in, Vulkan | Fails: `D3D11CreateDevice` returns 0x80004005 |
| 64-bit DirectX 11 | Wine built-in, default | Fails: `D3D11CreateDevice` returns 0x80004005 |

DXMT also reports support for the BC1, BC3, BC5 and BC7 texture formats, D24S8 depth and R11G11B10 render targets, in both 32-bit and 64-bit programs.

The passing tests give the same result inside `tools/sandbox/sandboxed-wine`. The sandbox blocks reading, listing and writing the user's files, and connecting to the network. It also holds against a program that makes macOS calls itself, past Wine: that can't reach the server of another Wine prefix, other programs, or their settings and temporary files (`tests/sandbox-breakout-test.sh`). It can still see which programs are running, with their arguments and environment variables.

## Drawing in a window

| Test program | Engine, with DXMT 0.81 | Result |
|---|---|---|
| 32-bit and 64-bit DirectX 11 | Wine 11.23 (Gcenx) | Fails: `Failed to create metal view` |
| 32-bit and 64-bit DirectX 11 | Wine 8.16 (3Shain, DXMT's author) | Pass: presented about 350 frames in 3 seconds |

**DirectX 10 and 11 games can't show a picture through DXMT on the Wine 11.23 engine.** DXMT needs Wine's Mac driver to give it a view to draw in, and upstream Wine doesn't offer one. Engines we build from source need a Wine patch for this.

The Wine 8.16 engine is only a stopgap for DirectX 10 and 11: **32-bit DirectX 8 and 9 programs crash at startup on it.** 64-bit DirectX 9 runs.

To check whether an engine supports it, look for the text `macdrv_functions` in `lib/wine/x86_64-unix/winemac.so`.

## 32-bit programs can crash at random

**The ready-made engines that others built have this problem. Our own don't, as long as `engine.json` lists the fix `wow64-mode-switch`.** It's a bug in Rosetta that Wine can avoid.

### Cause

Wine switches a 32-bit program into 64-bit code and back for every system call, in `wow64cpu.dll`. Upstream Wine makes both switches with far jumps. Under Rosetta 2, once any thread has written to memory that was already run as code, a far jump can reach the right address in the wrong mode. Then 64-bit code runs as 32-bit code, or the other way round, and the program crashes or hangs.

A Delphi program writes to such memory for every window it creates, so the Most Wanted installer crashes every time. A program is also at risk if it, or a library it uses, generates code while it runs. 64-bit programs don't make these switches.

The same bug looks different depending on where it strikes:

| On an engine without the fix | What happened |
|---|---|
| Bad read in `wow64cpu.dll`, at +0x1135 or +0x1239 on Wine 11.23 and at +0x1135 or +0x1245 on Wine 12.0-rc3 | 64-bit code ran as 32-bit code, on the way into Wine |
| `invalid frame`, then `Exception frame is not in stack limits` | 32-bit code ran as 64-bit code, on the way back. We traced two of these |
| The program hangs | The first kind, and then the exception handler faults forever. We traced one |
| `nested exception on signal stack` | Probably the first kind too: it leaves a stack pointer that Wine may not be able to write to. Not confirmed. There was another cause, for 64-bit programs as well: see `two-signals-at-once` [in the engine's README](../engine/README.md#enginejson) |

### Fix

`third_party/wine/dlls/wow64cpu/cpu.c` now makes both switches with far returns, which don't have the problem. To check any engine, run `tests/run-probes.sh`: without the fix, `wow64-switch-32` prints `FAIL`, or `KNOWN` on a ready-made engine.

We have to carry this change ourselves. [Wine bug 60034](https://bugs.winehq.org/show_bug.cgi?id=60034) is the same crash at the same address, and it was closed as not Wine's bug. CrossOver has avoided these jumps since at least version 23.0.0, from August 2023 ("CW HACK 20760": far calls in, far returns out).

The bug isn't new in macOS 27. The Wine report and its duplicates describe it on macOS 15.5, 26.2, 26.5.2 and 26.6.2, on M1 to M5 Macs. A comment there from October 2026 says "I believe it's fixed in recent versions", but we see it on macOS 27.3 with Wine 12.0-rc3.

### Evidence

**Without Wine.** `tests/rosetta/far_jump.c` is a small Mac program. A loop of 32-bit code calls a function in a writable page, writes to that page, and makes a round trip into 64-bit code.

| Round trip made with | One thread | A second thread does the rewriting |
|---|---|---|
| Far jumps | Fails on the second round trip, 4 runs of 4 | Fails within 2,100 round trips, 40 runs of 40 |
| Far returns | Passes, 4 of 4 | Passes 3 million round trips, 4 of 4 |

In a longer version that isn't in the repo, far calls and `iretq` passed too. Signals alone caused no failure: about 12,000 arrived during each run of 20 million round trips with far jumps.

**In Wine**, on the same engine with and without the fix:

| Test | Without | With |
|---|---|---|
| 32-bit DirectX 8 probe, Wine 12.0-rc3 built from source | 39 of 200 runs failed | 0 of 200 |
| 32-bit DirectX 8 probe, Wine 11.23 | 43 of 176 runs failed | 0 of 200 |
| `wow64-switch-32` probe | 6 of 6 failed | 0 of 6 |
| `vcl.c`, which imitates the installer's window code | 3 of 3 failed | 0 of 3 |
| Most Wanted installer | Crashed before it copied any files | Installed the game |

- The first 100 DirectX 8 runs on each engine shared the Mac with the runs on the other three. The second 100 also had 12 busy loops, one per core, except for the end of the unpatched Wine 11.23 runs, which we stopped early.
- With one run at a time the crash is rarer. Wine 12.0-rc3 failed 3 of 40 runs without the fix, and 0 of 40 with it.
- For Wine 11.23, the engine with the fix has the `wow64cpu.dll` from our Wine 12.0-rc3.
- The installer's last step downloads DirectX, which the sandbox blocks. We stopped it there.

**Cost.** In the Mac program, a round trip takes 21 to 24 ns with far jumps and 24 to 27 ns with far returns. A system call from a 32-bit program takes about 800 ns either way: at best 825 ns without the fix and 798 ns with it. The Mac was busy at the time, so these are rough.

### Still unexplained

- Why writing to old code breaks far jumps. We think Rosetta throws away its translation and rebuilds the jump for the wrong mode, but we can't see inside it.
- What rewrites code in the DirectX 8 test. Apple's OpenGL is the likely source.
- Why two test programs that look equivalent to `vcl.c` pass without the fix.
- Why CodeWeavers calls it a "SIGUSR1 race condition". We couldn't make it fail with signals alone.

## AVX

On macOS 27.3, Rosetta runs AVX, AVX2, FMA, F16C and BMI instructions, but tells a program that the processor has none of them. A game that checks first won't start, or says that the processor isn't supported. The environment variable `ROSETTA_ADVERTISE_AVX` = `1` in a bottle's settings makes Rosetta say so. The sandbox passes it on.

`tests/avx-test.sh` interrupts a 64-bit program with six threads in our engine, for three seconds each way:

| What interrupts it | Values lost |
|---|---|
| 237,799 exceptions | 0 |
| 39,457 suspends by another thread, which writes the registers back in a third of them | 0 |

Leave it off for 32-bit games. There, the upper halves of the registers get lost when another thread writes them back (4,817 wrong values in 39,099 suspends), though not with exceptions, or when it only reads them. Rosetta has no AVX-512. We haven't tried a real game that needs AVX.

## What this does not show

- Each off-screen test draws one triangle and checks two pixels.
- The window tests only show that frames were presented. Nobody has checked the picture on the screen itself, because our tools aren't allowed to record it.
- Nothing here covers game performance, full screen, sound, input, video playback, or any real game.

## Reproduce

```sh
engine=$(tools/fetch-prebuilt-engine.sh)
tests/run-probes.sh "$engine"
```

This covers the passing off-screen rows, the window tests and the `wow64-switch-32` probe; the ones that fail on Wine 11.23 print as `KNOWN`. For the Wine 8.16 rows, pass `wine-8.16-3shain` to the fetch script. For the failing off-screen rows, use an engine without the DXMT files and set `WINE_D3D_CONFIG` to `renderer=gl` or `renderer=vulkan`.

For the Rosetta bug on its own:

```sh
clang -arch x86_64 -O1 -Wl,-pagezero_size,0x1000 -o /tmp/far_jump tests/rosetta/far_jump.c
/tmp/far_jump jump      # FAIL ... 64-bit code, with the 32-bit selector
/tmp/far_jump return    # PASS
```
