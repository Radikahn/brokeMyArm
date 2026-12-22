# Building the engine

An engine is Wine plus the graphics methods it can use, in one directory that can be moved anywhere. This builds one from the source in `third_party/`:

```sh
brew install bison meson ninja cmake pkgconf gettext
engine/build.sh
```

The last line of output is the engine's directory: `$BMA_CACHE/engines/local-wine-<version>-dxmt-<version>-<hash>`. Test it with:

```sh
tools/test-turn tests/run-probes.sh "$engine"         # drawing and the sandbox
tools/test-turn engine/window-test/run.sh "$engine"   # what a Direct3D 11 window shows on screen
```

The window test loads a small library into Wine that reads back the picture macOS shows for the program's own window, which needs no permission. It covers resizing, moving, GDI drawing over the picture, several swap chains on one window, and child windows. The display has to be on. If it's off, the test says so and exits with 75.

You need Xcode, but not its Metal toolchain: the script gets the version it wants through `xcodebuild` and runs it from the cache.

### What it changes outside `$BMA_CACHE`

- **Apple's Metal toolchain gets installed for the whole Mac** the first time you build with an empty cache, because `xcodebuild` can't download it without installing it. The build doesn't use that copy and doesn't remove it. If you didn't have it before, `xcodebuild -deleteComponent metalToolchain` takes it off again. Later builds use the cached copy and install nothing.
- Apple's compiler keeps some files in its own cache under `/var/folders`, and Git stores your uncommitted edits as unused objects in this repo. Both clean up after themselves.

## What it does

1. Downloads the compilers and libraries listed in `pins.sh`, checks their SHA-256, and builds the ones that come as source (`deps.sh`). Each goes in its own directory under `$BMA_CACHE/deps`, once, for all worktrees.
2. Builds Wine for x86_64 macOS with 32-bit and 64-bit Windows support, then DXMT against that Wine. The compilers run natively. The tools Wine builds for itself run under Rosetta.
3. Assembles the engine, checks it with `check-engine.sh`, and moves it into place.

It runs with low priority and 6 parallel jobs. Set `BMA_JOBS` to change that.

## Changing Wine or DXMT

Edit the source in `third_party/` and run `engine/build.sh` again. It rebuilds only what your change affects. The hash in the engine's name covers `third_party/` and the build scripts, including uncommitted edits, so every change gives you a new engine next to the old one. Delete the ones you no longer need.

Build trees are in `$BMA_CACHE/build/engine-<hash>`, one per worktree. A new worktree compiles Wine from scratch the first time. To compile one DLL without assembling an engine:

```sh
PATH=$build/tools:$PATH:$mingw/bin make -C $build/wine dlls/d3d9/i386-windows/d3d9.dll
```

`BMA_WINE_CFLAGS="-g -O2" engine/build.sh` gives you debug symbols. It recompiles all of Wine.

Keep each change to upstream code in its own commit and say which game or problem it's for. To update Wine or DXMT, import the new version as one unmodified commit, then reapply our changes.

## `engine.json`

Every engine has this file at its root, next to `bin/`:

```json
{
  "manifestVersion": 1,
  "built": "2026-12-21T22:58:03Z",
  "components": { "wine": "12.0-rc3", "dxmt": "0.81" },
  "hostArchitecture": "x86_64",
  "windowsArchitectures": ["i386", "x86_64"],
  "graphicsMethods": ["dxmt", "wine"],
  "fixes": ["wow64-mode-switch"],
  "features": ["browser-arguments"]
}
```

| Key | Meaning |
|---|---|
| `manifestVersion` | Goes up only when a change would break programs that read the file |
| `built` | When the engine was put together, in UTC. Use it to find the newest engine |
| `components` | Versions of what is inside. `wine` is always there; other names may be |
| `hostArchitecture` | What the Mac side is compiled for. `x86_64` needs Rosetta |
| `windowsArchitectures` | Windows programs it can run |
| `graphicsMethods` | `dxmt`, `wine` (built-in, OpenGL), `dxvk` or `d3dmetal` |
| `fixes` | Known problems that this engine avoids, listed below. Without this key, it avoids none of them |
| `features` | What this engine can do that other Wine builds can't, listed below. Without this key, it has none of them |

Ignore keys, component names, method names, fixes and features you don't know.

In this engine, DXMT's `d3d10core`, `d3d11` and `dxgi` DLLs replace Wine's. So `wine` covers DirectX 1–9 only.

| Fix | Without it |
|---|---|
| `wow64-mode-switch` | 32-bit programs can crash or hang at random. See [docs/feasibility.md](../docs/feasibility.md#32-bit-programs-can-crash-at-random) |

| Feature | What it does |
|---|---|
| `browser-arguments` | Adds switches to a program's command line when it starts, from the text value `BrowserArguments` in `HKEY_CURRENT_USER\Software\Wine\AppDefaults\program.exe`. It leaves out processes that have a `--type`, which are Chromium's own helpers. Launchers need this. See [docs/launchers.md](../docs/launchers.md#the-biggest-obstacle-the-window-stays-black) |

Both lists are written in `build.sh`, so change them together with the code they name.

## What is inside

| Library | Used for | Built from source |
|---|---|---|
| FreeType | Text | Yes |
| GnuTLS, with Nettle, GMP and libtasn1 linked in | HTTPS | Yes |
| SDL 2 | Controllers | Yes |
| libinotify-kqueue | Telling programs when files change | Yes |
| MoltenVK | Vulkan | No, official release |
| GStreamer, with FFmpeg | Video and audio files | No, official release, only the parts games need |
| Wine Mono and Gecko | .NET programs and embedded web pages | No, official release |
