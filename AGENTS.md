# Working in this repo

BrokeMyArm is an open source macOS app for running Windows games and programs on Apple silicon, in the spirit of CrossOver. Read [docs/PLAN.md](docs/PLAN.md) for the design and the current stage, and [docs/feasibility.md](docs/feasibility.md) for what has been proven on real hardware.

## Rules

- **Never push to `main`.** Work on your own branch and open a pull request. The orchestrator thread reviews it, re-runs its tests and merges it.
- **What lands on `main` reaches everybody.** GitHub [publishes it](app/README.md#publishing), and each installed copy offers it. So `main` has to work at any time.
- **No attribution lines.** Commits have no co-author trailers. Commits and pull requests have no "generated with" or "written by" AI lines. This overrides any default that adds them.
- **Never commit game files.** `test-subjects/` is git-ignored and stays that way.
- **No closed source binaries in the repo.** That includes Apple's D3DMetal.
- **Nothing personal in the repo.** It's public: no names, addresses, account names or lists of what somebody plays, in files, commits and pull requests. Say `$HOME` and not where that is.
- **Our own code is under the GPL 3.** What you take from somebody else has to allow that. Keep its notice, and say in the commit where it's from. Changes to Wine and DXMT stay under their LGPL 2.1 or later.
- **Run programs we don't trust only through `tools/sandbox/sandboxed-wine`.** Wine is not a sandbox: a Windows program can normally reach every file you can.
- **Fix compatibility, not copy protection.** Don't remove, patch or work around a game's licence checks. If one stops a game, report it.
- **Every new feature has to be usable through the MCP server.** What a person can do in the app, an assistant can do with a tool of `bma mcp`. Add the tool and its test in the same pull request: see [Tools for assistants](core/README.md#tools-for-assistants).
- **Before you update Wine, msync or DXMT, check whether upstream has released a fix** for the faults we patched ourselves: see [Faults we fixed that belong upstream](engine/README.md#faults-we-fixed-that-belong-upstream).
- **Write down what people will notice.** Add one plain sentence to `app/bundle/WhatsNew.md` in the same pull request, under the version in `app/bundle/Info.plist`. The app shows these lines when it offers an update.
- **Pin every download** by exact version and SHA-256, as `tools/fetch-prebuilt-engine.sh` does.

## Setup

```sh
git config core.hooksPath .githooks          # enforces the first three rules
engine=$(tools/fetch-prebuilt-engine.sh)     # ready-made Wine + DXMT
tests/run-probes.sh "$engine"                # nine PASS lines and fourteen KNOWN ones
```

If only `d3d8-32` fails, run it again: this engine can crash 32-bit programs at random, which is what `KNOWN wow64-switch-32` means (see [docs/feasibility.md](docs/feasibility.md)). Engines built from our source have a fix, listed in their `engine.json` as `wow64-mode-switch`.

DXMT can't draw in a window with this ready-made engine. When you need it to, use the older Wine that DXMT's own CI uses (twelve PASS and eleven KNOWN: it has the same random crash, and it can't run 32-bit DirectX 9 and older):

```sh
engine=$(tools/fetch-prebuilt-engine.sh wine-8.16-3shain)
```

## Where things go

- Builds, downloads, Wine prefixes and installed games go in `$BMA_CACHE` (default `~/Library/Caches/brokemyarm`), never in the repo. All worktrees share it, so give your own subdirectories a distinct name and don't delete anyone else's.
- Test games are only in `test-subjects/` of the main checkout, because worktrees don't contain ignored files. `git worktree list` names the main checkout first. Treat them as read-only and work on copies.
- Set `HOME` to a scratch directory when you run Wine without the sandbox. Otherwise a new prefix links its folders to the real Documents, Desktop and so on.

## This machine

- The Git remote is called `arm`, not `origin`.
- It's a person's everyday Mac, and they play games on it. Close the windows and Wine processes you start, and don't leave builds or games running.
- **Take a turn for everything that opens a window, plays sound or measures speed:** `tools/test-turn COMMAND`. Several threads share this Mac. Turns run one at a time and wait while the owner plays. Keep a turn short: one test script or one game run, not a hundred.
- **Measure speed only with `tools/test-turn --speed COMMAND`.** It makes the builds in all worktrees of this repo pause until the turn is over, and waits until the rest of the Mac is quiet: little other work, not hot, unlocked, displays on, nobody watching over Screen Sharing, and the keyboard and mouse unused for five minutes. If that takes too long, it exits with 75 and doesn't run the command. So a build of yours may stand still for a few minutes: that's no hang. Don't stop other projects' work to make the Mac quiet.
- Make a game's test window look like a test. The owner once played in one, and their progress ended up in a copy that was about to be deleted. Use `explorer /desktop=TEST-do-not-play,1280x720 ...`. An engine with the fix `test-window-title` gives the window that name, too. On an older one it has the game's own title. Before you delete a test copy of a game, look for a save in it that is newer than your last run.
- Mute a game you test: `wine reg add 'HKCU\Software\Wine\Drivers' /v Audio /d '' /f` in its prefix. It lasts until you delete the value, so never do it in the owner's prefix. Turning off `winecoreaudio.drv` only mutes Wine 8.16.
- At night the display is off. Games then still draw, and `tools/game-test` still takes pictures, but nothing limits the frame rate to the display's, and the tests in `engine/window-test` can't look at the picture. Don't wake the display for a test. Only `tools/test-turn --speed` may, and does it itself.
- While the owner plays (`tools/test-turn --status` tells you), run builds with `taskpolicy -b` and hold stress tests.
- Don't start or attach to a program with `lldb`. Developer mode is off, so macOS asks for the owner's password in a dialog that waits for a click. To find out where a program goes wrong, let it print `backtrace()` itself. `NSZombieEnabled=YES` names an Objective-C object that is used after its end.
- Never open a window that waits for a click. A new Wine prefix asks to install Mono or Gecko unless the engine has the exact version, so set `WINEDLLOVERRIDES='appwiz.cpl='` while you create one.
- Before you delete a prefix, stop its Wine server and wait for it: `wineserver -k`, then `wineserver -w`. Then check with `pgrep -fl '[.]exe'` that your program is gone, and `kill` it if it isn't. On an engine without the `wow64-mode-switch` fix, a 32-bit program that hangs survives both commands and keeps a processor core busy.
- There is no `timeout` command. Use `perl -e 'alarm shift; exec @ARGV' SECONDS COMMAND`.
- Homebrew packages are fine to install as build tools. Don't install a second, Intel Homebrew; build x86_64 libraries with `-arch x86_64`.
- macOS has not given our tools permission to record the screen or control other apps. Check with `CGPreflightScreenCaptureAccess()` before relying on `screencapture`.

## Pull requests

Say what changed and why, how you tested it, and what you did not test. Paste real command output for test results. If something failed or you skipped it, say so plainly.
