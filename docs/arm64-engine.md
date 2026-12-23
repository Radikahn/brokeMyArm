# A Wine without Rosetta

Do the games run better on a Wine that is built for Apple silicon and translates only the game's own code? We test that with [Mach9](https://github.com/athei/mach9) v0.8.1, which uses FEX instead of Rosetta. It's a finished engine by someone else, and BrokeMyArm doesn't offer it.

**Status on 22 December 2026: Most Wanted runs on it, and its Reverberation works there. Nobody has measured yet whether it's faster.** That needs a quiet Mac.

| Question | Answer |
|---|---|
| Does Mach9 run in our sandbox? | Yes, but it can't [keep the shaders Metal compiled](#shaders-that-arent-kept) |
| Does Need for Speed Most Wanted (2012) start, load a save, drive, save, quit and start again? | Yes |
| Does its sound come in time with Reverberation on? | Yes on Mach9. On our engine three quarters of it was a repeat |
| Is it faster? | Not measured |
| Could it replace our engine? | No, see [What it can't do](#what-it-cant-do) |

Tested on a Mac mini (Apple M6, 32 GB) with macOS 27.3. "Our engine" is `local-wine-12.0-rc3-dxmt-0.81-19d0c761`. Other programs kept the Mac busy during all runs (load average 10 to 43), so nothing here says how fast either engine is.

## The download

`wine-v0.8.1-macos-arm64.tar.xz`, 114,815,804 bytes, SHA-256 `8919bf14223fe977c82be975122d651f3c5d4e9508d28d2f9ad1a7598b933a25`: both match. No link in it leads outside its folder. `codesign --verify --deep --strict` and `stapler validate` succeed, and `spctl` says `accepted, source=Notarized Developer ID`. The signature is still intact after all the runs.

It says it is Wine 12.0-rc2 with changes. It needs macOS 27.

## Probes

`tests/run-probes.sh` runs an engine's `wineserver` outside the sandbox, and one of its tests starts a program without the sandbox and one with the internet. Mach9 may do none of that here, so this was a copy without those parts, and without the breakout tests, which don't use the engine.

```
PASS  d3d11-32
PASS  d3d11-64
PASS  d3d8-32
PASS  wow64-switch-32
FAIL  priority-64 (exit status 1)
PASS  d3d11-window-32
PASS  d3d11-window-64
PASS  sandbox
```

`priority-64` fails because Mach9 lacks our change to how Wine sets priorities on macOS. Two runs each, 32-bit and 64-bit:

| Thread's priority | Mach9: one piece of work | Mach9: wakes up late by | Our engine: work | Our engine: late by |
|---|---|---|---|---|
| Normal | 0.26–0.76 ms | 1.6–2.4 ms | 0.37–0.42 ms | 1.9–2.4 ms |
| Below normal, lowest | 0.42–1.11 ms | 28–36 ms | 0.43–0.69 ms | 1.9–4.4 ms |
| Idle | 4.2–14.8 ms | 33–40 ms | 0.45–0.62 ms | 2.5–4.2 ms |

Hot Pursuit Remastered mixes all of its sound in a thread with the lowest of these. On upstream Wine that made its sound repeat and the game stutter, so expect the same on Mach9. We haven't started that game on it.

## Shaders that aren't kept

Metal keeps the shaders it has compiled in a folder for the whole user account, unless a program asks for another one. Our DXMT asks for one in the bottle, through a change of ours. With Mach9, no compiled shaders turn up in the bottle, and our sandbox doesn't let it write to the shared folder. So it runs, but Metal compiles these shaders again at each start. DXMT's own list of shaders is kept.

Two ways around this from the outside failed. macOS ignores `DIRHELPER_USER_DIR_SUFFIX`, which would give the program a folder of its own, for programs signed the way Mach9 is. A link from its folder in the shared one into the bottle works for a small test program with such a signature, but Mach9 only left an empty `com.apple.metalfe` there. We don't know where it wants to put the rest. The way that should work is to build Mach9's DXMT with our change.

So Mach9's warm runs in a speed comparison carry this work, and ours don't. That can make its first seconds and its longest frames look worse than they would be outside the sandbox.

## Most Wanted

In a new prefix, with a copy of the game and of a save, 1920×1080, and the owner's graphics settings. Eleven starts and about 30 minutes in all, without a crash.

| What | Result |
|---|---|
| Title screen, Origin notice, loading | Correct picture |
| Loading a save | "Events complete 1", as in the save |
| Driving | Correct picture, car and controls react. Twice over 4 minutes through the city, up to 84 mph. A script pressed the keys and backed away from walls, so the car also stood still a lot |
| Saving | The game wrote its save in all three runs in which we looked. The distance went from 8.0 to 8.2 miles in one run and was still 8.2 in the next ones |
| Quitting | With Quit in the game's menu. It ended by itself with exit code 0 and had written its save |
| Starting again | Once after quitting from the menu, five times after a run that had been stopped from outside. Each time with the save of the run before |

Not tested: a race, a controller, sound by ear.

### Reverberation

With this setting on, sounds repeat on our engine and on Wine 8.16, so our recipe turns it off. Here the test harness recorded what the game sent to the sound device, and played silence instead. A small program then looked for pieces of 43 ms that are almost the same, sample for sample, as something up to 1.5 seconds before. It found all repeats planted in noise, and none in noise without any.

Three long runs with Reverberation on, from the same save, 4 minutes 20 seconds in the game each:

| Engine | Repeated in the game | Pieces | Driven, about |
|---|---|---|---|
| Ours | **73.4%** (193 s) | 422 | 1.1 miles |
| Mach9, first run | **0.0%** (0.1 s) | 2 | 0.8 miles |
| Mach9, second run | **0.1%** (0.3 s) | 6 | 1.7 miles |

Four short runs before that, 58 seconds in the game each, mostly with the car at a wall:

| Engine | Reverberation | Repeated while loading (first 50 s) | Repeated in the game |
|---|---|---|---|
| Ours | on | 38.4% | 68.3% |
| Mach9 | on | 0.2% | 0.0% |
| Ours | off | 0.9% | 0.0% |
| Mach9 | off | 0.0% | 0.0% |

On our engine all repeats in the game came 501 or 1002 ms after the original. That's what happens when the game is late: the sound buffer, half a second long, plays again.

What this doesn't show:

- Nobody has listened to it, and other programs kept the Mac busy.
- Our engine in these runs, `19d0c761`, doesn't have fast sync, and Mach9 does. Our newer `6ab4c64c` has it, and we haven't tried Reverberation on that one. So part of the difference may come from fast sync and not from doing without Rosetta.
- That Reverberation really ran on Mach9 is likely but not proven: the setting was still on after each run, and in the short runs a second thread of the game worked more than without it (14.5% instead of 6.4% of a core).
- Mach9 can be late too. In one more run with Reverberation off, its first with a loaded save, 2.5 seconds of sound repeated, nearly all of it while loading and with the same 501 and 1002 ms.
- We haven't shown why Mach9 is in time. Its authors say that FEX calculates old floating point code (x87) with reduced precision, which is faster. That fits our guess that this code is what makes the game late under Rosetta.

## What it can't do

Mach9 lacks what we added to our Wine: windows of any size, pictures of other processes' windows (launchers need them), switches for launchers' browsers, and full speed for threads with a low priority. Its `explorer.exe` is an ARM64 program, so a DLL for x86-64 can't be loaded into it: our test harness has to be started inside the desktop.

## An ARM64 engine of our own

Not started. What it would take, going by what Mach9 consists of:

- **An Apple developer account, and a permission from Apple.** Mach9's program carries `com.apple.developer.cross-architecture-support`, and a provisioning profile from Apple that allows it. That ties it to one account and one bundle ID. It also has `custom-x18-abi-toggle`, `allow-jit`, `disable-executable-page-protection` and `disable-library-validation`, and is notarized. Whether Apple gives an open source project this permission is the first thing to find out, because without it the rest is no use.
- **Builds that only we can sign.** Any change breaks the signature, so people who build the engine themselves need their own account.
- **Wine built for ARM64,** with its Windows part for ARM64 and 32-bit x86. Upstream Wine has this for macOS 27.
- **FEX,** as two libraries: one for 32-bit programs (`libwow64fex`) and one for 64-bit ones (`libarm64ecfex`), each with a part outside Windows.
- **DXMT and the video libraries built for ARM64.**
- **Our own changes on top:** thread priorities, windows of any size, pictures of other processes' windows, switches for launchers' browsers, and the folder for compiled shaders. `wow64-mode-switch` isn't needed: `wow64-switch-32` passes without it.
- **A new way for the test harness into `explorer.exe`,** which is an ARM64 program there.
- **macOS 27** for everyone who uses it. Our present engine has to stay for older versions.

## Still to measure

On a quiet Mac, with one command that needs nobody watching:

```sh
tests/speed/compare-engines "$our_engine" "$mach9"
```

It measures, and writes into one table:

- all small programs of `tools/speed-test`, and `jobs`, a program with threads like Hot Pursuit's
- Most Wanted in circles and on its drive, first run and warm: average, slowest 1% of frames, longest frame
- memory, and the time from start to first picture
