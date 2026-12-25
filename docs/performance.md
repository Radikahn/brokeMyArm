# How fast games run

Need for Speed: Most Wanted (2012) holds 60 frames a second at 1920 × 1080, with high-resolution textures and every effect turned on. 60 is the game's own limit. Before phase three of [the plan](PLAN.md#stages) it had 31 to 41.

Measured on 23 December 2026, on a Mac mini (M6 with 12 cores, 32 GB) with macOS 27.3 and two displays at 120 Hz. Nobody used the Mac, and nothing else on it needed more than 1.5 processor cores. "Before" is our engine from the end of phase two (`19d0c761`), "after" is the one from the end of phase three (`d68da9d7`). Each number is the average of three runs. [How to measure](../tests/README.md#speed-test) is described with the tests.

## Most Wanted

| Scene | | Before | After |
|---|---|---|---|
| Driving in circles | Frames a second | 31.4 | **60.0** |
| | The slowest 1% take | 41.7 ms | **16.9 ms** |
| | The longest frame | 41.7 ms | 25.0 ms |
| A drive through the city | Frames a second | 39.7 | **60.0** |
| | The slowest 1% take | 38.8 ms | **17.0 ms** |
| | The longest frame | 47.2 ms | 30.6 ms |
| The same drive on a new Mac, with no shader stored yet | Frames a second | 40.8 | **60.0** |
| | The slowest 1% take | 41.7 ms | **17.2 ms** |
| | The longest frame | 58.3 ms | 27.8 ms |
| | Frames over 50 ms, in a minute | 2 to 5 | 0 |

At 60 frames a second, each one takes 16.7 ms.

| In circles and on the drive | Before | After |
|---|---|---|
| From the start to the first picture | 0.92 s | 0.92 s |
| The graphics chip needs for a frame | 11.1 and 9.2 ms | 9.2 and 8.4 ms |
| Processor cores that the game keeps busy | 1.4 | 2.6 and 2.4 |
| … and Wine's server | 0.04 | 0.00 |
| Memory for the game and Wine | 2.2 GB | 2.3 GB |

The game keeps more of the processor busy because it draws up to twice as many frames.

## What brought it

| Change | What it does | How much |
|---|---|---|
| A fault in DXMT ([more](most-wanted-speed.md#each-frame-waited-for-the-one-before-it)) | A game that asks for a frame latency of 0 no longer waits for each frame to be finished | Nearly all of it: twice the frames |
| [Fast sync](../engine/README.md#fast-sync) | Threads wait for each other without asking Wine's server | The slowest 1% of frames in circles take 18.0 instead of 25.1 ms. The small programs below wait 27 to 90% less |
| Small copies in DXMT ([more](most-wanted-speed.md#the-first-thread-left-32-bit-code-for-every-constant)) | 32-bit code writes the game's constants itself | No frame gets shorter, but the game's first thread gets back about a third of its time. The graphics chip needs 9.2 instead of 10.8 ms for a frame in circles |
| Fewer workers for shaders | Six threads below the game's priority compile new shaders, instead of 24 above it | While 24 new shaders get ready, a game's thread needs about 15% less time for its work. The shaders are ready 7 ms later |
| Even display rates | A game no longer sees rates like 100 Hz | There, a third of 60 frames a second stayed for 10 ms and the others for 20. At 60 and 120 Hz all stay for the same time |
| Launchers step back | A launcher and its browser get the small cores while a game is in front | Beside a busy launcher, the slowest 1% of a program's frames need 3.6 instead of 4.1 ms of work, about as much as without a launcher |

## Small programs

They're in `tests/speed`. Where there are two numbers, one is for a 32-bit program and one for a 64-bit one.

| Program | What it measures | Before | After |
|---|---|---|---|
| `sync` | Set an event and take it | 10.9–11.2 µs | **1.6–1.7 µs** |
| | Two threads wake each other, there and back | 17.3–17.8 µs | **7.3–7.7 µs** |
| | The same, while waiting for one of several objects | 17.8–18.2 µs | **12.6–13.3 µs** |
| | The same with four pairs of threads at once | 33.3–33.7 µs | **11.2–12.3 µs** |
| | Four threads want the same mutex | 9.1–9.3 µs | **0.9–1.1 µs** |
| `shaders` | A new shader | 16.1 ms | **15.3 ms** |
| | The slowest of 300 | 45.8–46.6 ms | 45.3–45.6 ms |
| `burst` | 6.2 ms of a game thread's work, while 24 new shaders get ready | 8.5–8.9 ms | **7.3–7.7 ms** |
| | … at worst | 11.8–12.1 ms | **8.8–9.3 ms** |
| | All 24 shaders are ready after | 77–78 ms | 84–85 ms |
| `draw` | A frame with 14,400 small draw calls | 4.5–4.7 ms | 4.5–4.7 ms |
| `jobs` | A frame's work, spread over eight threads | 4.9 ms | 4.9–5.0 ms |
| `x87` | One sample of a reverberation with old floating point code | 1.28–1.33 µs | 1.29–1.31 µs |
| `calls` | A call to Wine's server | 5.9–6.1 µs | 6.0 µs |
| `start` | From starting Wine to the first picture | 0.99–1.03 s | 0.99–1.05 s |

Making a new bottle takes 12 seconds with both engines.

## What made no difference

macOS's Game Mode. A small program in full screen kept 120 frames a second with it and without it, also beside eight busy processes (`tests/speed/pace.py ENGINE game-mode`). The slowest 1% of its work took 3.6 ms with Game Mode instead of 4.0 on a quiet Mac, and 6.7 instead of 5.6 beside the busy processes.

## On other engines

The older engine that the app can download, Wine 8.16 with DXMT 0.81, has none of these changes. But the first one can be had there too: `FrameLatency=3` in the game's own settings. [The recipe](../recipes/nfs-most-wanted-2012/README.md#settings-and-why) sets it for new games.

| Most Wanted in circles, on the ready-made engine | As the game sets it | With `FrameLatency=3` |
|---|---|---|
| Frames a second | 29.6 | **60.0** |
| The slowest 1% take | 43.2 ms | **17.6 ms** |
| The longest frame | 58.3 ms | 27.8 ms |
| Processor cores that Wine's server keeps busy | 0.05 | 0.08 |

[Mach9](arm64-engine.md#is-it-faster), a Wine without Rosetta, holds the same 60 frames a second with about 30% less of the processor. It can't show launchers, so the app doesn't offer it.

## Not measured

- **A race with many cars.** The test scenes only have the city's traffic.
- **Hot Pursuit Remastered.** It only starts through its launcher. `jobs` is a small program with threads like the game's.
- **Other Macs.** This M6 has time to spare: the graphics chip needs about 9 of the 16.7 ms, and [one thread of the game](most-wanted-speed.md#what-is-left) up to 92% of a second.
- **Real launchers beside a game.** The numbers are for a pretend one that keeps drawing.
- **Fast sync with real launchers and online games** has run for minutes, not for days.
