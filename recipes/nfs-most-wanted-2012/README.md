# Need for Speed: Most Wanted (2012)

**It installs, starts and drives.** On the Wine 8.16 engine with DXMT 0.81 the game reaches its title screen, plays its intro film and puts you in the opening drive, with a correct picture at about 60 frames a second in a 1280x720 window. It can't sign in to EA's servers, so there are no online features. Sound is right with the game's Reverberation setting off, which is how this recipe sets it. The app plays it on [our own engine](#on-our-own-engine), in a window of any size or in full screen.

Tested on 2026-12-21 on a Mac mini (Apple M6, 32 GB) running macOS 27.3, entirely inside `tools/sandbox/sandboxed-wine`.

## Use it

```sh
brew install innoextract
recipes/nfs-most-wanted-2012/install.sh /path/to/installer.zip   # about a minute after unzipping
recipes/nfs-most-wanted-2012/play.sh
```

`install.sh` also takes the directory that holds `setup.exe`, `data0.bin` and `data2.bin`. It never changes the source, and it stops if the game directory already has files in it, so it can't overwrite a game you have changed. Everything lands in `$BMA_CACHE/games/nfs-most-wanted-2012`:

| Directory | Contents |
|---|---|
| `run/game` | The game, 5.6 GB in 2,153 files. Appears as `C:\Games\NFSMW` |
| `run/prefix` | The Wine prefix, with your settings and saves in it. Don't delete it without copying those first: `play.sh` makes a new one and the game stays, but your progress would be gone |
| `run/logs` | DXMT's log, `NFS13_d3d11.log` |
| `logs` | What the scripts log: `install.log`, `unpack-*.log`, `prefix.log`, `wine.log` |
| `installer`, `setup-files`, `tools` | The unzipped installer, the files taken out of `setup.exe`, and the unpack helper |

The [app](../../app/README.md) can play it too: add the folder `run/game`. That makes a copy with a prefix of its own, so your progress doesn't come along unless you copy the saves (see below).

Keys: any key at the title screen, then **A** accelerates, **Z** brakes and reverses, the arrow keys steer. The Up arrow does nothing. In the game, **6** on the number pad opens the EasyDrive menu at the top left and goes into an entry, and **2** goes down. For `tools/game-test`, those are the keys `0x66` and `0x62`.

`play.sh` settings, all optional: `BMA_DESKTOP=1920x1080` for a bigger window, `BMA_AUDIO=off` for no sound, `BMA_SECONDS=60` to stop by itself (for tests: the window is then called `TEST-do-not-play`), `BMA_HUD=1` for Metal's frame rate overlay. Its header lists the rest.

## Settings and why

| Setting | Why |
|---|---|
| Wine 8.16 engine (`wine-8.16-3shain`) | The game is 32-bit DirectX 11. DXMT is the only method we have that runs it, and DXMT can only draw in a window with this Wine. See [docs/feasibility.md](../../docs/feasibility.md) |
| Wine virtual desktop, 1280x720 | The game asks for an exclusive full-screen mode. Inside a Wine desktop that request stays in the window. The Mac's display stayed at 1920x1080 at 120 Hz during a run |
| `mscoree`, `mshtml` off | Stops this Wine from opening an "install Mono" dialog in a new prefix |
| `winedbg.exe` off | A crash ends the game at once and leaves a short log |
| `Reverb=0` in the game's settings | With Reverberation on, sounds repeat. A new prefix gets a settings file with only this and the next one in it, and the game adds the rest. An existing settings file is never changed: if yours has it on, turn Reverberation off in the game's audio settings |
| `FrameLatency=3` in the game's settings | The game writes 0, which means "the default" on Windows. DXMT 0.81 takes it literally: each frame waits for the one before it, and the game [runs at half its speed](../../docs/most-wanted-speed.md#each-frame-waited-for-the-one-before-it). Our own engine has a fix, the ready-made ones don't. The game has no switch for it. In a settings file that exists, change the number yourself while the game is closed, or in the app under In-game settings |
| Game kept outside the prefix | A prefix belongs to one Wine version. This way changing engine doesn't mean unpacking 5.6 GB again |
| Logs and tools kept outside `run/` | The game can write anywhere in `run/`, and could swap a folder there for a link to your own files. The scripts write nothing there from outside the sandbox, except to create the game and log folders and the `C:\Games\NFSMW` link, after checking that none of them is a link to somewhere else |

Nothing else was needed. The game ran without the redistributables the installer offers (Visual C++, DirectX, PhysX, .NET), without any registry entries, and without the network. It uses Wine's own `d3dcompiler_43`, `xinput1_3`, `dinput8` and `dsound`.

### Settings and saves

The game keeps both in the prefix, under `drive_c/users/<you>/Documents/Criterion Games/Need For Speed(TM) Most Wanted`: `config.NFS13Save` is a plain text file with its settings, and `Save/` holds your progress. **Copy that folder somewhere safe before you delete `run/prefix`.**

## What works

| What | Result | Evidence |
|---|---|---|
| Install | Under a minute from an unzipped installer, from a clean prefix | `logs/install.log` |
| Start | First frame 3 seconds after the process starts, title screen up by the 20 second picture. No error and no licence prompt | `reports/first/shot-t20000ms-p224-d3d11.png` |
| Origin notice | After the title screen the game says it must be signed in to EA's servers for its online features (see below). Continue goes on to the intro film | `reports/race2/shot-t100000ms-p224-d3d11.png` |
| Intro film | Plays to the end | `reports/race2/shot-t130000ms-p224-d3d11.png`, `shot-t180000ms-…` |
| Opening drive | Road, water, skyline, shadows, sparks, minimap and speedometer drawn correctly at up to 94 MPH | `reports/race2/shot-t480000ms-p224-d3d11.png`, `shot-t490000ms-…` |
| On the real screen | The owner watched the window during that run and said the driving looked fine | |
| Keyboard | Key presses sent with `keys.sh` (SendInput inside the prefix) work at the title screen and while driving | the frames above |
| Game controller | The owner played with an Xbox Wireless Controller over Bluetooth and said it works. The game changed its button prompts to the controller's A and B. Nothing about it has been measured | `reports/pr5-v2/shot-t70000ms-p232-d3d11.png` |
| Sound | The owner played with sound on. Sounds repeated until they turned Reverberation off, and that fixed it. A public report says the same about CrossOver. The game's settings file changed from `Reverb=1` to `Reverb=0`; `SpeakerSetup` also went from 0 to 2 in that session, and I don't know whether it matters | the owner's report |
| Saving | The owner's progress was still there after a restart: one event complete | `reports/save-check-8.16/shot-t55000ms-p232-d3d11.png` |
| Stability | One 10 minute 45 second run with no crash: 36,187 frames | `reports/race2/report.json` |

Paths are under `$BMA_CACHE/games/nfs-most-wanted-2012`. The pictures are the game's back buffer, saved from inside its process by the test harness's `tools/game-test`.

### Frame rate

One run, 1280x720, the game's default graphics settings, sound off, other threads' builds using the machine at the same time. Counted once a second from the number of frames presented:

| Part of the run | Average | Slowest second |
|---|---|---|
| Title screen | 58.6 | 55.3 |
| Intro film | 58.7 | 30.9 |
| In the game, 6 minutes, mostly standing still | 55.8 | 28.9 |
| Driving, 30 seconds | 56.4 | 50.3 |

It never went above 61, so the game or DXMT is holding it at 60. The eight slowest seconds were all between 29 and 36 frames, seven of them in one stretch ten minutes in. I don't know the cause. This is not yet the measurement the plan asks for: no race event, no 1920x1080, no frame times.

## What doesn't work

### The installer's own program crashes

`setup.exe` (Inno Setup 5.2.4, a 32-bit Delphi program) dies before showing anything, every time, on both ready-made engines:

```
0144:err:seh:NtRaiseException Exception frame is not in stack limits => unable to dispatch exception.
```

It is the crash described under "32-bit programs can crash at random" in [docs/feasibility.md](../../docs/feasibility.md): Wine's 64-bit system call code runs while the processor is still in 32-bit mode. On Wine 11.23 the first fault was a read of 0x2EC5 at `wow64cpu.dll`+0x1135 in six runs out of six, during `GetSystemMetrics(20)`, straight after Delphi's `MakeObjectInstance` wrote a new window procedure thunk into its writable, executable page. Engines built from our own source have a fix (`wow64-mode-switch` in their `engine.json`).

So `install.sh` does what the installer's script does, without its program:

1. `innoextract` takes the files stored in `setup.exe`: eight for the game directory, and the installer's `unarc.dll`.
2. `unarc-helper.c`, a small Windows program, calls `FreeArcExtract` in that `unarc.dll` with the script's own arguments (`x -o+ -dp<dir>`) for `data0.bin` and then `data2.bin`. It runs in the sandbox.

The archive names, their order and those arguments come from the installer's compiled script, read out of `setup.exe`.

What the installer would also have done and `install.sh` doesn't: offer the redistributables in `Redist/`, make shortcuts, and register an uninstaller. Its script creates no registry entries for the game.

### No online features

After the title screen the game shows an Origin panel: "You must be signed in to the EA servers in order to access the online features of this title", with "Error Code: 80210000" and the choices Continue and Back. Continue carries on without them, to the intro film and the game.

The sandbox gives the game no network, so it can't reach those servers. Nobody has tried it with a network, or with Origin or the EA app installed, and the recipe doesn't try to get round the sign-in.

### Not on the default engine

On the Wine 11.23 engine DXMT can't draw in a window at all, so the game was only run on Wine 8.16. That engine is a stopgap: 32-bit DirectX 9 and older crash on it, though this game doesn't use them.

### On our own engine

The game also runs on the engine we build from source, with its fix for the 32-bit crash (Wine 12.0-rc3, DXMT 0.81). This recipe still uses Wine 8.16, because our engine can't be downloaded: `engine/build.sh` builds it. The app picks it by itself for a new 32-bit game.

- On 22 December 2026 the owner changed the game in their library to this engine, with **Change Engine…** in the app, and played. Resizing the window and full screen worked perfectly, and the sound was right.
- With Reverberation on, the sound broke here too. It was right again after they turned it off.
- One run of 6 minutes 15 seconds ended at its time limit without a crash: 18,629 frames, about three minutes of them driving on the open road, with a correct picture (`reports/fix-drive/`). The owner played part of it, with sound and Reverberation off, and said it works well.
- Three more starts of 45 seconds each reached the title screen without a crash, at 59.8 to 59.9 frames a second (`reports/fix-start-1` to `-3`).
- In the long run, title screen and Origin notice: 59.9 frames a second. Driving: 40.8 on average, 23.1 in the slowest second. **Don't compare that with the table above.** The Mac's load average rose to 30 during this run, and it was a different stretch of road. A fair comparison needs a quiet Mac.
- `BMA_AUDIO=off` doesn't silence this engine: Wine's CoreAudio driver was loaded in spite of it. Setting `Audio` to an empty string under `HKCU\Software\Wine\Drivers` does. `play.sh` needs that before this engine becomes the default.

## Not tested yet

- **A real keyboard and a mouse.** I only tried key presses made inside Wine. The owner used a controller.
- **A race event.** The opening drive is free driving to a meeting point.
- **1920x1080 and the game's graphics settings.**
- **Its own full-screen mode,** without a Wine desktop (`BMA_DESKTOP=off`).

## Open problems

- **On Wine 8.16, the random 32-bit crash could hit the game too.** It didn't in about 15 minutes of running across five starts, but the game makes the same kind of system calls as the programs that do crash.
- **The slow seconds** in the table above have no explanation yet.

## Files

| File | Purpose |
|---|---|
| `install.sh` | Unpacks the installer into a fresh prefix |
| `play.sh` | Starts the game in the sandbox and stops Wine afterwards |
| `keys.sh`, `sendkeys.c` | Press keys in the running game, for tests with nobody at the keyboard |
| `unarc-helper.c` | Drives the installer's `unarc.dll` |
| `default-settings.ini`, `default-settings.cmd` | The game's first settings, and the script that puts them in a new prefix from inside the sandbox |
| `common.sh` | Paths and settings shared by the scripts |
