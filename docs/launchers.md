# Game launchers

People install Steam or the EA app in a bottle, sign in there and download the games they own. The launcher starts them, so their copy protection works the way the publisher intends.

**No real launcher has been tried yet.** Everything here about Steam and the EA app comes from public sources, read on 22 December 2026. What we have tested is a pretend launcher of our own that does the same difficult things (see [Our test](#our-test)).

## What we expect

| | Steam | EA app |
|---|---|---|
| Installs | Likely | Likely |
| Shows its window | Only on an engine that adds switches to its browser | Same |
| Signs in | Likely | Likely |
| Downloads games | Likely | Likely |
| Plays games without anti-cheat | Depends on the game | Depends on the game |
| Plays games with kernel anti-cheat | No | No: this rules out recent Battlefield and EA Sports FC games |

A launcher needs the internet. Without the sandbox, which is the default, everything in its bottle can also reach the person's files. In the **sandbox with internet** it can't. Our pretend launcher works there, but nobody has tried a real one: see [Trying it in the sandbox](#trying-it-in-the-sandbox).

## The biggest obstacle: the window stays black

Both launchers draw their pages with an embedded Chromium browser. Chromium draws from a second process, its GPU process, into a window that belongs to the first. Upstream Wine's Mac driver and DXMT refuse that: "Cross-process child window Metal swapchains are not implemented" and "cross-process swapchain not supported yet".

Reports of a black Steam window with this combination: [Wine bug 60263](https://bugs.winehq.org/show_bug.cgi?id=60263), [DXMT issue 141](https://github.com/3Shain/dxmt/issues/141), [Gcenx issues 170](https://github.com/Gcenx/macOS_Wine_builds/issues/170) and [174](https://github.com/Gcenx/macOS_Wine_builds/issues/174). The Windows programs start and sign-in works behind the black picture, so a black window doesn't mean the launcher is broken.

There are two ways out. Our engine has both, and each launcher's bottle has a setting that chooses, because nobody can tell which one works better before trying the real launcher. In the app, the launcher's page has **Its window stays black or empty** with the button **Try the Second Way**. It quits the launcher, changes the setting and opens the launcher again. In a terminal, quit the launcher first, run this and open it again:

```sh
bma launcher browser "Steam" separate-process   # way 2; one-process is way 1, the default
```

An assistant does the same with `launcher_browser` of `update_bottle`.

**1. Switches that keep the browser in one process.** This is the default. Steam doesn't pass on such switches from its own command line (measured in DXMT issue 141), so Wine has to add them when the browser starts. Recipes list them under `browserArguments`. Only engines whose `engine.json` names the feature `browser-arguments` add them.

| Program | Switches | Reported to work by |
|---|---|---|
| `steamwebhelper.exe` | `--no-sandbox --in-process-gpu --disable-gpu` | [Alloy](https://github.com/FlakeIdea/alloy/blob/main/patches/wine/0001-kernelbase-steamwebhelper-in-process-gpu.patch), on CrossOver's Wine 11 |
| `steamwebhelper.exe` | `--disable-gpu --single-process` | [Soju](https://github.com/BCD1210/soju/blob/main/docs/STEAM-GAMES.md), on upstream Wine 11.0. It also starts Steam with `-no-cef-sandbox -cef-single-process -noverifyfiles` |
| `EADesktop.exe` | `--in-process-gpu` | [Alloy](https://github.com/FlakeIdea/alloy/blob/main/patches/wine/0037-kernelbase-ea-app-in-process-gpu.patch). With `--disable-gpu` as well, its window stayed empty |

None of these reports used Wine 12, and they don't agree on the best set for Steam. Others replace `steamwebhelper.exe` with a program of their own. We don't: Steam puts the original back when it updates.

**2. Let one process show what another one draws.** The browser then runs as it was made to, without switches. It needs an engine whose `engine.json` names the feature `cross-process-windows`. The process that draws puts its Metal layer in a `CAContext`, and the process with the window shows that with a `CALayerHost`. Chromium does the same on macOS. The code is in `dxmt.c` of Wine's Mac driver, and learned from [neutron](https://github.com/codeWonderland/neutron/blob/main/tools/wine-dxmt/winemac-remote-metal.patch), which does it for Wine 11.18. Our tests cover windows that move, change size, hide and close, and processes that crash. Two things may look wrong in a real launcher:

- Browser windows that overlap inside one window are stacked in the order they were made.
- The picture may flash while you change the window's size, if the browser makes a new swap chain each time. neutron keeps the old picture for another 250 ms to avoid that.

## Steam

| | | Source |
|---|---|---|
| Official page | <https://store.steampowered.com/about/> | |
| Installer | `SteamSetup.exe`, 32-bit. It only installs an updater, which downloads the rest at the first start | [Winetricks](https://github.com/Winetricks/winetricks/blob/master/src/winetricks) (`load_steam`) |
| Folder | `C:\Program Files (x86)\Steam`, also since the client is 64-bit | [Winetricks](https://github.com/Winetricks/winetricks/blob/master/src/winetricks), [Gcenx issue 170](https://github.com/Gcenx/macOS_Wine_builds/issues/170) from September 2026 |
| Windows version | 64-bit Windows 10 or 11, since 2026. Wine 12 says it's Windows 10 unless told otherwise | [Report on the change](https://www.club386.com/?p=125304) |
| Browser | `steamwebhelper.exe` in `bin\cef\cef.win7x64`, 64-bit | [DXMT issue 141](https://github.com/3Shain/dxmt/issues/141) |
| Service | "Steam Client Service", for installing games' extras. Steam also runs without it | Assumed |
| Fonts | Arial and Times New Roman. macOS has both, and Wine uses the Mac's fonts | [Wine bug 37110](https://bugs.winehq.org/show_bug.cgi?id=37110) |
| .NET, Visual C++ | Not needed for Steam. It installs what each game needs before the first start | Assumed |
| Start a game | `steam.exe -applaunch ID` | [Valve](https://developer.valvesoftware.com/wiki/Command_line_options) |
| Quit | `steam.exe -shutdown` | [Valve](https://developer.valvesoftware.com/wiki/Command_line_options) |
| List of games | `steamapps\libraryfolders.vdf`, then `steamapps\appmanifest_ID.acf` in each folder | [Lutris](https://github.com/lutris/lutris/blob/master/lutris/util/steam/appmanifest.py) |

Known failures:

| What happens | Cause and fix |
|---|---|
| Black window | See above |
| "Unexpected Transport Error" 0x3008 or 0x3016, or the window can't connect | On macOS 27.3 a network filter such as LuLu or Microsoft Defender hides a connection's port from Wine. It's a macOS bug; turn the filter off ([Wine bug 60704](https://bugs.winehq.org/show_bug.cgi?id=60704)). A VPN such as Tailscale isn't known to do it, but is worth quitting to find out |
| Sign-in waits forever, also with a QR code | Wine's `bcrypt` lacked `OpaqueKeyBlob` for key pairs ([Gcenx issue 159](https://github.com/Gcenx/macOS_Wine_builds/issues/159)). Wine 12.0-rc3 has it |
| Pages without any text | Wine didn't find FreeType. The log says "cannot find the FreeType font library" ([DXMT issue 141](https://github.com/3Shain/dxmt/issues/141)) |
| Buttons stop reacting after 11 to 13 games | Steam waits for more than 64 things at once, which Wine can't do. Quit Steam and open it again ([Wine bug 60334](https://bugs.winehq.org/show_bug.cgi?id=60334)) |
| No window at all after a crash | Chromium left a lock behind. Delete `SingletonLock` in Steam's `htmlcache` folder ([Soju](https://github.com/BCD1210/soju/blob/main/docs/STEAM-GAMES.md)) |

Advice that looks useful but is out of date: `-no-cef-sandbox`, `-cef-disable-gpu` and similar options for `steam.exe`, `-vgui`, `-noreactlogin`, and disabling `libglesv2.dll`. Steam has dropped or filtered them, or they make things worse ([Gcenx issue 174](https://github.com/Gcenx/macOS_Wine_builds/issues/174), [Wine bug 53802](https://bugs.winehq.org/show_bug.cgi?id=53802)).

## EA app

| | | Source |
|---|---|---|
| Official page | <https://www.ea.com/ea-app> | |
| Installer | `EAappInstaller.exe`, about 2 MB. It downloads the rest, about 2.5 GB when installed | [Unifideck](https://github.com/mubaraknumann/unifideck/blob/staging/docs/feasibility/ea.md) |
| Folder | `C:\Program Files\Electronic Arts\EA Desktop\EA Desktop` | [Heroic](https://github.com/Heroic-Games-Launcher/HeroicGamesLauncher/blob/main/src/common/sideload_presets.ts) |
| Programs | `EALauncher.exe` starts `EADesktop.exe`, which holds the browser. Its helpers are called `EACefSubProcess.exe` | [Unifideck](https://github.com/mubaraknumann/unifideck/blob/staging/docs/feasibility/ea.md), [Alloy](https://github.com/FlakeIdea/alloy/blob/main/patches/wine/0037-kernelbase-ea-app-in-process-gpu.patch) |
| Service | `EABackgroundService`. If it's missing, the app asks to be installed again and again | [CodeWeavers' forum](https://www.codeweavers.com/compatibility/crossover/forum/ea-app?msg=348782) |
| .NET | Its installer needs Mono, which our engines include | [Wine bug 56266](https://bugs.winehq.org/show_bug.cgi?id=56266) |
| Fonts | Its browser crashed without Microsoft's core fonts. macOS has those | [Wine bug 56266](https://bugs.winehq.org/show_bug.cgi?id=56266) |
| Start a game | `EALauncher.exe "origin2://game/launch?offerIds=ID&autoDownload=1"`, which also offers to download it | [Lutris](https://github.com/lutris/lutris/blob/master/lutris/services/ea_app.py) |
| Quit | No option is known. Its own menu works, or force quit | |
| List of games | One folder per game in `C:\Program Files\EA Games`, each with `__Installer\installerdata.xml` | [Lutris](https://github.com/lutris/lutris/blob/master/lutris/services/ea_app.py) |
| Another folder for games | `user.downloadinplacedir` in `AppData\Local\Electronic Arts\EA Desktop\user_*.ini` | [Mod Organizer](https://github.com/ModOrganizer2/modorganizer-basic_games/blob/master/eadesktop_utils.py) |

The EA app also has a list of all games in `C:\ProgramData\EA Desktop`, but encrypts it. We don't read that one. Our list therefore can't tell a game that is downloading from one that's ready.

Known failures:

| What happens | Cause and fix |
|---|---|
| Empty window, or none | See above |
| The window flashes white, most of all its title bar | Reported with other builds of Wine since 11.16: painting a part of a window with GDI hides its picture until the next frame ([Wine bug 60282](https://bugs.winehq.org/show_bug.cgi?id=60282)). Our engine doesn't do that to Direct3D 10 and 11, whether the app or its browser's own process draws. `engine/window-test/flash-test.sh` checks that. A picture that OpenGL draws into the painted window itself still flashes |
| Black sign-in window with Wine Staging | A Staging patch we don't have ([Wine bug 59918](https://bugs.winehq.org/show_bug.cgi?id=59918)) |
| A game doesn't start | With more than about 32,000 characters of environment variables ([Wine bug 56941](https://bugs.winehq.org/show_bug.cgi?id=56941)). We pass on very few |
| Broken after an update of the EA app | CrossOver 25.0.1 and 26.1 and Proton 11.0 had to fix this. Look for their changes ([CrossOver](https://www.codeweavers.com/crossover/changelog), [Proton](https://github.com/ValveSoftware/Proton/releases)) |

## What others changed in Wine for launchers

We haven't ported any of these, because we can't test them without the launchers. If something fails, look here first.

| Change | For | Where |
|---|---|---|
| Wait for more than 64 pipes | Steam after many games | [Wine bug 55705](https://bugs.winehq.org/show_bug.cgi?id=55705) |
| Read a connection's port once it's connected | Steam with a network filter | [Wine bug 60704](https://bugs.winehq.org/show_bug.cgi?id=60704) |
| Keep named keys | Epic Games Launcher's sign-in | [Alloy 0022](https://github.com/FlakeIdea/alloy/tree/main/patches/wine) |
| Pass on a packet's TOS and TTL | Valve's network code in games | [Alloy 0020](https://github.com/FlakeIdea/alloy/tree/main/patches/wine) |
| Use less memory for Chromium | Every Chromium browser: Wine uses hundreds of MB more for each process | [Wine bug 58805](https://bugs.winehq.org/show_bug.cgi?id=58805) |

CodeWeavers' [changelog](https://www.codeweavers.com/crossover/changelog) names these launcher fixes since version 23, without saying what changed: the EA app (23.0.0, 25.0.1), Steam's black window (23.0.1), Rockstar (24.0.5), GOG Galaxy and Epic (25.0.0, 26.3.0), and Steam's downloads and connections (25.1.0). The code is in the source archive of each release.

## Our test

`tests/launcher-test.sh ENGINE [32|64]` runs a pretend launcher, `tests/programs/moonbase.c`, against a small web server on this Mac. It does what real launchers do and what often goes wrong with Wine:

- A small installer downloads the launcher over HTTPS and starts it.
- The launcher runs a Windows service, talks to it through a named pipe, and starts a browser in a process of its own.
- It downloads its own update, replaces its program and starts again with the arguments it had.
- A second start hands its arguments to the first one and ends, as with `steam.exe -applaunch ID`.
- It downloads a game into a library on another drive, which is a folder on the Mac, and keeps Steam's kind of files about it.
- The game, `tests/programs/orbit.c`, only runs if the launcher started it. That is our own pretend licence check.
- The launcher notices when the game ends, and keeps running.

The test also checks HTTPS by itself, in 32 and 64 bits: a good certificate is accepted once the prefix trusts its authority, and one from another authority, for another name or from the past is refused. By hand, we also checked two public websites against the certificates that Wine takes from macOS.

It can't show that a real launcher works. Its pages are one colour drawn with Direct3D 11, not Chromium, and it doesn't sign in anywhere.

## The first real try

Do Steam first, then the EA app. You need an engine whose `engine.json` lists `browser-arguments` (`local-wine-12.0-rc3-dxmt-0.81-c4534ec9` is installed on this Mac and does; `engine/build.sh` makes others) and the app built with `app/build.sh`. Both go the same way up to the launcher's window. In the commands, `bma` is `app/build/BrokeMyArm.app/Contents/MacOS/bma`.

### Steam

1. In the app, **File > Install a Launcher**, choose Steam, **Open Page** and download `SteamSetup.exe`.
2. **Choose…** the file, leave the games in a folder on this Mac (`~/Games/Steam`, drive D:), leave **What it can reach** on **No sandbox**, **Install Without the Sandbox**. If it warns that the engine can't show a launcher's pages, stop and get a newer engine.
3. Click through the installer. Steam then updates itself for a few minutes and shows its sign-in window. Sign in.
4. In Steam, **Settings > Storage**, add drive D: and make it the default. Install a small game you own that has no anti-cheat.
5. The game appears on the Steam page and in All Games. Press **Play**. Quit it from its own menu, then check that Steam still runs.

When something fails, the Steam page has **Show Logs**, the engine and **Advanced** (log detail). **Stop Everything** is in the ⋯ menu at the top right, and in the question that **Quit…** asks. `bma launcher games Steam` says what the app sees.

| Problem | Look at | Try |
|---|---|---|
| Black window | The Steam page, "Its window stays black or empty". If it asks for a newer engine, change to one whose `engine.json` lists `cross-process-windows` | First: **Try the Second Way** there. Steam quits and opens again by itself. **Go Back to the First Way** undoes it |
| Black window both ways | With the first way, `pgrep -fl steamwebhelper` has to show `--in-process-gpu`. The log may say "cross-process" | Sign-in may still work behind it. Then change `browserArguments` in `recipes/steam/launcher.json` by adding `--single-process`, and add `"arguments": ["-no-cef-sandbox", "-cef-single-process", "-noverifyfiles"]`. Run `app/build.sh`, **Stop Everything**, open Steam again |
| Still black | Same | Add `--disable-d3d11 --enable-unsafe-swiftshader --use-gl=angle --use-angle=swiftshader` to the switches. If nothing works, see [the two ways out](#the-biggest-obstacle-the-window-stays-black) |
| Window can't connect, or 0x3008 | Is the Mac online? | Quit Tailscale, then **Stop Everything** and open Steam again |
| Sign-in fails or waits forever | Log lines with `bcrypt`, `ncrypt`, `secur32` or `winhttp` | Try the QR code, then the password |
| Download stalls | `bma launcher games Steam` (percent, paused), free space on the page's Drives | Pause and resume in Steam; quit Tailscale; **Stop Everything** and open again |
| No window after a crash | | Delete `SingletonLock` in Steam's `htmlcache` folder in the bottle |

### EA app

1. **File > Install a Launcher**, choose EA app, **Open Page**, download `EAappInstaller.exe`.
2. **Choose…** the file, keep the games folder (`~/Games/EA app`) and **No sandbox**, **Install Without the Sandbox**.
3. Click through. It downloads about 2.5 GB, then shows its sign-in window. Sign in.
4. In its settings, set the download location to a folder on drive D:. Install a small game without kernel anti-cheat.
5. The game appears on the EA app page. Press **Play**. Quit it from its own menu, then check that the EA app still runs. It has no known way to be asked to quit: use its own menu, or **Stop Everything**.

A game that is still downloading may already look ready in our list, because the EA app's own list is encrypted.

| Problem | Look at | Try |
|---|---|---|
| Black or empty window, or none | The EA app page, "Its window stays black or empty" | First: **Try the Second Way** there. The EA app can't be asked to quit, so this force quits it: let downloads finish first. **Go Back to the First Way** undoes it |
| The same both ways | With the first way, `pgrep -fl EADesktop` has to show `--in-process-gpu` and not `--disable-gpu` | In `recipes/ea-app/launcher.json`, add `--no-sandbox` to `browserArguments`, run `app/build.sh`, **Stop Everything**, open again |
| Asks to be installed again and again | Log lines about `EABackgroundService` | **Stop Everything**, open again. Then **Remove** it and install once more |
| Installer fails | The log. It needs Mono, which the engine includes | Run the installer again from the page |
| Window can't connect, or sign-in fails | Log lines with `winhttp`, `bcrypt`, `secur32` | Quit Tailscale, **Stop Everything**, open again |
| Download stalls | Free space on the page's Drives | Pause and resume; quit Tailscale; **Stop Everything** |
| Play does nothing | The log | Start the game in the EA app itself |

### Trying it in the sandbox

Do this once the launcher works without the sandbox, so that you know which of the two is to blame when something fails.

1. Quit the launcher, and **Stop Everything** if something still runs.
2. On its page, under **Safety**, set **Access** to **Sandbox with internet**. If it warns that the engine's Wine is too old for secure connections, change the engine first. If the games folder is also used by another bottle, both need the same setting.
3. Open the launcher. Look at the sign-in, a download, a game, and whether the launcher sees the game end.
4. To go back, stop it and choose **No sandbox**. That asks first, because everything that ran there can then reach your files.

What ran without the sandbox could already reach everything, so this only protects you from then on. For a clean start, install the launcher again and choose **Sandbox with internet** before you install.

Our own logs don't show what macOS refused, so the app can't tell you. The Mac's log does. Run these right after a failure:

```sh
# Services of the Mac that the sandbox keeps closed:
log show --last 5m --predicate 'process == "launchd" AND eventMessage CONTAINS "denied lookup"'
# Files, ports and the rest:
log show --last 5m --predicate 'process == "kernel" AND eventMessage CONTAINS "Sandbox:" AND eventMessage CONTAINS "deny"'
```

Some refusals are normal, and Wine works without what it asked for. Compare with the same minutes of a start that worked. The keychain (`com.apple.SecurityServer`) stays closed on purpose. Before anyone opens another service in `tools/sandbox/sandboxed-wine`, find out what else it gives away.
