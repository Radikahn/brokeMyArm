# Plan

## Goal

Play Need for Speed: Most Wanted (2012) on an Apple silicon Mac. The way there is an open source app that does what CrossOver does: install Windows programs into isolated environments ("bottles"), run them with sensible settings, and let people change those settings per game. Mods for the game are a project of their own.

The repo is public since December 2026, and its own code is [free software](../README.md#licence).

## How a game runs

1. **Wine** loads the Windows program and implements the Windows system on top of macOS.
2. A **graphics method** turns the game's DirectX calls into Metal.
3. A **CPU translator** runs the game's x86 code on the Mac's ARM processor.

Our first two test games are 32-bit. macOS can't run 32-bit processes, so Wine runs them inside a 64-bit process (its "new WoW64" mode). Every engine we build must include it.

### Engines (Wine plus CPU translation)

| Engine | Status | Notes |
|---|---|---|
| Intel Wine under Rosetta 2 | Works today, build this first | Apple limits Rosetta to certain older games after macOS 27, so this engine has an end date |
| ARM64 Wine with FEX | Later stage | Wine 11.23 added ARM64 macOS support. It needs macOS 27, the `com.apple.developer.cross-architecture-support` entitlement and a provisioning profile from Apple. We [tried a finished one](arm64-engine.md), Mach9 |

### Graphics methods

People can pick a method for each game. The app chooses a default and offers only methods that support the program's bitness and DirectX version.

| Method | 32-bit | 64-bit | DirectX | Status |
|---|---|---|---|---|
| DXMT | Yes | Yes | 10–11 | Runs Most Wanted (32-bit) at 60 FPS, the game's own limit, and Hot Pursuit Remastered (64-bit). Needs a patched Wine to draw in a window. Default for DirectX 10 and 11 |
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

- **Upstream Wine 12, not CodeWeavers' tree.** It's the cleanest base and already has ARM64 macOS support. CodeWeavers' LGPL source has macOS performance work and launcher fixes that upstream lacks. If a game needs one, port that patch in its own commit and say which game it fixes. msync, which makes waiting cheap, is in our Wine since phase three.
- **Our Wine needs a patch for DXMT.** Upstream Wine doesn't give DXMT a view to draw in, so without a patch DirectX 10 and 11 games can't show a picture through it. The fix DXMT's author prefers isn't merged in either project. See [feasibility.md](feasibility.md).
- **Third-party source is vendored in the repo.** Each import is one commit that matches the upstream release exactly, and our changes follow in separate commits. That keeps our changes reviewable and works with Git worktrees, which submodules don't do well.
- **Swift and SwiftUI for the app and core.** The app is Mac-only and needs native windows, game controllers and process control.
- **D3DMetal stays out of the repo.** It's closed source, and its licence limits use to developing, testing or evaluating games. Apple's open source `game-porting-toolkit` repo has Metal debugging skills that are useful for our own work.
- **Programs run in a sandbox** with no network and no access to personal files, unless the person gives a bottle more. There are three levels: the sandbox, the sandbox with internet, and no sandbox. Launchers and online games need at least the second. Steam and the EA app work in it, so launchers get that one unless the person chooses none.
- **GitHub builds and publishes the app** after each change on `main`, chosen by the owner on 25 December 2026. Installed copies [download it](../app/README.md#publishing). Engines and everything that needs a game or a screen are still built and tested on our own Mac.
- **No developer account with Apple.** Each Mac signs the app for itself, so macOS remembers what it may do. The price is the line for Terminal in the [README](../README.md#first-steps): macOS blocks an app without Apple's certificate if a browser downloaded it.
- **Our own code is under the GPL 3,** chosen by the owner on 25 December 2026: whoever passes on a changed version shares its source too. Wine and DXMT keep the LGPL 2.1 or later, and so does everything we change in them.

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

**Phase three, speed and polish,** started the same afternoon and ended on 23 December. Most Wanted now holds 60 frames a second at 1920 × 1080, which is the game's own limit. It had 31 to 41 before. [performance.md](performance.md) has the numbers.

8. **Measuring.** `tools/speed-test` plays scenes of Most Wanted and small programs with nobody watching, on a quiet Mac. It records every frame and compares engines.
9. **Shorter waits.** CrossOver's msync in our Wine, so that threads don't ask Wine's server each time they wait for each other. It's on by default, with a switch for each bottle.
10. **What held Most Wanted back.** Each frame waited for the one before it, and a third of the time of the game's first thread went into copying small pieces of memory. Both are fixed. [most-wanted-speed.md](most-wanted-speed.md) says how we found them. On its first drive with no shader stored, the longest frame takes 28 ms instead of 58.
11. **A trial of an ARM64 engine.** Mach9, a finished Wine without Rosetta, runs Most Wanted, and its Reverberation works there. The game holds the same 60 frames a second with about 30% less of the processor. But it can't show launchers, so ours stays, and the app doesn't offer it. See [arm64-engine.md](arm64-engine.md).
12. **The Mac's side and the app.** Games only see display rates that show 60 frames a second evenly. Launchers step back while a game is in front, and the display stays on while someone plays with a controller. In the app, **Measure Speed** says how a game ran and what held it back, and a game's frame rate can have a limit.

Hot Pursuit Remastered itself hasn't been measured, because it only starts through its launcher. A small program with threads like its own stands in for it.

**Since then:** BrokeMyArm [updates itself](../core/README.md#updates), from its menu, with `bma update` or through an assistant. Since version 0.5 it installs with one line on any Mac, and needs no Xcode.

**Later:**

13. **More with launchers.** A button that gives a launcher a game that is already on the Mac, which takes [commands](launchers.md#a-game-that-is-already-on-the-mac) so far. A try of GOG Galaxy, the Epic Games Launcher, Ubisoft Connect and Battle.net.
14. **Breadth.** DXVK, D3DMetal import, Silent Hill 2, packaged builds.
15. **An ARM64 engine of our own,** before macOS 28. [What it would take](arm64-engine.md#an-arm64-engine-of-our-own) starts with a permission from Apple.

**Mods for Most Wanted** aren't on this list: they've been a project of their own since 23 December 2026. What this app already has for them: DLLs that replace the game's own, such as an ASI loader's `dinput8.dll`, other programs in the game's bottle, and snapshots as the way back.

### Smaller fixes for later

What the owner wants to try later, one small fix at a time. Ask them before you start one. Smaller faults that we know of are under [Left over](#left-over).

- **Reverberation in Most Wanted, with [x87sidecar](https://github.com/athei/x87sidecar).** With Reverberation on, three quarters of the game's sound [repeats on our engine](arm64-engine.md#reverberation), so its recipe turns the setting off. We think the reason is old floating point code (x87), which Rosetta is slow at: 1,300 ns for one sample of a reverberation in a small program. Mach9 needs 23 ns, and the game's sound is right there. x87sidecar is a small helper that runs such code faster for programs in Rosetta. Nobody has tried it here.
  1. Ask the owner before the download. On 23 December 2026 they said: not now. It's version 1.9.1, `x87sidecar.tar.xz`, 182,240 bytes, SHA-256 `e18d1c2443f1440ae5a8e137dd0c85ec33e53506b67604675826094122106615`.
  2. Try it with the scene `x87-32` of `tools/speed-test`, and with Wine's own floating point tests, because it calculates less exactly than the original.
  3. Make it work in the sandbox, for one bottle and only while the game runs. Its way called `--cooperative` needs no password and no special rights, but Wine has to start it, so our Wine needs a change.
  4. Drive for ten minutes with Reverberation on and count the repeated sounds.
  5. Then make it a setting of each game, off by default, in the app, `bma` and the MCP server.

  The same kind of code is the next that could [hold the game's frames up](most-wanted-speed.md#what-is-left), so a race with many cars may gain from it too. The other way is to offer Mach9 as the engine of a single game.

### Left over

Done since phase one:

- A test clicks through the whole app from the inside (`swift run --package-path app click-through`, see [app/README.md](../app/README.md)).
- Real installers made with common tools (7-Zip's `.exe` and `.msi`, and the setup programs of NSIS, Inno Setup and the WiX Toolset), an installer in Downloads and "let the game decide" are checked with a real engine by `core/installers-test.sh`.
- The app can create, rename, duplicate and delete bottles.
- A program in a Wine desktop under `tools/game-test` no longer waits for a signal that comes too late. The 10 second delay came and went, and we don't know what made it appear.

Still open:

- **Needs a person or the display:** see [What to check in person](#what-to-check-in-person).
- **GOG Galaxy, the Epic Games Launcher, Ubisoft Connect and Battle.net** haven't been tried. See [launchers.md](launchers.md#setting-one-up).
- **An update brings a newer app, not a newer engine.** For that, build it with `engine/build.sh` and choose it for each bottle. To bring it with the same button:
  1. Know that there is one. An engine's name ends in a hash of `third_party/` and three scripts in `engine/`, which the updater could work out for `main` too.
  2. Get it. Best is to build it once and let each Mac download it, pinned by SHA-256 like the ready-made ones. `EngineInstaller` can do that. It takes a place to put engines, and a look at what the licences ask for when we hand out builds.
  3. Test it first: `tests/run-probes.sh` and the window tests.
  4. Ask which bottles should move. `ProgramRunner.changeEngine` moves one by way of a copy, and the old engine stays to go back to. It should never happen by itself.
- **Hot Pursuit Remastered** crashes as it quits, each time at the same place and after it has saved, so nothing is lost.
- **`tools/game-test`** doesn't record sound or test full screen. Nobody has needed it enough to build it.
- **Keys sent into Wine** during a `tools/game-test` run with the screen locked didn't reach the game, and we don't know why.

Found by a second look at our changes to Wine and DXMT, and not fixed:

- **A window made visible with `SetWindowLong` alone** after it was hidden keeps its Direct3D 11 picture hidden until it moves or is shown properly. This is only about child windows and what another process draws.
- **An exception in a thread at the moment when another thread suspends it** can end that thread, with "nested exception on signal stack" in the log. It takes thousands of both every second; programs that do only one of them were fine (`tests/avx-test.sh`). Wine 11.23 does the same.
- **`wineboot -k` crashes Wine's server** on every engine, the ready-made ones too. Nothing of ours uses it: BrokeMyArm stops a bottle with `wineserver -k`.
- **Fast sync** has two differences that nobody has met in a program. They're [in the engine's README](../engine/README.md#fast-sync).
- **Changing the display to an uneven rate while Wine runs** can make a game's return to the old mode fail, until the bottle's Wine server has started again.
- **DXMT waits for its shader workers when a program ends.** If one was killed at the wrong moment, the program could hang there. Nobody has seen it.
- **Names of sound devices that aren't connected** get one more pair of brackets in the bottle's registry at each start.
- **A browser that draws through DirectComposition** would use a window of its own drawing process, and our engine can't show that. Wine has no DirectComposition, and the Chromium versions we tried (126 and 156) don't choose it.

Not measured yet:

- **Launchers that start in the sandbox** ask macOS's log service about 9,400 times, and each request is refused. Does that make the start slower?
- **Building an engine** runs the compilers in Rosetta, because Wine's own tools are Intel programs. A native compiler could make it faster.

### What to check in person

Do these with the display on, with the app from `app/build.sh` and an engine from `engine/build.sh`.

1. **Most Wanted in a race with many cars.** Nobody has measured one: the test scenes only have the city's traffic. Set the window size and the game's own resolution to 1920 × 1080, press **Measure Speed** on the game's page, play, drive the race and quit. The page then says how it ran. `bma speed "NAME" --seconds 0` does the same.
2. **Game windows.** Resizing and full screen work with Most Wanted. What nobody has tried yet, such as the mouse in menus, is listed [in the engine's README](../engine/README.md#what-a-person-has-to-check).
3. **VoiceOver.** Open the app, press Command-F5 and go through the library, a game's page and Settings with Control-Option and the arrow keys. Every control should say what it is.
4. **Real clicks.** In the app, add a game by dragging its folder onto the window, and use the menus and their shortcuts. The owner has clicked through installing launchers and changing an engine.
5. **Keys with the screen locked.** This one is only needed if you want unattended tests that press keys, with [`tools/game-test run --key`](../tests/README.md).
6. **The other four launchers:** follow [Setting one up](launchers.md#setting-one-up). Steam and the EA app work. Nobody has downloaded a game in the EA app yet, or chosen a folder on a network disk.
7. **Snapshots with a real game.** In the app, take one of Most Wanted (⋯, Snapshots…), change a setting in the game, go back, and check that the setting and the saved game are as before. With `bma` this worked on a copy of the game: a deleted saved game, a changed file and the engine came back, and the game ran.
8. **Hot Pursuit Remastered at an even rate.** On a 120 Hz display it chose 100 Hz, where 60 frames a second move unevenly. With an engine that lists `even-display-rates`, it should only offer 60 and 120. Is driving smoother?
9. **A launcher beside a game.** Let a launcher download something while a game is in front. The launcher steps back then: does the download still go on well?
10. **A controller and the display.** Play with only a controller for longer than the display's sleep time. The display should stay on, and sleep as usual after you quit.

### Before the repo went public

What was checked, on 25 December 2026, in all files and the whole history:

- **No secrets, no game files and no closed source programs.** A search for keys and passwords only finds test data that belongs to Wine and DXMT.
- **NVIDIA's `nvapi.lib` and `nvapi64.lib`** came with DXMT and are only in the history now. NVIDIA put them under the MIT licence, so they can stay there.
- **Code from others keeps its notices:** msync (LGPL 2.1 or later), and the layer that shows another process's picture (from neutron, MIT).
- **The scripts that installed and started Most Wanted** are gone. The app does that for any copy that is installed.
- **The builder's user name** is no longer in the engine's programs, and `engine/check-engine.sh` fails if it comes back.

## Known risks

- **32-bit crashes.** A Rosetta bug made 32-bit programs crash at random. Our Wine source works around it; the ready-made engines and source builds from before the change still have it. See [feasibility.md](feasibility.md).
- **Speed.** Most Wanted holds 60 frames a second on an M6, and nobody has tried it on an older Mac. What could hold it back next is its old floating point code, which Rosetta is slow at: [that thread](most-wanted-speed.md#what-is-left) is busy for about 60% of the time, and 92% in the worst second.
- **Rosetta.** The Rosetta engine may stop working on macOS 28.
