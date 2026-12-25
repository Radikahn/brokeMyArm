# Need for Speed: Most Wanted (2012)

**It plays** at [60 frames a second](../../docs/performance.md) in 1920 × 1080, with sound, saved games and an Xbox controller, on [our own engine](../../engine/README.md). It has no online features, because it can't sign in to EA's servers.

`game.json` is what the app knows about this game: what it shows under **In-game settings**, and which of them a new game starts with.

## Add it

You need your own copy. Press **Add Game…** and choose the folder that the game is installed in, the one with `NFS13.exe`. That's the only way that has been tried. The versions that the EA app and Steam install may work too, but nobody has looked yet.

Keys: any key at the title screen, then **A** accelerates, **Z** brakes and reverses, the left and right arrow keys steer. **6** on the number pad opens the EasyDrive menu at the top left and goes into an entry, and **2** goes down. For [`tools/game-test`](../../tests/README.md), those are the keys `0x66` and `0x62`.

## Settings and why

| Setting | Why |
|---|---|
| `Reverb=0` in the game's settings | With Reverberation on, sounds repeat. The app gives a new game a settings file with only this and the next one in it, and the game adds the rest. It never changes a file that is there already: if yours has it on, turn **Reverberation** off in the app or in the game's audio settings |
| `FrameLatency=3` in the game's settings | The game writes 0, which means "the default" on Windows. DXMT 0.81 takes it literally: each frame waits for the one before it, and the game [runs at half its speed](../../docs/most-wanted-speed.md#each-frame-waited-for-the-one-before-it). Our own engine has a fix, the ready-made ones don't. The game has no switch for it. The app has one, under **In-game settings** |
| A window size | The game asks for an exclusive full-screen mode. In a window with a size, that request stays in the window, and the Mac's display keeps its mode |

Nothing else was needed: no Visual C++, DirectX, PhysX or .NET from Microsoft or NVIDIA, no registry entries and no network. It uses Wine's own `d3dcompiler_43`, `xinput1_3`, `dinput8` and `dsound`.

### Settings and saves

The game keeps both in its bottle, under `drive_c/users/<you>/Documents/Criterion Games/Need For Speed(TM) Most Wanted`: `config.NFS13Save` is a plain text file with its settings, and `Save/` holds your progress. Snapshots in the app include them. **Copy that folder somewhere safe before you delete the bottle.**

## What has been tried

In December 2026, on a Mac mini (M6, 32 GB) with macOS 27.3, always in the sandbox:

| What | Result |
|---|---|
| Starting | The first frame after 3 seconds, the title screen by the 20th |
| Pictures | Title screen, intro film, driving: road, water, skyline, shadows, sparks, minimap and speedometer are right |
| Speed | See [performance.md](../../docs/performance.md) for each engine, and [most-wanted-speed.md](../../docs/most-wanted-speed.md) for what held it back |
| Controller | An Xbox Wireless Controller over Bluetooth works, and the game changes its button prompts to match |
| Sound | Right with Reverberation off, broken with it on, on every engine of ours. [Mach9](../../docs/arm64-engine.md#reverberation) plays it right with it on |
| Saving | Progress is still there after a restart |
| Windows | Changing the window's size and full screen work on our own engine |

After the title screen the game shows an Origin panel: "You must be signed in to the EA servers in order to access the online features of this title", with "Error Code: 80210000". **Continue** goes on without them.

Nobody has measured a race with many cars, and nobody has tried a real keyboard and mouse: tests press their keys inside Wine.

## On the ready-made engines

- **Wine 8.16** plays it in a window that keeps its size. The [random 32-bit crash](../../docs/feasibility.md) could hit it there. It didn't in about 15 minutes over five starts.
- **Wine 11.23** can't: DXMT draws no windows with it.
