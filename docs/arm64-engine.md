# A Wine without Rosetta

Do the games run better on a Wine that is built for Apple silicon and translates only the game's own code? We test that with [Mach9](https://github.com/athei/mach9) v0.8.1, which uses FEX instead of Rosetta. It's a finished engine by someone else, and BrokeMyArm doesn't offer it.

**Status on 22 December 2026: Most Wanted runs on it, and its Reverberation works there. Nobody has measured yet whether it's faster.** That needs a quiet Mac.

| Question | Answer |
|---|---|
| Does Mach9 run in our sandbox? | Yes, without a new rule |
| Does Need for Speed Most Wanted (2012) start, load a save, drive, save, quit and start again? | Yes |
| Does its sound come in time with Reverberation on? | Yes on Mach9. On our engine two thirds of it was a repeat |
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

## Most Wanted

In a new prefix, with a copy of the game and of a save, 1920×1080, and the owner's graphics settings. Nine starts and about 18 minutes in all, without a crash.

| What | Result |
|---|---|
| Title screen, Origin notice, loading | Correct picture |
| Loading a save | "Events complete 1", as in the save |
| Driving | Correct picture, car and controls react. **Short:** a few seconds of driving per run, then the car stood against a wall with the accelerator down, because a script pressed the keys |
| Saving | The game wrote its save in all three runs in which we looked. The distance went from 8.0 to 8.2 miles in one run and was still 8.2 in the next ones |
| Quitting | With Quit in the game's menu. It ended by itself with exit code 0 and had written its save |
| Starting again | Five times with the save of the run before. All of those runs had been stopped from outside, so a start after quitting from the menu is not tested |

Not tested: a race, a long drive, a controller, sound by ear.

### Reverberation

With this setting on, sounds repeat on our engine and on Wine 8.16, so our recipe turns it off. Here the test harness recorded what the game sent to the sound device, 130 seconds per run, and played silence instead. A small program then looked for pieces of 43 ms that are almost the same, sample for sample, as something up to 1.5 seconds before. It found all repeats planted in noise, and none in noise without any.

| Engine | Reverberation | Repeated while loading (first 50 s) | Repeated in the game (next 58 s) |
|---|---|---|---|
| Ours | on | 38.4% | **68.3%** |
| Mach9 | on | 0.2% | **0.0%** |
| Ours | off | 0.9% | 0.0% |
| Mach9 | off | 0.0% | 0.0% |

On our engine all repeats in the game came exactly 501 or 1002 ms after the original. That's what happens when the game is late: the sound buffer, half a second long, plays again.

What this doesn't show:

- It's one run for each row, on a busy Mac, and the car wasn't in the same place in each.
- That Reverberation really ran on Mach9 is likely but not proven: the setting was still on after the run, and a second thread of the game worked more than without it (14.5% instead of 6.4% of a core).
- Mach9 can be late too. In one more run with Reverberation off, its first with a loaded save, 2.5 seconds of sound repeated, nearly all of it while loading and with the same 501 and 1002 ms.
- We haven't shown why Mach9 is in time. Its authors say that FEX calculates old floating point code (x87) with reduced precision, which is faster. That fits our guess that this code is what makes the game late under Rosetta.

## What it can't do

Mach9 lacks what we added to our Wine: windows of any size, pictures of other processes' windows (launchers need them), switches for launchers' browsers, and full speed for threads with a low priority. Its `explorer.exe` is an ARM64 program, so a DLL for x86-64 can't be loaded into it: our test harness has to be started inside the desktop.

## Still to measure

On a quiet Mac, against our engine, with `tools/speed-test`:

- all small programs
- Most Wanted's drive, first run and warm: average, slowest 1% of frames, longest frame
- memory, and the time from start to first picture
- a 64-bit program with threads like Hot Pursuit's
