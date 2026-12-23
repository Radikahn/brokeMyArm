# What slows Most Wanted down

Need for Speed: Most Wanted (2012) is a 32-bit game with DirectX 11. On 22 December 2026 we looked at what its threads do, on an M6 with macOS 27.3 and Wine 12.0-rc3 with DXMT 0.81, at 1920×1080 with all details on.

**It ran at half its speed because each frame waited for the one before it.** With that fixed in DXMT, a drive through the city holds 60 frames a second. Then the next biggest cost was how DXMT copied the game's constants. That's fixed too.

On a quiet Mac, with the owner's settings, three runs each:

| Scene | Number | Before | After |
|---|---|---|---|
| Driving in circles | Frames a second | 31.4 | **60.0** |
| | The slowest 1% took | 41.7 ms | **16.9 ms** |
| | The longest frame | 41.7 ms | 25.0 ms |
| A drive through the city | Frames a second | 39.7 | **60.0** |
| | The slowest 1% took | 38.8 ms | **17.0 ms** |
| | The longest frame | 47.2 ms | 30.6 ms |

60 is the game's own limit. "After" also has [fast sync](../engine/README.md#fast-sync), without which the slowest 1% in circles take 25.1 ms. [How fast games run](performance.md) has more numbers.

The Mac was in use while we looked for the reasons. So the shares of time below are good to a few percent, and the frames per second beside them are only hints.

## The three threads that matter

| Thread | What it does |
|---|---|
| The game's first thread | Runs the game and makes all Direct3D calls |
| DXMT's encoder | Turns those calls into Metal's |
| The x87 thread | Calculates with the old floating point unit, more than half of its time. The game also has about 30 others, which mostly wait |

## Each frame waited for the one before it

The game asks for a frame latency of 0, which on Windows means the default, 3 frames. DXMT took it literally: the game waited until the graphics chip had finished the very frame it had just sent. So the first thread, the encoder and the chip worked one after the other.

| `mw-circles`, share of the first thread | Game's own code | DXMT | Metal calls | Wine | Waiting |
|---|---|---|---|---|---|
| Latency 0 | 12% | 8% | 16% | 12% | 53% |
| Latency 3 | 26% | 19% | 37% | 18% | 1% |

"Game's own code" includes x87. The frames per second went from 22–28 to 54–59, the higher ones with a newer build of our engine. A latency of 1 or 2 did as well as 3, as far as single runs can tell. Our engines have this fix if `engine.json` lists `default-frame-latency`. With any other engine, `FrameLatency=3` in the game's settings does the same, and [the recipe](../recipes/nfs-most-wanted-2012/README.md#settings-and-why) sets it for new games. On the ready-made engine that's [60 instead of 30](performance.md#on-other-engines) frames a second.

## The first thread left 32-bit code for every constant

The game keeps its constants in about 750 small buffers and changes them with `UpdateSubresource`, over and over. They're in memory that 32-bit code can't reach, so each time DXMT had to switch to 64-bit code on the Mac's side, to copy as little as 16 bytes. Now such buffers get their memory from a pool that 32-bit code can write itself, once they've changed eight times.

| `mw-drive`, share of the first thread | Runs | Metal calls | Game's own code | DXMT | Wine and waiting |
|---|---|---|---|---|---|
| Before | 3 | 28–32% | 19–24% | 13–17% | 27–40% |
| After | 5 | under 1% | 14–23% | 8–17% | 61–77% |

"Wine and waiting" is mostly the time until the next frame is due. So this made no frame shorter: the drive already held 60 frames a second. It leaves more room for a race. The graphics chip needs less for a frame too, 9.2 instead of 10.8 ms in circles, probably because it no longer copies the constants.

The pool takes a little of the game's 32-bit memory. After one drive, 885 MB were in use and the biggest free piece had 1,058 MB. In two runs without it, 844 and 862 MB were in use, and the biggest pieces had 1,116 and 1,097 MB. So there's still plenty.

## What is left

- **The first thread has time to spare.** It asks for the time again and again until the next frame is due, which looks like the game's own limit of 60 frames a second.
- **The x87 thread doesn't hold up the frames, but it's the next one that could.** It's busy for about 60% of the time, 92% in the worst second, and it's as busy at 25 frames a second as at 56. A race with many cars may take more: nobody has measured one.
- **The graphics chip** needs about 9 ms for a frame, of the 16.7 it has.

## Look for yourself

```sh
tests/speed/where.py run mw-drive --engine DIR
```

This plays the scene once and looks at each thread 200 times a second: which code is it in, and who called it? It changes nothing in the game. [tests/README.md](../tests/README.md#what-a-games-threads-do) says more.
