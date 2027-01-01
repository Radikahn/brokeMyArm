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

`engine/window-test/remote-test.sh "$engine"` does the same for windows that another process draws into. To see that picture, the app that you run it from needs the permission to record the screen, and the display has to be on. Otherwise it checks where the other processes' layers are instead.

`engine/window-test/flash-test.sh "$engine"` checks that a picture stays visible while the program also paints the window with GDI. It works with the display off.

`engine/window-test/screens-test.sh "$engine"` checks that a game that changes the main display's mode leaves the other displays alone. It needs two displays.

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

### Publishing an engine

The app installs our engine from [GitHub's releases](https://github.com/Radikahn/brokeMyArm/releases), so that nobody has to build it. To publish a new one:

1. Merge the change, and test the engine: the probes and window tests from above, and a game.
2. `engine/publish.sh pack FOLDER` adds the licences of everything in it, and puts the source of its libraries that are under the LGPL beside it. The source of Wine and DXMT is the commit, which has to be on `main`.
3. `engine/publish.sh send FOLDER` makes the release, with `gh`, and prints its address, checksum and size.
4. Put those into `tools/fetch-prebuilt-engine.sh`. The next version of the app then recommends the new engine, and those who have the old one keep it.

Leave old releases there: versions of the app that aren't updated yet still download them.

### Faults we fixed that belong upstream

These faults are in code that we imported, and we haven't reported them. **When you update Wine, msync or DXMT, check first whether a release has a fix for each one.** If it has, take theirs, leave ours out, and run our test. If it hasn't, reapply ours. Then bring this table up to date.

| Fault | Our fix | Test | Released upstream? (23 December 2026) |
|---|---|---|---|
| DXMT takes `SetMaximumFrameLatency(0)` literally instead of as the default of 3 | `7b93998f` | `latency-32`, `latency-64` in `tests/run-probes.sh` | No: not in [DXMT](https://github.com/3Shain/dxmt/releases) 0.81, nor in its `main` (`f9bff574`) |
| DXMT gives a shader whatever is in memory past the end of a constant buffer, and not 0 | #137 | `constants-32`, `constants-64` in `tests/run-probes.sh` | No: not in DXMT 0.81, nor in its `main` (`f9bff574`, looked at on 25 December) |
| msync: a killed thread can keep a mutex for good | `41684792` | `crowded` | Not in msync itself. `e1b7a606`, in Mach9 0.8.1, frees the mutexes once more when the thread has ended. That may make it rarer, but we haven't tested it |
| msync: a killed thread takes its wait back too late and disturbs a new object | `40bb7dd1` | `alerts` | Perhaps: `e1b7a606`, in Mach9 0.8.1, keeps a killed thread's objects until it has ended, for a second at most. That looks like a fix, but we haven't tested it |
| msync: a wait for all objects that puts some back wakes nobody and gives away mutexes the thread already had | `6f58c3a9` | `put-back`, `owned` | No |
| msync: a wait for all objects spins on an abandoned mutex | `2c2ea826` | `abandoned` | No |
| msync: `ReleaseSemaphore` with a negative count takes one away | `e4b8bd18` | `objects` | No |
| Wine: when programs are killed from outside, its server can crash. It wakes a thread that waits for news of a job, notices only then that the thread is gone, and frees the wait it is still using. What programs wrote to the registry in the last half minute is lost | #142 | "killed at once" in `tests/sync-test.sh` | No: not in Wine (`master` at `4b6832c7`, looked at on 25 December) |
| Wine: it says that a network with internet is connected as long as the Mac has an address, even when macOS refuses every connection of the program, as our sandbox without internet does. A launcher then looks for its servers, fails and stops, instead of opening its offline page | #143 | "Offline" in `tests/connections-test.sh` | No: not in Wine (`master` at `4b6832c7`, looked at on 28 December) |
| Wine: a program can crash when it deletes an OpenGL context in any thread but the main one. macOS clears the context's drawable at its end, and Wine's Mac driver hands that to the main thread in a block that holds the context. The main thread lets go of it only after the other thread may have freed it | #147 | `gl-end-64` in `tests/run-probes.sh` | No: not in Wine (`master` at `4b6832c7`, looked at on 29 December) |
| Wine: a thread that is suspended on its way out of a system call is shown with registers of Wine's own, such as a stack pointer to a stack the program doesn't know. The way out holds a call to macOS, so on a Mac it happens often. And when a signal interrupts such a call, Rosetta can make it again without its number. macOS refuses that with a signal of its own (SIGSYS), and Wine takes it for a system call of the program | #151 | `suspend-64` in `tests/run-probes.sh` | No: not in Wine (`master` at `4b6832c7`, looked at on 31 December) |
| Wine: a thread ends with "nested exception on signal stack" when another one suspends it at the very moment when it raises an exception. Rosetta then hands out the signal that suspends it (SIGUSR1) first and the exception's on top of it, with registers from inside macOS's signal trampoline. A system call that a program makes without ntdll is a signal on a Mac, too (SIGSYS). It fails the same way, or gets lost | #153 | `two-signals-64` in `tests/run-probes.sh` | No: not in Wine (`master` at `4b6832c7`, looked at on 1 January) |
| Wine: a thread killed during a call to the server keeps `fd_cache_mutex` | `452ad4fa` | `terminated` | Not in Wine (`master` at `8233e7e4`). Yes in Mach9 0.8.1, by `ad4ab964` |

msync has no releases of its own. Our copy comes from the branch `arm64-patched` of [athei/wine](https://github.com/athei/wine), and the same author releases it in [Mach9](https://github.com/athei/mach9/releases). The Wine source of each release has a tag such as `mach9-v0.8.1`. In 0.8.1 and 0.9.0-rc.1, both `msync.c` files are the same as the ones we imported. The branch gets rewritten, so look for a commit by its title:

- `ff1c7e91`: "server, ntdll: Add msync."
- `e1b7a606`: "server, ntdll: End a thread killed inside a unix call when the call returns."
- `ad4ab964`: "ntdll: Unlock fd_cache_mutex and virtual_mutex when a thread is killed in a server call."

The last column comes from reading their code. We haven't run our tests on their builds. The msync and `fd_cache_mutex` tests are in `tests/programs/sync_stress.c`:

```sh
tools/test-turn tests/sync-test.sh "$engine" on --only put-back,owned,abandoned,crowded,objects,terminated,alerts
```

## Game windows of any size

A game in a Wine desktop makes one window that fills the desktop. Our Mac driver *presents* such a window: it gets a title bar, and the person may drag it to any size or send it to full screen. Windows isn't told. It keeps the size and position it asked for, the driver scales the picture into the Mac window with black bars where the shapes differ, and it converts pointer positions both ways. The code is in `third_party/wine/dlls/winemac.drv`: `-[WineWindow setPresented:fullScreen:]` and `-[WineContentView applyPresentation]` in `cocoa_window.m`, and `should_present_window` in `window.c`.

A window is presented when it covers the whole screen of a Wine desktop, and stays presented while it has no caption. Windows outside a Wine desktop are never presented. Two values under `HKCU\Software\Wine\Mac Driver` change this: `PresentDesktopWindows` = `n` turns it off, and `PresentedFullScreen` = `y` sends the window to full screen when it first comes to the front.

BrokeMyArm chooses for each game instead, with two variables that a game inherits, and that the sandbox passes on. `WINE_PRESENTED_FULLSCREEN` = `y` is the same as the second registry value. `WINE_PRESENTED_NAME` names the file `window-NAME` in the prefix, where the driver writes where the person leaves the window. The next start puts it there, or as close as the screens allow.

A game that a launcher starts is a child of the launcher, so BrokeMyArm can't wrap it in a desktop or give it variables. Instead it writes `HKCU\Software\Wine\AppDefaults\game.exe\Explorer` `Desktop` for the programs in the game's folder, with `PresentedFullScreen` and `PresentedName` under `Mac Driver` next to it. Upstream Wine ignores that `Desktop` value in a program whose parent already has a desktop. Our `win32u` doesn't (`get_app_desktop` in `winstation.c`). By then the program can have more threads, and Wine's server has put them on the parent's desktop. They go along (`change_process_desktop` in the server's `winstation.c`), because threads on different desktops don't share the keyboard. Window messages don't cross desktops, so a game that talks to its launcher that way would not work with a window of its own, which is why it's off until someone turns it on.

### When the person turns to another app

Upstream Wine takes the focus away from a game as soon as another Mac app is in front. A game can then pause, and that's right for most of them. But a game in *exclusive* full screen leaves it at that moment, as Windows expects of it, and many wait for the person to choose full screen again. On a Mac nobody expects that: a window in full screen has a place of its own and stays there.

So when a presented window has exclusive full screen, our driver doesn't tell Windows (`-[WineWindow keepsFocus]`). The game goes on, and can be heard. The keys that are down come up. Until the person is back, the game doesn't hold the pointer, can't move it, and doesn't hear where it is, because it goes on asking for all three (`userLeavesGame:` and `userReturns` in `cocoa_app.m`). When another *Windows* program comes to the front, the game is told, as before.

### The test

```sh
tools/test-turn engine/window-test/scale-test.sh "$engine"   # no FAIL lines, exit status 0
```

The test starts a pretend game (`game.c`) with GDI, Direct3D 9 (OpenGL) and Direct3D 11 (DXMT), and loads `scalespy.m` into Wine, which resizes the window and clicks in it without touching the real pointer. It checks where macOS has put the views, what size the game still draws at, where clicks, drags and the wheel arrive in Windows, how large the pointer's picture is, and where the pointer is held when the game holds it. It also has another app come to the front while the game has exclusive full screen: the test can't take the focus from whoever uses the Mac, so it tells the driver what macOS would. It runs with the display off. With the display on it also compares colours on the screen.

### What a person has to check

The owner played Most Wanted in such a window on 22 December 2026, and said that resizing it and full screen worked perfectly. These are the first two steps below. With the display on, `scale-test.sh` also finds the picture in the right place on the screen, with GDI, OpenGL and DXMT. Nobody has checked the rest yet.

#### Five minutes with Most Wanted

Use the app and our own engine: the ones that others built don't have these windows.

- **The game is in your library:** open its page and press **Change Engine…** under **Display**. That takes about 15 seconds, and settings and saved games stay. To go back, choose the old engine under **Advanced**.
- **It isn't:** choose **Add Game…** and pick the folder of the installed game. That makes a copy (5.6 GB) with settings and saves of its own.

1. **Start it.** The window has a title bar. Drag a corner: the picture grows with it, keeps its shape, with black bars at the sides or above and below, and doesn't flicker.
2. **Full screen.** Press the green button, then press Control-Option-Command-F to come back. The window returns to its size and place.
3. **Mouse in menus.** In the window at another size, and again in full screen, point at menu items near the corners and click them. The item under the pointer is the one that lights up and opens.
4. **Remembered.** Resize and move the window, quit the game and start it again. It comes back there.
5. **Starts as.** On the game's page set **Starts as** to **Full Screen** and start it. It fills the screen after the first click on it, because BrokeMyArm stays in front until then.
6. **Another app.** In full screen, click on the other display or press Command-Tab, and come back. The game is still in full screen, and the mouse and the keyboard work as before. On 25 December 2026 Most Wanted stayed there while another app was in front, but nobody has played on afterwards.

What else to look for, also with other games:

- Moving the pointer without a button down. The test can only click and drag, because for plain moves the driver asks macOS which window is under the pointer. Games that read relative moves get them scaled too, which is just as untested.
- A game that holds the pointer for mouse look, at every edge of the picture, and in full screen.
- A display with double density, and moving the window to the second display. Both displays of this Mac have single density.
- A game that changes to a window with a caption while it is in full screen: it should leave full screen.
- Minimizing, hiding, and a game that ends, crashes or hangs while in full screen.

### Not done

- Other windows of the game, such as a dialog, are neither scaled nor moved along. A click on the picture where Windows thinks the dialog is goes to the dialog.
- The window for typing Chinese, Japanese or Korean appears where the text would be without scaling.

## Fast sync

A Windows program's threads wait for events, mutexes and semaphores, and wake each other through them. Upstream Wine on macOS asks its server for each of these steps. The server does one thing at a time, so a busy game keeps it busy too. With fast sync (msync), the objects are in memory that all programs of the prefix share, and a thread sleeps on them in macOS's kernel. Only a wait for several objects at once, or one that also accepts APCs, still sends the server a message.

The code is CrossOver's, by Marc-Aurel Zent, which Alexander Theißen fitted into Wine 12.0-rc3 (`git log --grep "Add msync"` has the address). It's in `server/msync.c` and `dlls/ntdll/unix/msync.c`. Our own changes to it:

- A wait for *all* objects that has to put some back now wakes the threads that wait for them, and keeps mutexes that the thread already owned. Without this, a thread could sleep forever, or two could have the same mutex.
- A wait for all objects no longer spins when one of them is an abandoned mutex.
- A program no longer hangs after one of its threads was killed during a call to the server (`fd_cache_mutex`).
- A killed thread no longer disturbs the wait of another one. It was still registered on its own alert object when that object's place went to a new one, which then stopped telling the server that somebody waited for it. Each program now holds a reference to it, as to every other object.
- A killed thread no longer keeps a mutex. It runs on until its signal arrives, so it could still take one after the server had freed all of its mutexes, and other programs then waited for that one forever. Now the server marks a killed thread in the shared memory first, and a thread that takes a mutex looks at its own mark afterwards and puts the mutex back.
- `ReleaseSemaphore` with a negative count fails, as on Windows, instead of taking from the semaphore.

It's a setting of each bottle, under Advanced in the app, `bma bottle fast-sync NAME off` and `fast_sync` of `update_bottle`. It's on unless someone turned it off, and BrokeMyArm sets `WINEMSYNC=0` for every program of a bottle that has it off. `WINEMSYNC=0` turns it off. Wine's server reads that when it starts, so it counts for all programs of the prefix until the last one has ended. `WINEDEBUG=+sync` shows a program's side, `wineserver -d` the server's. The server registers the service `wine-<device>-<inode>-msync`, named after the prefix's folder, and a program that can't find it ends at once. The sandbox allows only the program's own.

What's different from Windows, and from Wine without it:

- `PulseEvent` doesn't end a wait for all of several objects.
- A program that gets killed in the few instructions between changing an object and waking its waiters leaves a waiter in another program asleep until the next change. Nobody has seen this.

```sh
tools/test-turn tests/sync-test.sh "$engine"              # with fast sync and without, about 5 minutes
tools/test-turn tests/sync-test.sh "$engine" on --soak 600
```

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
  "fixes": ["wow64-mode-switch", "desktop-output", "late-local-port", "many-com-servers", "low-priority-threads", "default-frame-latency", "even-display-rates", "past-constants", "keeps-full-screen", "offline-answer", "whole-program-desktop", "test-window-title", "opengl-context-end", "suspended-registers", "two-signals-at-once"],
  "features": ["browser-arguments", "resizable-desktop", "cross-process-windows", "fast-sync", "launchers-step-back"]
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
| `desktop-output` | What a program prints is lost when it runs in a Wine desktop (`explorer /desktop=...`), so it's missing from the log of a game with a window size |
| `late-local-port` | With some network filters on the Mac, the list of connections shows local port 0, and Steam's window can't connect. See [docs/launchers.md](../docs/launchers.md#what-others-changed-in-wine-for-launchers) |
| `many-com-servers` | A program hangs once more than 63 of its threads offer COM objects to others, which Steam does after many games. See the same place |
| `low-priority-threads` | Threads that a program gives a low priority run on the Mac's slow cores and wake up late. Need for Speed: Hot Pursuit Remastered mixes its sound in one, so the sound repeats, the game stutters, and its sound settings freeze or crash it |
| `default-frame-latency` | A game that asks DXMT for a frame latency of 0, which means the default, waits for each frame to be finished before it starts the next one. Need for Speed: Most Wanted does that, and ran at half its speed |
| `even-display-rates` | A game is offered every rate that a display has, and Need for Speed: Hot Pursuit Remastered chose 100 Hz. There, a third of a game's 60 frames a second stay for half as long as the others. With it, only multiples of 60 are offered, and what divides the desktop's own rate evenly |
| `past-constants` | A shader that reads past the end of a constant buffer gets whatever is in that memory, and not the 0 that Direct3D promises. Need for Speed: Most Wanted reads there for its cars, and now and then a bonnet or a wing isn't drawn for a moment |
| `keeps-full-screen` | A game in a Wine desktop that has exclusive full screen goes back to a small window when the person clicks on another Mac app, and many games stay there. Need for Speed: Most Wanted did, and then its window had no button for full screen any more. See [Game windows of any size](#when-the-person-turns-to-another-app) |
| `offline-answer` | A program in a sandbox without internet asks Windows whether a network is connected, and hears yes, because the Mac has one. The EA app then stops with "Couldn't connect to servers" (EC:10005). With it, the answer is no while macOS refuses the program's connections, and the EA app opens its offline page, where installed games start for a few days after the last start with internet. The list of network adapters stays the same |
| `whole-program-desktop` | A launcher's game that has a window of its own hears of no key, if it looks at the keyboard in one thread and has its window in another. Need for Speed: Hot Pursuit Remastered does. The fault was in our own change that gives such games a window: only the first thread got it. See [Game windows of any size](#game-windows-of-any-size) |
| `test-window-title` | A test of a game has the game's own title, so someone may play in it and lose what they did. With it, the window has the name of the Wine desktop if that begins with `TEST-` |
| `opengl-context-end` | A program can crash at random when it deletes an OpenGL context. Direct3D 9 uses OpenGL here, too, and many launchers only try at their start what this computer can draw. In about 40 starts of the EA app, a helper of it crashed three times, and once the app itself did, before it showed a window |
| `suspended-registers` | A program that suspends a thread to look at its registers can get Wine's own instead of the thread's. Garbage collectors do that to find the objects in use (Unity's, for example), and Chromium does it to see what its threads are busy with. They then miss an object or read memory that isn't there, and crash at random. The EA app did, in about one of seven starts |
| `two-signals-at-once` | A program can crash when one of its threads suspends another at the very moment when that one raises an exception, or calls Windows without ntdll, as some protected programs do. In our tests, a thread that did nothing else was gone after it had been suspended 5 to 642 times |

| Feature | What it does |
|---|---|
| `browser-arguments` | Adds switches to a program's command line when it starts, from the text value `BrowserArguments` in `HKEY_CURRENT_USER\Software\Wine\AppDefaults\program.exe`. It leaves out processes that have a `--type`, which are Chromium's own helpers. Launchers need this. See [docs/launchers.md](../docs/launchers.md#the-biggest-obstacle-the-window-stays-black) |
| `resizable-desktop` | The window of a game in a Wine desktop can have any size and go to full screen. `PresentedFullScreen` = `y` under `HKEY_CURRENT_USER\Software\Wine\Mac Driver` starts it in full screen. See [Game windows of any size](#game-windows-of-any-size) |
| `cross-process-windows` | Shows what a program draws with Direct3D 10 or 11 into a window of another process. Chromium browsers draw like that, and so do the launchers that have one built in. Without it, creating the swap chain fails with 0x80004005 |
| `fast-sync` | Threads wait for and wake each other through memory that the prefix's programs share (msync), instead of asking Wine's server each time. See [Fast sync](#fast-sync) |
| `launchers-step-back` | While a game is in front, a launcher and its browser run with a priority for the small cores. They're back at once when the game ends or goes to the back, or when someone looks at the launcher. `StepsBack` = `y` under `HKEY_CURRENT_USER\Software\Wine\AppDefaults\program.exe` says that a program belongs to a launcher. Wine's server reads it when the program starts |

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
