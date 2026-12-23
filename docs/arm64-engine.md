# A Wine without Rosetta

Do the games run better on a Wine that is built for Apple silicon and translates only the game's own code? We test that with [Mach9](https://github.com/athei/mach9) v0.8.1, which uses FEX instead of Rosetta. It's a finished engine by someone else, and BrokeMyArm doesn't offer it.

**Status on 23 December 2026: Most Wanted runs on it, and its Reverberation works there.** The game holds its limit of 60 frames a second on both engines, and Mach9 needs about 30% less of the processor for it. Mach9 is far faster at old floating point code, a little faster at most other small things, and slower at work that is spread over many threads.

| Question | Answer |
|---|---|
| Does Mach9 run in our sandbox? | Yes, but it can't [keep the shaders Metal compiled](#shaders-that-arent-kept) |
| Does Need for Speed Most Wanted (2012) start, load a save, drive, save, quit and start again? | Yes |
| Does its sound come in time with Reverberation on? | Yes on Mach9. On our engine three quarters of it was a repeat |
| Is it faster? | In Most Wanted both hold 60 frames a second, the game's limit. Mach9 needs about 30% less of the processor and takes a fifth to a third longer to start. See [Is it faster?](#is-it-faster) |
| Could it replace our engine? | No, see [What it can't do](#what-it-cant-do) |

Tested on a Mac mini (Apple M6, 32 GB) with macOS 27.3. "Our engine" is `local-wine-12.0-rc3-dxmt-0.81-19d0c761`, except in the next section. Other programs kept the Mac busy during all other runs (load average 10 to 43).

## Is it faster?

On a quiet Mac, three runs each, with `tests/speed/compare-engines`. Our engine is `7f62bf4d` here, which has fast sync like Mach9, and doesn't make Most Wanted wait for each frame.

| Small programs | Our engine | Mach9 | Mach9 takes |
|---|---|---|---|
| A reverberation with old floating point code (x87), one sample | 1,271–1,301 ns | 21–23 ns | **98% less** |
| The same with SSE2, in a 32-bit program | 21.7 ns | 11.9 ns | 45% less |
| The same with SSE2, in a 64-bit program | 11.0 ns | 14.4 ns | 31% more |
| Two threads wake each other, there and back | 7.3–7.6 µs | 6.2–6.7 µs | 12–15% less |
| A call to Wine's server | 6.0–6.2 µs | 4.5–4.6 µs | 23–28% less |
| A frame with 14,400 small draw calls | 4.5–4.7 ms | 4.0 ms | 11–14% less |
| A shader that no cache knows, on average | 15.3 ms | 14.8 ms | 3–4% less |
| The slowest of 300 such shaders | 46–47 ms | 23–26 ms | 42–50% less |
| 24 new shaders at once are ready after | 76 ms | 72 ms | 4–5% less |
| 6.2 ms of a thread's work, while those 24 get ready | 8.5–8.9 ms | 9.6–9.8 ms | 7–16% more |
| A frame's work spread over eight threads, as in Hot Pursuit | 4.7–4.8 ms | 5.5–5.6 ms | 15–16% more |
| The slowest 1% of those frames | 5.3–5.6 ms | 6.4–6.8 ms | 15–27% more |
| Sound that a thread with the lowest priority mixes is ready after | 1.4 ms | 3.9–4.0 ms | 170–178% more |
| From starting Wine to the first picture | 1.00–1.05 s | 1.16–1.21 s | 16% more |

Two values are for a 32-bit and a 64-bit program. The sound is late because of [thread priorities](#probes). We don't know why the work of eight threads takes longer.

| Most Wanted at 1920 × 1080 | Our engine | Mach9 | Mach9 takes |
|---|---|---|---|
| Frames a second | 59.8–59.9 | 59.9 | the same |
| The slowest 1% take | 17.9–21.7 ms | 18.2–18.4 ms | the same |
| The longest frame | 36–47 ms | 58–64 ms | can't tell |
| Processor cores that the game keeps busy | 2.6–2.7 | 1.8–2.0 | **28–31% less** |
| The graphics chip needs for a frame | 10.1–11.0 ms | 9.6–10.8 ms | the same |
| From the start to the first picture | 0.93–1.03 s | 1.23–1.24 s | 20–33% more |

The two values are the lowest and the highest average of three scenes: circles, a drive through the city, and that drive with no shader stored yet. Both engines ran with `FrameLatency=3`, and Reverberation off. The longest frame differs a lot from run to run, from 25 to 50 ms on ours and from 25 to 83 ms on Mach9, so three runs can't tell which is better.

The game can't get faster than its limit here. The processor time that Mach9 saves would count on a slower Mac, or in a game that needs more of it.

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
- Our engine in these runs, `19d0c761`, doesn't have fast sync, and Mach9 does. That isn't the reason: on our newer `6ab4c64c`, 67.2% of the sound repeated with fast sync and 65.9% without it.
- That Reverberation really ran on Mach9 is likely but not proven: the setting was still on after each run, and in the short runs a second thread of the game worked more than without it (14.5% instead of 6.4% of a core).
- Mach9 can be late too. In one more run with Reverberation off, its first with a loaded save, 2.5 seconds of sound repeated, nearly all of it while loading and with the same 501 and 1002 ms.
- We haven't shown in the game why Mach9 is in time. Its authors say that FEX calculates old floating point code (x87) with reduced precision, which is faster. In a small program with a reverberation of our own it's 56 times faster than Rosetta. That fits our guess that this code is what makes the game late.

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
