# Plan

## Goal

Play Need for Speed: Most Wanted (2012) on an Apple silicon Mac, then mod it. The way there is an open source app that does what CrossOver does: install Windows programs into isolated environments ("bottles"), run them with sensible settings, and let people change those settings per game.

For now the only user is the repo owner. It becomes a public open source project later.

## How a game runs

1. **Wine** loads the Windows program and implements the Windows system on top of macOS.
2. A **graphics method** turns the game's DirectX calls into Metal.
3. A **CPU translator** runs the game's x86 code on the Mac's ARM processor.

Both current test games are 32-bit. macOS can't run 32-bit processes, so Wine runs them inside a 64-bit process (its "new WoW64" mode). Every engine we build must include it.

### Engines (Wine plus CPU translation)

| Engine | Status | Notes |
|---|---|---|
| Intel Wine under Rosetta 2 | Works today, build this first | Apple limits Rosetta to certain older games after macOS 27, so this engine has an end date |
| ARM64 Wine with FEX | Later stage | Wine 11.23 added ARM64 macOS support. It needs macOS 27, the `com.apple.developer.cross-architecture-support` entitlement and a provisioning profile from Apple |

### Graphics methods

People can pick a method for each game. The app chooses a default and offers only methods that support the program's bitness and DirectX version.

| Method | 32-bit | 64-bit | DirectX | Status |
|---|---|---|---|---|
| DXMT | Yes | Yes | 10–11 | Runs Most Wanted at about 60 FPS. Needs a patched Wine to draw in a window. Default for DirectX 10 and 11 |
| Wine built-in, OpenGL | Yes | Yes | 1–9 | Proven for DirectX 8. Default for DirectX 9 and older |
| DXVK with MoltenVK | Yes | Yes | 8–11 | Not tested |
| Apple D3DMetal | No | Yes | 10–12 | Not tested. People import their own copy from Apple's Game Porting Toolkit |

## Repo layout

| Directory | Contents |
|---|---|
| `app/` | The macOS app (SwiftUI) |
| `core/` | Swift package: bottles, engines, methods, launching, logs, and the `bma` command-line tool |
| `engine/` | Scripts that build engines and graphics methods from `third_party/` |
| `third_party/` | Upstream source we build, such as Wine and DXMT |
| `recipes/` | Per-game settings and notes |
| `tests/` | Test programs and the game test harness |
| `tools/` | Developer scripts, including the sandbox |

Directories appear when they have something in them.

## Decisions

- **Upstream Wine 12, not CodeWeavers' tree.** It's the cleanest base and already has ARM64 macOS support. CodeWeavers' LGPL source has macOS performance work (msync) and launcher fixes that upstream lacks. If a game needs one, port that patch in its own commit and say which game it fixes.
- **Our Wine needs a patch for DXMT.** Upstream Wine doesn't give DXMT a view to draw in, so without a patch DirectX 10 and 11 games can't show a picture through it. The fix DXMT's author prefers isn't merged in either project. See [feasibility.md](feasibility.md).
- **Third-party source is vendored in the repo.** Each import is one commit that matches the upstream release exactly, and our changes follow in separate commits. That keeps our changes reviewable and works with Git worktrees, which submodules don't do well.
- **Swift and SwiftUI for the app and core.** The app is Mac-only and needs native windows, game controllers and process control.
- **D3DMetal stays out of the repo.** It's closed source, and its licence limits use to developing, testing or evaluating games. Apple's open source `game-porting-toolkit` repo has Metal debugging skills that are useful for our own work.
- **Programs run in a sandbox** with no network and no access to personal files, unless the person gives a bottle more. There are three levels: the sandbox, the sandbox with internet, and no sandbox. Launchers and online games need at least the second. No real launcher has been tried in it yet, so launchers still get no sandbox unless the person chooses it.
- **Builds and tests run locally.** No hosted or self-hosted CI for now.
- **Licence for our own code: not chosen yet.** Decide before the repo goes public. Wine and DXMT are LGPL 2.1 or later.

## Stages

**Phase one, the foundation,** ended on 22 December 2026:

1. **Most Wanted from the terminal.** It installs, plays with sound and an Xbox controller, and keeps its saves.
2. **Engine from source.** `engine/build.sh` builds Wine and DXMT from `third_party/`, with our fix for the random 32-bit crash.
3. **Core and tests.** `bma` creates bottles and runs programs with a chosen method. `tools/game-test` takes pictures and counts frames with nobody watching.
4. **App.** It installs games or adds installed ones, plays them, and changes their settings.

**Phase two:**

5. **Launchers.** Steam, the EA app, GOG Galaxy, the Epic Games Launcher, Ubisoft Connect and Battle.net, with games installed anywhere on the Mac.
6. **MCP server.** An assistant such as Claude can set up, start and debug everything the app can.
7. **Windows and logs.** Game windows that can be resized or fill the screen, and the logs of everything that runs.

**Later:**

8. **Mods for Most Wanted.** This is what the owner wants to do with it. Files that replace the game's own, DLLs such as an ASI loader's `dinput8.dll`, a clean copy to go back to, and mod tools in the game's bottle.
9. **Breadth.** DXVK, D3DMetal import, Silent Hill 2, a 64-bit game, packaged builds.
10. **ARM64 engine,** before macOS 28.

### Left over from phase one

- Nobody has clicked through the app: menus, shortcuts, dialogs, drag and drop and VoiceOver are untested.
- No real installer or launcher has been run through the app or `bma`, only small test installers of our own.
- The app can't rename or duplicate a bottle, and deletes one only together with the last game in it. `bma` can do all three.
- Most Wanted's speed in a race and in windows of other sizes hasn't been measured.
- `engine/window-test` hasn't run on the final engine with the display on. It passed on a build of the same source.
- `tools/game-test` doesn't measure speed over time, send input, record sound or test full screen.
- Under `tools/game-test`, a program in a Wine desktop starts about 10 seconds late, because the harness waits for a signal that comes too late. Keys sent into Wine during such a run with the screen locked didn't reach the game, and we don't know why.

### Before the repo goes public

- Choose a licence for our own code.
- Take the builder's user name out of the engine's binaries. It's in the source paths in their log messages.
- Delete NVIDIA's `nvapi.lib` and `nvapi64.lib` from `third_party/dxmt/external/nvapi`. They're compiled files, which we don't want here, and our build doesn't use them.
- Decide whether the Most Wanted recipe stays. It unpacks one particular installer, which isn't the official one.

## Known risks

- **32-bit crashes.** A Rosetta bug made 32-bit programs crash at random. Our Wine source works around it; the ready-made engines and source builds from before the change still have it. See [feasibility.md](feasibility.md).
- **Speed.** One public report has Most Wanted at a locked 60 FPS in CrossOver on an M4, with DXMT 20–30% slower than the other renderer tried. That setup also used msync, which upstream Wine doesn't have.
- **Rosetta.** The Rosetta engine may stop working on macOS 28.
