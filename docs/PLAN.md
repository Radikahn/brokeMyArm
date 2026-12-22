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
| Wine built-in, OpenGL | Yes | Yes | 1–9 | Draws DirectX 8 correctly, but 32-bit programs can crash at random. Default for DirectX 9 and older |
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
- **Untrusted programs run in a sandbox** with no network and no access to personal files.
- **Builds and tests run locally.** No hosted or self-hosted CI for now.
- **Licence for our own code: not chosen yet.** Decide before the repo goes public. Wine and DXMT are LGPL 2.1 or later.

## Stages

Stages 1 to 3 can run side by side.

1. **Most Wanted from the terminal.** Done when the game installs, reaches a race and is playable, on any engine that can draw it. Playable since 21 December 2026 on the ready-made Wine 8.16 engine. Still open: sound that repeats, and frame rates in a race.
2. **Engine from source.** Done when Wine and DXMT build from `third_party/` with one command, and the result passes `tests/run-probes.sh` and draws DirectX 11 in a window.
3. **Core and tests.** Done when `bma` can create a bottle and run a program with a chosen method, and game tests report a picture and frame rate without anyone watching.
4. **App.** Done when someone can create a bottle, install a game, pick a method and play it without the terminal.
5. **Breadth.** DXVK, D3DMetal import, Silent Hill 2, a 64-bit game, packaged builds.
6. **ARM64 engine and modding.** Native engine before macOS 28. DLL overrides, bottle snapshots, and running mod tools in the same bottle as the game.

## Known risks

- **32-bit crashes.** 32-bit programs can crash at random on the engines we have, and both current test games are 32-bit. See [feasibility.md](feasibility.md). A fix comes before anything in stage 5.
- **Speed.** One public report has Most Wanted at a locked 60 FPS in CrossOver on an M4, with DXMT 20–30% slower than the other renderer tried. That setup also used msync, which upstream Wine doesn't have.
- **Sound.** The same report says the game repeats sounds unless "Reverberation" is turned off in its audio settings.
- **Rosetta.** The Rosetta engine may stop working on macOS 28.
