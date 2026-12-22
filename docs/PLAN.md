# Plan

## Goal

Play Need for Speed: Most Wanted (2012) on an Apple silicon Mac, then mod it. The way there is an open source app that does what CrossOver does: install Windows programs into isolated environments ("bottles"), run them with sensible settings, and let people change those settings per game.

For now the only user is the repo owner. It becomes a public open source project later.

## How a game runs

1. **Wine** loads the Windows program and implements the Windows system on top of macOS.
2. A **graphics method** turns the game's DirectX calls into Metal.
3. A **CPU translator** runs the game's x86 code on the Mac's ARM processor.

Our first two test games are 32-bit. macOS can't run 32-bit processes, so Wine runs them inside a 64-bit process (its "new WoW64" mode). Every engine we build must include it.

### Engines (Wine plus CPU translation)

| Engine | Status | Notes |
|---|---|---|
| Intel Wine under Rosetta 2 | Works today, build this first | Apple limits Rosetta to certain older games after macOS 27, so this engine has an end date |
| ARM64 Wine with FEX | Later stage | Wine 11.23 added ARM64 macOS support. It needs macOS 27, the `com.apple.developer.cross-architecture-support` entitlement and a provisioning profile from Apple |

### Graphics methods

People can pick a method for each game. The app chooses a default and offers only methods that support the program's bitness and DirectX version.

| Method | 32-bit | 64-bit | DirectX | Status |
|---|---|---|---|---|
| DXMT | Yes | Yes | 10–11 | Runs Most Wanted (32-bit) at about 60 FPS and Hot Pursuit Remastered (64-bit). Needs a patched Wine to draw in a window. Default for DirectX 10 and 11 |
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
- **Programs run in a sandbox** with no network and no access to personal files, unless the person gives a bottle more. There are three levels: the sandbox, the sandbox with internet, and no sandbox. Launchers and online games need at least the second. Steam and the EA app work in it, so launchers get that one unless the person chooses none.
- **Builds and tests run locally.** No hosted or self-hosted CI for now.
- **Licence for our own code: not chosen yet.** Decide before the repo goes public. Wine and DXMT are LGPL 2.1 or later.

## Stages

**Phase one, the foundation,** ended on 22 December 2026:

1. **Most Wanted from the terminal.** It installs, plays with sound and an Xbox controller, and keeps its saves.
2. **Engine from source.** `engine/build.sh` builds Wine and DXMT from `third_party/`, with our fix for the random 32-bit crash.
3. **Core and tests.** `bma` creates bottles and runs programs with a chosen method. `tools/game-test` takes pictures and counts frames with nobody watching.
4. **App.** It installs games or adds installed ones, plays them, and changes their settings.

**Phase two, launchers and assistants,** ended the same day. It was built in the early hours, with the display off. The owner tried it in the morning, and what they found is fixed. What only a person can check, and nobody has yet, is listed [below](#what-to-check-in-person).

5. **Launchers.** Steam, the EA app, GOG Galaxy, the Epic Games Launcher, Ubisoft Connect and Battle.net, with games installed anywhere on the Mac. The owner installed the real Steam and EA app the same morning, signed in and played a game from each. The other four have only been tested with a pretend launcher.
6. **MCP server.** An assistant such as Claude can set up, start and debug everything the app can.
7. **Windows and logs.** Game windows that can be resized or fill the screen, and the logs of everything that runs.

It also added games on any disk and moving them, what takes space, snapshots, engines installed from the app, and help.

**Phase three, speed and polish,** started the same afternoon. Most Wanted and Hot Pursuit Remastered should run at a steady 60 frames a second at 1920 × 1080, without freezes and with the right sound. What runs beside them should take as little from the Mac as possible.

8. **Measuring.** A tool that records every frame on a quiet Mac, and a page that says how fast the two games are.
9. **Shorter waits.** CrossOver's msync in our Wine, so that threads don't ask Wine's server each time they wait for each other.
10. **No freezes** when a game shows something for the first time.
11. **A trial of an ARM64 engine.** Mach9, a finished Wine without Rosetta, against ours. People can choose it if it's clearly better.
12. **The Mac's side and the app.** Frames at even distances, launchers that step back while a game runs, and an answer to "how well did it run?".

A change that brings nothing we can measure is taken out again.

**Later:**

13. **Mods for Most Wanted.** This is what the owner wants to do with it. Files that replace the game's own, DLLs such as an ASI loader's `dinput8.dll`, and mod tools in the game's bottle. Snapshots already are the way back.
14. **More with launchers.** A button that gives a launcher a game that is already on the Mac, which takes [commands](launchers.md#a-game-that-is-already-on-the-mac) so far. A try of GOG Galaxy, the Epic Games Launcher, Ubisoft Connect and Battle.net.
15. **Breadth.** DXVK, D3DMetal import, Silent Hill 2, packaged builds.
16. **An ARM64 engine of our own,** before macOS 28.

### Left over

Done since phase one:

- A test clicks through the whole app from the inside (`swift run --package-path app click-through`, see [app/README.md](../app/README.md)).
- Real installers made with common tools (7-Zip's `.exe` and `.msi`, and the setup programs of NSIS, Inno Setup and the WiX Toolset), an installer in Downloads and "let the game decide" are checked with a real engine by `core/installers-test.sh`.
- The app can create, rename, duplicate and delete bottles.
- A program in a Wine desktop under `tools/game-test` no longer waits for a signal that comes too late. The 10 second delay came and went, and we don't know what made it appear.

Still open:

- **Needs a person or the display:** see [What to check in person](#what-to-check-in-person).
- **GOG Galaxy, the Epic Games Launcher, Ubisoft Connect and Battle.net** haven't been tried. See [launchers.md](launchers.md#setting-one-up).
- **Most Wanted with Reverberation on** repeats its sounds, on Wine 8.16 and on our own engine. Its recipe turns the setting off. The sound that repeated in Hot Pursuit Remastered had another cause, which is fixed. This one may be the game's own reverberation taking too long under Rosetta. Nobody has measured it.
- **Hot Pursuit Remastered** crashes as it quits, each time at the same place and after it has saved, so nothing is lost.
- **`tools/game-test`** doesn't measure speed over time, send input, record sound or test full screen. Nobody has needed it enough to build it.
- **Keys sent into Wine** during a `tools/game-test` run with the screen locked didn't reach the game, and we don't know why.

Found by a second look at our changes to Wine and DXMT, and not fixed:

- **A swap chain on a window that can't be shown** (a message-only one) ends the program in DXMT, with `abort()`. DXMT did that before our changes, too.
- **A window made visible with `SetWindowLong` alone** after it was hidden keeps its Direct3D 11 picture hidden until it moves or is shown properly. This is only about child windows and what another process draws.
- **An exception in a thread at the moment when another thread suspends it** can end that thread, with "nested exception on signal stack" in the log. It takes thousands of both every second; programs that do only one of them were fine (`tests/avx-test.sh`). Wine 11.23 does the same.
- **A browser that draws through DirectComposition** would use a window of its own drawing process, and our engine can't show that. Wine has no DirectComposition, and the Chromium versions we tried (126 and 156) don't choose it.

### What to check in person

Do these with the display on, with the app from `app/build.sh` and an engine from `engine/build.sh`.

1. **Most Wanted's speed in a race.** In the app, turn on **Show frame rate** on the game's page, play, drive a race and note the frame rate in the overlay. Then quit, choose 1920 × 1080 as the window size and in the game's own settings, and repeat. Without the app: run `BMA_HUD=1 recipes/nfs-most-wanted-2012/play.sh`, drive a race and note the frame rate in the overlay. Then quit and repeat with `BMA_DESKTOP=1920x1080 BMA_HUD=1 recipes/nfs-most-wanted-2012/play.sh`.
2. **Game windows.** Resizing and full screen work with Most Wanted. What nobody has tried yet, such as the mouse in menus, is listed [in the engine's README](../engine/README.md#what-a-person-has-to-check).
3. **VoiceOver.** Open the app, press Command-F5 and go through the library, a game's page and Settings with Control-Option and the arrow keys. Every control should say what it is.
4. **Real clicks.** In the app, add a game by dragging its folder onto the window, and use the menus and their shortcuts. The owner has clicked through installing launchers and changing an engine.
5. **Keys with the screen locked.** This one is only needed if you want unattended tests that press keys: [recipes/nfs-most-wanted-2012](../recipes/nfs-most-wanted-2012/README.md) has `keys.sh`.
6. **The other four launchers:** follow [Setting one up](launchers.md#setting-one-up). Steam and the EA app work. Nobody has downloaded a game in the EA app yet, or chosen a folder on a network disk.
7. **Snapshots with a real game.** In the app, take one of Most Wanted (⋯, Snapshots…), change a setting in the game, go back, and check that the setting and the saved game are as before. With `bma` this worked on a copy of the game: a deleted saved game, a changed file and the engine came back, and the game ran.

### Before the repo goes public

Done: the builder's user name is no longer in the engine's binaries, and `engine/check-engine.sh` fails if it comes back (engines built earlier still have it). NVIDIA's `nvapi.lib` and `nvapi64.lib` are deleted from the tree; they're still in Git's history.

Still open:

- Choose a licence for our own code. It's the owner's decision.
- Decide whether the Most Wanted recipe stays. It unpacks one particular installer, which isn't the official one.
- Decide whether the history, which still has NVIDIA's two files, has to be rewritten.

## Known risks

- **32-bit crashes.** A Rosetta bug made 32-bit programs crash at random. Our Wine source works around it; the ready-made engines and source builds from before the change still have it. See [feasibility.md](feasibility.md).
- **Speed.** One public report has Most Wanted at a locked 60 FPS in CrossOver on an M4, with DXMT 20–30% slower than the other renderer tried. That setup also used msync, which upstream Wine doesn't have.
- **Rosetta.** The Rosetta engine may stop working on macOS 28.
