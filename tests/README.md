# Testing

| Command | What it checks |
|---|---|
| `tests/run-probes.sh ENGINE_DIR` | An engine: Direct3D, windows and both sandbox tests |
| `tests/sandbox-breakout-test.sh [--local\|--internet]` | That nothing gets out of the sandbox, also through a folder it may write to, with open UDP ports, with connections on this Mac, or with the internet. And that a helper beside it can do no more than `tools/sandbox/sandboxed-helper` says. Needs no engine and opens no window |
| `tests/signing-key-test.sh` | That a sandboxed program can't read the key that BrokeMyArm is signed with, or sign with it. Needs no engine and opens no window |
| `tests/engine-install-test.sh` | That installing a ready-made engine leaves nothing half done: cancelled, offline, a full disk, a wrong checksum, killed, two at once. Needs no engine, opens no window and downloads nothing |
| `tests/launcher-test.sh ENGINE_DIR [32\|64] [--sandbox]` | An engine with a pretend game launcher: updates, services, HTTPS, downloads, starting a game. Also inside the sandbox with internet |
| `tools/test-turn tests/chromium-test.sh ENGINE_DIR [steam\|ea\|separate]...` | An engine with real Chromium, as built into launchers: its page, clicks, typing, resizing, a second window. Downloads a pinned sample once |
| `tests/launcher-app-test.sh ENGINE_DIR [--no-sandbox]` | The same pretend launcher through `bma`: installed with its games on a disk image, a game played and quit, the launcher quit. In the sandbox with internet, or with `--no-sandbox` without one |
| `tests/connections-test.sh ENGINE_DIR` | That the list of network connections has the right ports, that a program in a sandbox without internet hears that no network is connected, and that a program can offer hundreds of COM objects to others. Opens no window |
| `tests/own-desktop-test.sh ENGINE_DIR` | That a launcher's game with a window of its own goes there with all of its threads, so that it hears of keys also when it has its window in a second one. Opens no window |
| `tools/test-turn tests/sync-test.sh ENGINE_DIR [on\|off] [--soak SECONDS]` | That threads and programs that wait for each other never lose a wake-up, with [fast sync](../engine/README.md#fast-sync) and without it: programs and threads that are killed or suspended, tens of thousands of objects, two sandboxed prefixes at once. Opens no window |
| `tools/test-turn tests/step-back-test.sh ENGINE_DIR [--sandbox]` | That a launcher steps back while a game is in front, and is back when it isn't. Also inside the sandbox with internet |
| `tools/test-turn tests/display-test.sh ENGINE_DIR` | That the display stays on while a game is in front, but not for its launcher. Takes the focus, so it only runs when nobody has used the Mac for five minutes |
| `tests/avx-test.sh ENGINE_DIR` | That a program sees AVX only if it's asked for, and keeps its values in those registers. Opens no window |
| `engine/window-test/*.sh ENGINE_DIR` | What macOS shows of a window: scaling, pictures from another process, flashing. See [engine/README.md](../engine/README.md) |
| `tests/test-turn-test.sh` | That turns run one at a time and wait while the owner plays and for others who share the lock, and what `--status` says. Uses a copy of `tools/test-turn` with a lock of its own, so it's never in the way. Needs no engine and opens no window |
| `tests/quiet-mac-test.sh` | That our builds pause during a speed test and always go on afterwards, also when it gets killed. Needs no engine and opens no window |
| `tests/speed-test-test.py` | That `tools/speed-test` tells a real difference from chance, and what disturbs a run. Needs no engine and opens no window |
| `tests/speed/where.py check --engine ENGINE_DIR` | That `where.py`, below, is right about a program that knows its own answer. Opens no window |
| `tests/capture-test.py ENGINE_DIR [NAME...]` | `tools/game-test` itself |
| `tools/game-test run -- PROGRAM` | A program: did it start, what does it look like, did it exit cleanly |

Run `tools/fetch-prebuilt-engine.sh` first. It installs the compiler these use.

The ones with an engine open windows, so on a shared Mac take a turn for them:
`tools/test-turn tests/capture-test.py "$engine"`. Wrap `game-test run` the same
way, but not `game-test shot`, which would wait for the run's own turn to end.
To measure speed, use `tools/test-turn --speed`: it also makes the Mac quiet.

## game-test

Runs a Windows program in the sandbox with nobody watching, saves pictures of
what it draws and writes a report.

```sh
# Pictures at 5 and 20 seconds, then stop. Program from a folder it may only read.
tools/game-test run --read ~/games/foo --shot-at 5,20 --stop-after-shots -- ~/games/foo/foo.exe

# A game installed in its own run directory, on the engine that can draw DXMT in a window.
engine=$(tools/fetch-prebuilt-engine.sh wine-8.16-3shain)
tools/game-test run --engine "$engine" --run-dir ~/Library/Caches/brokemyarm/games/foo \
    --time-limit 600 --shot-at 30 -- 'C:\Games\Foo\foo.exe' -windowed

# While it runs, from another terminal: a picture now.
tools/game-test shot REPORT_DIR
```

`run` prints the report directory first. `PROGRAM` is a Mac path (inside the run
directory or a `--read` one), a Windows path, or a name Wine can find, such as
`explorer`.

| Option | Meaning |
|---|---|
| `--engine DIR` | Wine install. Default: the one `tools/fetch-prebuilt-engine.sh` gives |
| `--run-dir DIR` | Keep the Wine prefix here. Default: a new one, deleted afterwards |
| `--read DIR` | Another directory the program may read. Repeatable |
| `--udp-port PORT` | Let the program talk to what waits at this UDP port on this Mac. It has to connect its socket to `127.0.0.1` without binding it first, and gets answers only from there. Repeatable. Default: no network at all |
| `--helper 'PROGRAM [ARGS...]'` | Run this Mac program beside it, in [a sandbox of its own](../tools/sandbox/sandboxed-helper) that lets it wait at those ports and send UDP packets anywhere. It starts first. At the end its input is closed, and two seconds later it's killed. If it ended by itself before that, there is a warning |
| `--cwd PATH` | Working directory inside Wine. Default: the program's |
| `--desktop WIDTHxHEIGHT` | Run it in a Wine desktop of this size, in a window called TEST-do-not-play |
| `--shot-at S[,S...]` | Save a picture this many seconds after the program starts |
| `--stop-after-shots` | End the run once those are saved |
| `--key S:tap\|down\|up:KEY` | Press a key this many seconds after the program starts, such as `22:tap:ENTER`. Repeatable. The names of the keys are in `tests/harness/keys.h`. Only once the program has drawn something |
| `--pad S:tap\|down\|up:BUTTON` | Press a button of a made-up controller, such as `22:tap:A` or `30:down:RT`. Repeatable. See [A controller](#a-controller) |
| `--pad S:set:AXIS=VALUE` | Move one of its sticks or triggers, such as `40:set:LX=-0.5` |
| `--longest-frame MS` | Let the times of `--shot-at`, `--key` and `--pad` wait while the program stands still. See [When the program stands still](#when-the-program-stands-still) |
| `--first-frame-at MS` | With `--longest-frame`: what the time is at the program's first frame, however long that took |
| `--silent` | Play silence. The program still has a sound device, so its sound code does all its work. `silenced` in the report lists the processes this worked for |
| `--time-limit S` | How long the program may run (default 60) |
| `--boot-limit S` | How long Wine may take to start it (default 180) |
| `--renderer gl\|vulkan` | Renderer for Wine's built-in Direct3D |
| `--env NAME=VALUE` | Set a variable. The sandbox passes on only `WINE*`, `DXMT_*`, `DXVK_*`, `MTL_*` and `MVK_*` |
| `--out DIR` | Report directory. Default: a new one in `$BMA_CACHE/reports` |

| `run` exits | Meaning |
|---|---|
| 0 | The program exited with status 0, or was stopped after its pictures |
| 1 | It exited with another status, or crashed |
| 2 | It hit the time limit |
| 3 | It didn't start, the run was interrupted, or the harness lost track of it |

When the program is a real game, use `--desktop`. Its window is then called
TEST-do-not-play, so that nobody mistakes it for their own game.

`shot` prints the paths of the new pictures. It waits up to 60 seconds
(`--wait`), which may include Wine starting up. Before the program has drawn its
first frame, the answer is a picture of its window, so ask again if you wanted a
frame.

By default the run has no Mono (.NET), no Gecko and no crash dialog. A program
that needs Mono wants `--env WINEDLLOVERRIDES=mscoree=b`.

### A controller

With `--pad` the program finds an Xbox controller that the harness makes up. Each run has
its own, so several can go on at once, and nothing has to be plugged in.

- Buttons: `A` `B` `X` `Y`, `LB` `RB`, `BACK` `START`, `UP` `DOWN` `LEFT` `RIGHT` for the
  D-pad, and `LS` `RS` for pressing the sticks in. `LT` and `RT` can be pressed like a
  button too.
- Axes: `LX` `LY` `RX` `RY` go from -1 to 1, and `LY=1` is forwards. `LT` and `RT` go from
  0 to 1.
- `tap` holds a button for a tenth of a second.
- The program gets one step each time it asks, so it notices all of them, also those that
  were due while it was still loading. `pad` in the report has the time at which it got each
  one. A step that it never got gives a warning.
- Many games don't ask while their window isn't in front, so the harness brings it there when
  a step is due.

The harness answers in place of XInput, so the program never finds a real controller there,
with or without `--pad`. Otherwise the person who plays with it would steer the test, and
the test would make it rumble. Programs that use DirectInput or raw input for controllers
still find a real one, and no made-up one. To hide it from those as well, set `Enable SDL`
to 0 and `DisableHidraw` to 1, both `REG_DWORD`, in
`HKLM\System\CurrentControlSet\Services\winebus` of the run directory's prefix. They count
from Wine's next start.

### When the program stands still

The times of `--shot-at`, `--key` and `--pad` count from the program's start. On a busy Mac a
game may load for some seconds longer than usual, and then all that follows comes too early.
With `--longest-frame MS` these times go on with each frame that the program presents, by the
time since the frame before, but by no more than MS.

- For a program that never takes longer than MS for a frame nothing changes. A pause of nine
  seconds counts as MS.
- Nothing is due while the program stands still. A picture is always a frame, the first one
  once its time has come, and not what the window holds. If the program hangs, the run ends at
  `--time-limit`, which still goes by the real time, with a warning for each missing picture.
- Up to the first frame these times are the real ones, so that a program that only shows a
  message still gets its pictures. How long the first frame takes depends on the Mac too. With
  `--first-frame-at MS` the time is always MS then, and goes on from there.
- Each process that draws has times of its own.
- It's for programs that draw all the time. One that only draws when something changes gets
  its keys late or never.

In the report, `at_ms` is always the real time since the start, and `clock_ms` is what it
counts as. Without the option they are the same.

### The report

| File | Contents |
|---|---|
| `report.json` | Outcome, processes, graphics API and layer, frame counts, windows and their text, pictures, warnings |
| `shot-<when>-p<pid>-<api>.png` | `<when>` is `t5000ms` or `request1`; `<api>` is `d3d8` to `d3d11`, or `gdi` |
| `output.log` | What Wine and the program printed |
| `helper.log` | What the program of `--helper` printed |
| `events.log` | What the harness saw, one JSON object per line |

A picture with `"source": "frame"` is the back buffer the program was about to
present. `"source": "layered"` is what a program handed to Windows for a layered window, such as a WPF installer's. `"source": "window"` is what GDI holds for the window, taken when the
program hasn't presented for two seconds: that's how you see a message box or a
launcher.

If the program crashes, `outcome.fault` names the module, the offset in it and
the address it failed to read or write. This comes from Wine's `+seh` channel,
which the harness turns on, so it also works for faults on Wine's own side of a
32-bit program.

### How it works

`bma-launch64.exe` starts the program suspended and loads `bma-hook32.dll` or
`bma-hook64.dll` into it. The DLL hooks the DirectX factory functions, then
`Present`, and follows child processes. The Windows side is in `tests/harness/`
and is compiled on first use into `$BMA_CACHE/harness-build/`.

The program can write anywhere in its run directory, including to the harness's
files there, so `game-test` reads them as untrusted input. The pictures and the
report are only as honest as the program.

It can also put a link in place of a folder there. `game-test` opens its own
folder before the program starts and reaches everything through that. When the
run ends it stops the program first, and only runs `wineserver` if the run
directory and prefix are still the folders it started with; otherwise it kills
the processes and says so in the report. A `--run-dir` that is a link is refused,
and `--out` can't be inside the run directory.

### What it can't tell you

- **A picture shows the frame the program presented, not what is on screen.** If
  Wine hides or misplaces that frame in the window, the picture still looks
  right. Upstream Wine does hide it when the window's GDI surface is flushed.
- **Only Direct3D 8 to 11 frames are captured.** Direct3D 12, OpenGL, Vulkan and
  DirectDraw programs get a window picture at most.
- **It changes the program it watches.** A DLL is loaded into it, so timing and
  memory layout differ from a plain run, and a bug that depends on either can
  appear or disappear.
- It doesn't say how fast a program runs, which is what [speed-test](#speed-test) is for,
  and it doesn't record sound.

## What other programs rely on

Programs outside this repo use these tools too, some of them an older copy, and they share this Mac's test turns with us. Adding something is fine. Before you change or remove any of this, tell the owner, so that those programs can follow:

- **`tools/game-test run`:** its options and exit codes, and that its first line is `report: DIR`. Also the names of the files in that folder.
- **`report.json`:** `outcome` with `state`, `exit_code`, `error` and `fault`; `pictures` with `label`, `path`, `width`, `height`, `at_ms`, `clock_ms` and `source`; `keys`, `pad`, `graphics.frames` and `warnings`.
- **`events.log`:** the `frames` events with `pid`, `api`, `count`, `at_ms` and `clock_ms`. Others read them while the program runs, in the folder `bma-session-*` of the run directory.
- **`tools/test-turn`:** a turn is an exclusive `flock` on `brokemyarm-test-turn.lock` in the folder that `getconf DARWIN_USER_CACHE_DIR` names. Others take the same lock shared, so that several silent test games run at once, but never during a turn of ours. The first line of `brokemyarm-test-turn.holder` beside it says who has the turn, and `--status` always prints one line.
- **`bma game play`**, `bma bottle ports` and the [tools for assistants](../core/README.md#tools-for-assistants).
- **A library of its own:** with `BMA_BOTTLES` set to an own folder, `bma game add --in-place` with `--program`, `--engine`, `--window` and `--full-screen`, `bma game play` with its exit codes, `bma run`, `bma ps` and `bma bottle delete --yes`. The app doesn't show what is in there, a new bottle is in the sandbox without internet, and its `data` folder is laid out like the run directory of `game-test`. That's how a program lets a person play a throwaway copy of a game. SIGINT, SIGTERM and SIGHUP end a game that `bma game play` started, except those that were ignored when it started.
- **[A helper beside a game](../core/README.md#ports-on-this-mac):** what it can do in its sandbox, that it starts in its own folder, and that its input is closed when it should end.

## Engine limits you will meet

- **Wine 11.23 (the default): 32-bit programs crash at random** in
  `wow64cpu.dll` (see [docs/feasibility.md](../docs/feasibility.md)). Reports and
  probe failures that match it say so. It is still a failure, and nothing is
  retried.
- **Wine 11.23 can't show DXMT in a window.** Direct3D 10 and 11 programs abort
  when they try. Use the 8.16 engine for them.
- **Wine 8.16 can't run 32-bit Direct3D 9 and older.**

## Testing the harness

`tests/capture-test.py ENGINE_DIR` compiles the programs in `tests/programs/`,
runs them under `game-test` and checks pixels in the saved pictures. Give names
to run only some cases, such as `tests/capture-test.py "$engine" request`. It
opens small windows and takes several minutes, except for the `matcher`,
`folders` and `stopping` cases, which need no Wine.

It prints `PASS`, `FAIL`, `KNOWN` (a limit of that engine) or `KNOWN-CRASH` (the
random crash above), and exits 0, 1 if anything failed, or 2 if the only failures
were known crashes.

## speed-test

Measures how fast something runs on an engine, or compares two engines or settings.
It takes its own turns with `tools/test-turn --speed`, one for each run.

```sh
tools/speed-test run sync-32 --engine OLD --engine NEW              # two engines take turns: old, new, new, old, ...
tools/speed-test run mw-circles --engine DIR --set DXMT_CONFIG=...  # without and with a setting
tools/speed-test run mw-circles --engine DIR --set size=1280x720    # also one of the game's own, such as Reverb=1
tools/speed-test run mw-drive --engine DIR --cold                   # each run with empty shader caches
tools/speed-test compare RESULT RESULT                              # two results from before
```

| Scene | What it does |
|---|---|
| `mw-title` | Most Wanted's title screen, for 30 seconds. Always the same pictures |
| `mw-circles` | Most Wanted, driving in circles in one place for a minute: the same view again and again. Use this to compare |
| `mw-drive` | Most Wanted, driving through the city for a minute, for freezes while it loads new streets. The traffic is different each time, and the car soon goes another way, so runs differ a lot |
| `sync-32`, `sync-64` | Threads that wait for and wake each other: events, semaphores, one of several, a mutex |
| `draw-32`, `draw-64` | 14,400 small draw calls in each frame, until the graphics chip is done |
| `shaders-32`, `shaders-64` | 300 shaders that no cache can know, and how long until the picture of each is there. Then the same ones again |
| `burst-32`, `burst-64` | 24 new shaders in one frame, and how much longer a thread takes meanwhile that works like a game's |
| `x87-32`, `x87-64` | A reverberation with the old floating point unit, and the same one with SSE2 |
| `jobs-32`, `jobs-64` | 60 frames a second whose work is spread over eight threads, while a thread with the lowest priority mixes sound |
| `calls-32`, `calls-64` | A system call that Wine answers by itself, and one for Wine's server |
| `start-32`, `start-64` | From starting Wine to the first picture |

Each number has the average of all runs, the lowest and the highest one. A
difference counts as real if every run of one side is better than every run of the
other, and the averages are further apart than runs of the same side. With three runs
of the same thing, chance still looks like that for 1 number in 20, with five for 1 in
500. So give a close result more `--runs`.

- One run of each side warms the shader caches up and doesn't count, except with `--cold`.
- A run during which something else used more than 1.5 processor cores isn't quiet. The
  table then says so, and it isn't a result.
- `--busy` doesn't wait for a quiet Mac. It's for trying things out.
- Results go to `$BMA_CACHE/speed-results`. The folder next to a result has what the
  program printed and, for the game, pictures from right before and after the part that
  counts. Look at them: is it the right place?

`tests/speed/compare-engines ENGINE_DIR OTHER_ENGINE_DIR` measures all of this except the
title screen on two engines and writes one table. It takes about an hour and a half on a
quiet Mac. If the Mac gets busy it exits with 75. Start it again later, and it goes on from
there.

`tests/speed/pace.py ENGINE_DIR SET` measures how evenly frames appear: at each rate of the
display (`rates`), beside a busy launcher (`launchers`), and in Game Mode (`game-mode`,
which takes the focus). It takes no turn itself, so run it with `tools/test-turn --speed`.

The numbers for frames come from Metal's own overlay, which is invisible here. It
says how long each picture stayed on the display, not how fast the game could go. So
at 60 Hz, frames take 16.7 ms, 33.3 ms and so on.

Most Wanted needs the game in `$BMA_CACHE/games/nfs-most-wanted-2012`, which it only
reads. It plays a copy in `$BMA_CACHE/speed-test`, silently, with the settings at the
top of the script.

## What a game's threads do

`tests/speed/where.py` says what the threads of a 32-bit game do with their time:
calculate with the old floating point unit (x87), run other code of the game, draw with
DXMT, call Metal or Wine, or wait. For the threads that do the most, it names the
functions and who called them.

```sh
tests/speed/where.py run mw-drive --engine DIR                   # one of the game's scenes of speed-test
tests/speed/where.py run mw-circles --engine DIR --set Reverb=1  # with one of its settings
tests/speed/where.py report FILE --engine DIR --program EXE      # a run from before
```

200 times a second, it stops each busy thread for about 0.1 ms and notes the address it's
at. It doesn't need a quiet Mac: the shares are good to a few percent. The
frames per second that it prints are only a hint then.
[docs/most-wanted-speed.md](../docs/most-wanted-speed.md) has what it found.
