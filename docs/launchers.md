# Game launchers

People install a launcher such as Steam in a bottle, sign in there and download the games they own. The launcher starts them, so their copy protection works the way the publisher intends.

**Steam and the EA app work.** The owner of this repo tried both on 22 December 2026. Nobody has tried the other four yet. What this page says about them comes from public sources, read on the same day.

## What works

Tried on macOS 27.3 with our own engine (`local-wine-12.0-rc3-dxmt-0.81-19d0c761`), in the sandbox with internet:

| | Steam | EA app |
|---|---|---|
| Installs and updates itself | Yes | Yes |
| Shows its window | Yes, [the first way](#the-biggest-obstacle-the-window-stays-black) | Same |
| Signs in | Yes, and stays signed in | Same |
| Keeps its games in a folder on the Mac | Yes, also downloads them there | The folder can be chosen. Nobody has downloaded a game yet |
| Uses a game that is already on the Mac | Not tried | Yes, once [the game's own setup has run](#a-game-that-is-already-on-the-mac) |
| Plays a game | You Have to Win the Game: 32-bit, OpenGL, full screen | Need for Speed: Hot Pursuit Remastered: 64-bit, Direct3D 11. The EA app's licence check and saved games in the cloud work |
| Plays a game without the internet | Not tried | Yes, for a few days: see [Without the internet](#without-the-internet) |
| Plays games with kernel anti-cheat | No | No: this rules out recent Battlefield and EA Sports FC games |

This is what we expect of the others:

| | GOG Galaxy | Epic Games Launcher | Ubisoft Connect | Battle.net |
|---|---|---|---|---|
| Installs | Likely | Likely | Likely | Likely, but may stop at 45% |
| Shows its window | Only on an engine that shows other processes' windows | Likely | Only on an engine that adds switches to its browser | Same as Ubisoft Connect |
| Signs in | Likely | Unclear: it needs an engine that keeps named keys | Likely | Unclear |
| Lists its games here | Yes | Yes | Yes, by the names of their folders | Yes |

[Soju](https://github.com/BCD1210/soju/blob/main/README.md) reports GOG Galaxy, Epic and Battle.net signing in and playing on Apple silicon, and Ubisoft Connect up to its sign-in window. It uses CodeWeavers' Wine 11 with changes of its own, so this shows what is possible, not what our engine does.

A launcher needs the internet to be installed and to sign in, so it runs in the **sandbox with internet**, unless the person chooses none. There, the launcher and its games can't reach the person's other files. See [In the sandbox](#in-the-sandbox).

### What only the real ones showed

Our pretend launcher passed all its tests before. These problems came up in the first two hours with the real ones, and are fixed:

| What happened | Why | Where we fixed it |
|---|---|---|
| Steam's first update waited a minute for each connection | The sandbox didn't let programs ask macOS which of a server's addresses to try first. The ones of IPv6 came first, and led nowhere | `tools/sandbox/sandboxed-wine` |
| The EA app was installed, but didn't open from here | It lives in a folder with its version as the name, and makes a Windows link to that | `WindowsLink.swift` |
| A game that the EA app plays wasn't in our list | It was in a folder that isn't the EA app's own. The registry has it | `recipes/ea-app/launcher.json` |
| A game's sound repeated, it stuttered, and its sound settings froze or crashed it | It mixes its sound in a thread with the lowest priority, and Wine gave that one the Mac's slow cores | Engine, `low-priority-threads` |
| The second display was black during a game | Wine made all displays black when a game changed the mode of one | Engine |
| One or two processor cores were busy all the time | macOS wanted to fill in passwords in Wine's windows, and the sandbox didn't let it start the service for that. It tried again without end | Engine |
| Changing the engine of the EA app's bottle failed | The EA app starts with Windows, so it opened during the change | `WindowsSetup.swift` |

## The tools that installers are made with

Steam's and the EA app's own installers run in the sandbox with internet: the owner clicked through both. Before that, we had tried installers of free software that are made with the same tools (`core/installers-test.sh`). They run in the sandbox too:

| Launcher's installer | Made with, as far as is known | Tried instead | Result |
|---|---|---|---|
| Steam's | NSIS, 32-bit | NSIS 3.13's setup program | Installs, clicked through |
| GOG's offline installers | Inno Setup, 32-bit | Inno Setup 6.7.4's setup program | Installs, clicked through |
| EA's | WiX Burn bundle with a .NET window | WiX 3.14.1's `wix314.exe` | Its .NET code runs with Mono and opens a window; silent mode (`/quiet`) installs. Its window draws correctly: under `tools/game-test`, the picture it hands to Windows shows every tile and label, with WPF's hardware drawing on or off, in spite of OpenGL errors in Wine's log |

An installer that starts its program when it's done keeps the installation going until that program is closed.

## The biggest obstacle: the window stays black

Steam and the EA app draw their pages with an embedded Chromium browser. Chromium draws from a second process, its GPU process, into a window that belongs to the first. Upstream Wine's Mac driver and DXMT refuse that: "Cross-process child window Metal swapchains are not implemented" and "cross-process swapchain not supported yet".

Reports of a black Steam window with this combination: [Wine bug 60263](https://bugs.winehq.org/show_bug.cgi?id=60263), [DXMT issue 141](https://github.com/3Shain/dxmt/issues/141), [Gcenx issues 170](https://github.com/Gcenx/macOS_Wine_builds/issues/170) and [174](https://github.com/Gcenx/macOS_Wine_builds/issues/174). The Windows programs start and sign-in works behind the black picture, so a black window doesn't mean the launcher is broken.

There are two ways out. Our engine has both, and each launcher's bottle has a setting that chooses. Steam and the EA app work with the first one, which is the default. Nobody has tried the second with them. In the app, the launcher's page has **Its window stays black or empty** with the button **Try the Second Way**. It quits the launcher, changes the setting and opens the launcher again. In a terminal, quit the launcher first, run this and open it again:

```sh
bma launcher browser "Steam" separate-process   # way 2; one-process is way 1, the default
```

An assistant does the same with `launcher_browser` of `update_bottle`.

**1. Switches that keep the browser in one process.** This is the default. Steam doesn't pass on such switches from its own command line (measured in DXMT issue 141), so Wine has to add them when the browser starts. Recipes list them under `browserArguments`. Only engines whose `engine.json` names the feature `browser-arguments` add them. Wine adds them only to a program that a Windows program starts. A program that is the browser itself and that we start, such as `upc.exe`, `Battle.net.exe` or `EADesktop.exe`, gets them from us on its command line.

| Program | Switches | Reported to work by |
|---|---|---|
| `steamwebhelper.exe` | `--no-sandbox --in-process-gpu --disable-gpu` | [Alloy](https://github.com/FlakeIdea/alloy/blob/main/patches/wine/0001-kernelbase-steamwebhelper-in-process-gpu.patch), on CrossOver's Wine 11 |
| `steamwebhelper.exe` | `--disable-gpu --single-process` | [Soju](https://github.com/BCD1210/soju/blob/main/docs/STEAM-GAMES.md), on upstream Wine 11.0. It also starts Steam with `-no-cef-sandbox -cef-single-process -noverifyfiles` |
| `upc.exe` (Ubisoft Connect), `Battle.net.exe` | `--no-sandbox --in-process-gpu --disable-gpu` | [Alloy](https://github.com/FlakeIdea/alloy/blob/main/patches/wine/0028-kernelbase-ubisoft-connect-browser-in-process-gpu.patch) added them after reports of empty windows. It doesn't say whether that helped |
| `EADesktop.exe` | `--in-process-gpu` | [Alloy](https://github.com/FlakeIdea/alloy/blob/main/patches/wine/0037-kernelbase-ea-app-in-process-gpu.patch). With `--disable-gpu` as well, its window stayed empty |

None of these reports used Wine 12, and they don't agree on the best set for Steam. The first set and the EA app's work in our engine. The EA app starts itself again after an update or a sign-in, and keeps its switch. Others replace `steamwebhelper.exe` with a program of their own. We don't: Steam puts the original back when it updates.

GOG Galaxy ignores such switches, and the Epic Games Launcher is reported not to need any. Their recipes have none, so the setting changes nothing for them.

**2. Let one process show what another one draws.** The browser then draws as it was made to. The only switch it keeps is `--no-sandbox`, if the recipe has it: that turns off Chromium's own sandbox, not ours, and without it a 32-bit Chromium shows no page in Wine. It needs an engine whose `engine.json` names the feature `cross-process-windows`. The process that draws puts its Metal layer in a `CAContext`, and the process with the window shows that with a `CALayerHost`. Chromium does the same on macOS. The code is in `dxmt.c` of Wine's Mac driver, and learned from [neutron](https://github.com/codeWonderland/neutron/blob/main/tools/wine-dxmt/winemac-remote-metal.patch), which does it for Wine 11.18. Our tests cover windows that move, change size, hide and close, and processes that crash. Two things may look wrong in a real launcher:

- Browser windows that overlap inside one window are stacked in the order they were made.
- The picture may flash while you change the window's size, if the browser makes a new swap chain each time. neutron keeps the old picture for another 250 ms to avoid that.

### What real Chromium did

We ran `cefclient`, the sample program of the Chromium Embedded Framework, in the sandbox without internet on `local-wine-12.0-rc3-dxmt-0.81-f65a64ee`, with a page of our own. Versions 126.0.6478.183 (64 and 32-bit) and 156.0.8078.149 (64-bit).

| Chromium | Way 1, Steam's switches | Way 1, EA's switch | Way 2, no switches | Way 2, only `--no-sandbox` |
|---|---|---|---|---|
| 126, 64-bit | Works | Works | Works | Works |
| 126, 32-bit | Works | Not run | **No page**: Chromium's sandbox crashes it (`SBOX_FATAL_CLOSEHANDLES`, both of two runs) | Works |
| 156, 64-bit | Works | Draws and resizes; clicks not checked | Works | Not run |

- "Works" means that the page draws, follows the window's new size, takes a click and typed text, opens a second window and quits with no process left. Clicks and keys came from Windows' `SendInput`, not from the Mac's mouse and keyboard.
- Only the 64-bit 126 run without switches stayed open for a minute. The others were closed after 20 to 30 seconds.
- The display was off. With it on, `engine/window-test/remote-test.sh` passes, so what another process draws into a window also shows on the screen.
- `cefclient` isn't `steamwebhelper`. This shows what the engine can do, not that a real launcher will.

## Steam

| | | Source |
|---|---|---|
| Official page | <https://store.steampowered.com/about/> | |
| Installer | `SteamSetup.exe`, 32-bit. It only installs an updater, which downloads the rest at the first start | [Winetricks](https://github.com/Winetricks/winetricks/blob/master/src/winetricks) (`load_steam`) |
| Folder | `C:\Program Files (x86)\Steam`, also since the client is 64-bit | [Winetricks](https://github.com/Winetricks/winetricks/blob/master/src/winetricks), [Gcenx issue 170](https://github.com/Gcenx/macOS_Wine_builds/issues/170) from September 2026 |
| Windows version | 64-bit Windows 10 or 11, since 2026. Wine 12 says it's Windows 10 unless told otherwise | [Report on the change](https://www.club386.com/?p=125304) |
| Browser | `steamwebhelper.exe` in `bin\cef\cef.win64`, 64-bit | The real Steam, 22 December 2026 |
| Service | "Steam Client Service", for installing games' extras. `steamservice.exe` runs; Steam's log says once that it failed to start, and nothing is missing | The real Steam |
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
| Folder | `C:\Program Files\Electronic Arts\EA Desktop\EA Desktop`. That is a link to `EA Desktop\VERSION\EA Desktop`, which changes with each update | [Heroic](https://github.com/Heroic-Games-Launcher/HeroicGamesLauncher/blob/main/src/common/sideload_presets.ts), the real EA app, 22 December 2026 |
| Programs | `EALauncher.exe` starts `EADesktop.exe`, which holds the browser. Its helpers are called `EACefSubProcess.exe` | [Unifideck](https://github.com/mubaraknumann/unifideck/blob/staging/docs/feasibility/ea.md), [Alloy](https://github.com/FlakeIdea/alloy/blob/main/patches/wine/0037-kernelbase-ea-app-in-process-gpu.patch) |
| Service | `EABackgroundService`. If it's missing, the app asks to be installed again and again | [CodeWeavers' forum](https://www.codeweavers.com/compatibility/crossover/forum/ea-app?msg=348782) |
| .NET | Its installer needs Mono, which our engines include | [Wine bug 56266](https://bugs.winehq.org/show_bug.cgi?id=56266) |
| Fonts | Its browser crashed without Microsoft's core fonts. macOS has those | [Wine bug 56266](https://bugs.winehq.org/show_bug.cgi?id=56266) |
| Start a game | `EALauncher.exe "origin2://game/launch?offerIds=ID&autoDownload=1"`, which also offers to download it | [Lutris](https://github.com/lutris/lutris/blob/master/lutris/services/ea_app.py) |
| Quit | No option is known. Its own menu works, or force quit. It stays signed in after a force quit | |
| Starts with Windows | `EALauncher.exe -silentOs`, in the registry's `Run` key. Wine doesn't start those programs when it opens another one | The real EA app |
| List of games | One folder per game in `C:\Program Files\EA Games`, each with `__Installer\installerdata.xml` | [Lutris](https://github.com/lutris/lutris/blob/master/lutris/services/ea_app.py) |
| Another folder for games | `user.downloadinplacedir` in `AppData\Local\Electronic Arts\EA Desktop\user_*.ini` | [Mod Organizer](https://github.com/ModOrganizer2/modorganizer-basic_games/blob/master/eadesktop_utils.py) |
| Games elsewhere | `InstallLocation` of each program under `Uninstall` in the registry. The EA app keeps games in folders that were chosen before | The real EA app, 22 December 2026 |

The EA app also has a list of all games in `C:\ProgramData\EA Desktop`, but encrypts it. We don't read that one. Our list therefore can't tell a game that is downloading from one that's ready.

Known failures:

| What happens | Cause and fix |
|---|---|
| Empty window, or none | See above |
| One `EACefSubProcess.exe` crashes about 20 seconds after each start | Not known. The EA app starts another one and goes on |
| The window flashes white, most of all its title bar | Reported with other builds of Wine since 11.16: painting a part of a window with GDI hides its picture until the next frame ([Wine bug 60282](https://bugs.winehq.org/show_bug.cgi?id=60282)). Our engine doesn't do that to Direct3D 10 and 11, whether the app or its browser's own process draws. `engine/window-test/flash-test.sh` checks that. A picture that OpenGL draws into the painted window itself still flashes |
| Black sign-in window with Wine Staging | A Staging patch we don't have ([Wine bug 59918](https://bugs.winehq.org/show_bug.cgi?id=59918)) |
| A game doesn't start | With more than about 32,000 characters of environment variables ([Wine bug 56941](https://bugs.winehq.org/show_bug.cgi?id=56941)). We pass on very few |
| Broken after an update of the EA app | CrossOver 25.0.1 and 26.1 and Proton 11.0 had to fix this. Look for their changes ([CrossOver](https://www.codeweavers.com/crossover/changelog), [Proton](https://github.com/ValveSoftware/Proton/releases)) |

## GOG Galaxy

| | | Source |
|---|---|---|
| Official page | <https://www.gog.com/galaxy> | |
| Installer | `GOG_Galaxy_2.0.exe`, which downloads the rest. The complete one is called `setup_galaxy_VERSION.exe` | [Soju](https://github.com/BCD1210/soju/blob/main/scripts/create-gog-bottle.sh), [Bottles](https://github.com/bottlesdevs/programs/blob/main/Games/gog.yml) |
| Folder | `C:\Program Files\GOG Galaxy`, before version 2.1 `C:\Program Files (x86)\GOG Galaxy` | [Bottles](https://github.com/bottlesdevs/programs/blob/main/Games/gog.yml) |
| Browser | Qt WebEngine, which is Chromium in `QtWebEngineProcess.exe`. Galaxy ignores switches on its own command line and overwrites the variable `QTWEBENGINE_CHROMIUM_FLAGS` | [Soju](https://github.com/BCD1210/soju/blob/main/scripts/create-gog-bottle.sh) |
| Start a game | `GalaxyClient.exe /command=runGame /gameId=ID "/path=FOLDER"` | [Playnite](https://github.com/JosefNemec/PlayniteExtensions/blob/master/source/Libraries/GogLibrary/GogLibrary.cs) |
| Quit | `GalaxyClient.exe /command=shutdown` | [Playnite](https://github.com/JosefNemec/PlayniteExtensions/blob/master/source/Libraries/GogLibrary/GogClient.cs) |
| List of games | The registry, `HKLM\Software\GOG.com\Games\ID` in the 32-bit part, with `gameName` and `path`. An extra has `dependsOn` with the ID of its game | [GameFinder](https://github.com/erri120/GameFinder/blob/master/src/GameFinder.StoreHandlers.GOG/GOGHandler.cs) |
| A game that is downloading | Not known. We assume that it isn't in the registry yet | |
| A game that was removed | Its key or its folder is gone. We hide it in both cases | [Playnite](https://github.com/JosefNemec/PlayniteExtensions/blob/master/source/Libraries/GogLibrary/GogLibrary.cs) |

Known failures:

| What happens | Cause and fix |
|---|---|
| Black window | Switches can't reach its browser, so it needs an engine whose `engine.json` lists `cross-process-windows`. Nobody has tried that with Galaxy. Soju changed Wine to add `--disable-gpu` to `QTWEBENGINE_CHROMIUM_FLAGS` whenever a program sets it. If the window stays black with our engine, do the same |
| It ends right after it was installed, with a configuration error | The installer starts it wrongly, and it leaves lock files behind. Delete what's in `C:\ProgramData\GOG.com\Galaxy\lock-files` and open it again ([Soju](https://github.com/BCD1210/soju/blob/main/scripts/create-gog-bottle.sh)) |
| Its own update fails | Reported for Wine 11.0-rc4 and still open ([Wine bug 59240](https://bugs.winehq.org/show_bug.cgi?id=59240)). Lutris and Bottles start it with `/runWithoutUpdating /deelevated`. We don't, because GOG's servers may refuse an old version. Try them in `arguments` |
| Wrong picture when its window fills the screen | [Wine bug 59295](https://bugs.winehq.org/show_bug.cgi?id=59295), open |
| It doesn't load after an update | CrossOver 26.3.0 had to fix this ([changelog](https://www.codeweavers.com/crossover/changelog)) |

GOG's games also come as installers without Galaxy. They need no launcher and run in the sandbox, so they are the better choice for anyone who doesn't need Galaxy itself.

## Epic Games Launcher

| | | Source |
|---|---|---|
| Official page | <https://store.epicgames.com/download> | |
| Installer | `EpicInstaller-VERSION.msi`, or `EpicGamesLauncherInstaller.msi` from Epic's other address | [winget](https://github.com/microsoft/winget-pkgs/tree/master/manifests/e/EpicGames/EpicGamesLauncher), [Lutris](https://lutris.net/games/epic-games-store/) |
| Folder | `C:\Program Files\Epic Games\Launcher\Portal\Binaries\Win64`. Older ones are in `Program Files (x86)`, also in `Win32` | [Soju](https://github.com/BCD1210/soju/blob/main/scripts/create-epic-bottle.sh), [Playnite](https://github.com/JosefNemec/PlayniteExtensions/blob/master/source/Libraries/EpicLibrary/EpicLauncher.cs) |
| Browser | `EpicWebHelper.exe`. On CodeWeavers' Wine 11 its pages show without any switches | [Soju](https://github.com/BCD1210/soju/blob/main/scripts/create-epic-bottle.sh) |
| Every start | `-SkipBuildPatchPrereq`, so that it doesn't install what games need in a way that fails in Wine. Lutris and Bottles add `-opengl`, which is no use on a Mac | [Lutris](https://lutris.net/games/epic-games-store/), [Alloy](https://github.com/FlakeIdea/alloy/blob/main/docs/COMPATIBILITY.md) |
| Start a game | `EpicGamesLauncher.exe "com.epicgames.launcher://apps/NAMESPACE%3AITEM%3AAPP?action=launch&silent=true"` | [Playnite](https://github.com/JosefNemec/PlayniteExtensions/blob/master/source/Libraries/EpicLibrary/EpicLauncher.cs) |
| Quit | No option is known: Playnite force quits it. Its own menu works | [Playnite](https://github.com/JosefNemec/PlayniteExtensions/blob/master/source/Libraries/EpicLibrary/EpicClient.cs) |
| List of games | One JSON file per game, `C:\ProgramData\Epic\EpicGamesLauncher\Data\Manifests\*.item` | [legendary](https://github.com/derrod/legendary/blob/master/legendary/lfs/egl.py) |
| A game that is downloading | `bIsIncompleteInstall` in its file. When the file appears isn't known. Epic doesn't write down how far it is | [legendary](https://github.com/derrod/legendary/blob/master/legendary/models/egl.py) |
| A game that was removed | Its file or its folder is gone. Files can also be empty or out of date | [Playnite](https://github.com/JosefNemec/PlayniteExtensions/blob/master/source/Libraries/EpicLibrary/EpicLibrary.cs) |

Known failures:

| What happens | Cause and fix |
|---|---|
| Sign-in fails, or no window at all. Its log has "Failed to create persistent DPoP key (Status: 0x80090029)" | It signs in with a named key, and Wine doesn't keep those. **Our engine does, from 22 December 2026** (`tests/ncrypt-test.sh` checks it); one built before answers 0x80090029. Nobody has tried it with the launcher. [Alloy](https://github.com/FlakeIdea/alloy/blob/main/patches/wine/0022-ncrypt-persisted-ecdsa-keys.patch) and Soju have changes of their own for it |
| It offers a new launcher, and afterwards nothing opens | Since October 2026 Epic has a new launcher, which draws with Microsoft Edge WebView2 and stays white on a Mac. It also takes over Epic's links. **Say no when it's offered.** It's in `AppData\Local\Epic Games\Launcher`, and `EpicGamesLauncherSetup.exe --silent --uninstall` there removes it and keeps the games ([Alloy](https://github.com/FlakeIdea/alloy/blob/main/Sources/AlloyCore/Library/EpicLauncherPreview.swift)). An engine with `cross-process-windows` may show it, which nobody has tried |
| Its own update fails: "Certificate CN does not match" | Reported for Wine 11.13 and still open ([Wine bug 60077](https://bugs.winehq.org/show_bug.cgi?id=60077)). Installing the newest version again may help |
| Downloads don't work after an update | CrossOver 26.3.0 had to fix this ([changelog](https://www.codeweavers.com/crossover/changelog)) |
| Installing what a game needs fails | [Wine bug 48406](https://bugs.winehq.org/show_bug.cgi?id=48406), open |

## Ubisoft Connect

| | | Source |
|---|---|---|
| Official page | <https://www.ubisoft.com/en-us/ubisoft-connect/download> | |
| Installer | `UbisoftConnectInstaller.exe` | [Bottles](https://github.com/bottlesdevs/programs/blob/main/Games/ubisoftconnect.yml) |
| Folder | `C:\Program Files (x86)\Ubisoft\Ubisoft Game Launcher` | [Bottles](https://github.com/bottlesdevs/programs/blob/main/Games/ubisoftconnect.yml) |
| Programs | `UbisoftConnect.exe` starts `upc.exe`, which holds the browser. Its helpers are called `UplayWebCore.exe` | [Alloy](https://github.com/FlakeIdea/alloy/blob/main/patches/wine/0028-kernelbase-ubisoft-connect-browser-in-process-gpu.patch) |
| Start a game | `UbisoftConnect.exe uplay://launch/ID/0` | [Heroic](https://github.com/Heroic-Games-Launcher/HeroicGamesLauncher/blob/main/src/backend/storeManagers/sideload/scan.ts), [Lutris](https://github.com/lutris/lutris/blob/master/lutris/services/ubisoft.py) |
| Quit | No option is known. Its own menu works, or force quit | [Playnite](https://github.com/JosefNemec/PlayniteExtensions/blob/master/source/Libraries/UplayLibrary/UplayClient.cs) |
| List of games | The registry, `HKLM\Software\Ubisoft\Launcher\Installs\ID` in the 32-bit part, with `InstallDir` and no name. We show the name of the folder, as Playnite and Heroic do | [Playnite](https://github.com/JosefNemec/PlayniteExtensions/blob/master/source/Libraries/UplayLibrary/UplayLibrary.cs) |
| A game that is downloading | `uplay_install.state` in its folder starts with the byte 0x0A once the game is installed | [Lutris](https://github.com/lutris/lutris/blob/master/lutris/util/ubisoft/helpers.py) |
| A game that was removed | Its key or its folder is gone | [Playnite](https://github.com/JosefNemec/PlayniteExtensions/blob/master/source/Libraries/UplayLibrary/UplayLibrary.cs) |

Known failures:

| What happens | Cause and fix |
|---|---|
| Empty window | See above. Heroic says that only CrossOver shows it on a Mac ([presets](https://github.com/Heroic-Games-Launcher/HeroicGamesLauncher/blob/main/src/common/sideload_presets.ts)) |
| It freezes after signing in | Wine 11.0-rc2, fixed in 11.0 ([Wine bug 59153](https://bugs.winehq.org/show_bug.cgi?id=59153)) |
| White window until it's moved | Fixed in Wine 12.0-rc3 for Linux ([Wine bug 60557](https://bugs.winehq.org/show_bug.cgi?id=60557)). Not known for Macs |
| Trouble with its overlay in games | Lutris and Bottles turn the overlay off, in Ubisoft Connect's own settings |

## Battle.net

| | | Source |
|---|---|---|
| Official page | <https://download.battle.net/en-us/desktop> | |
| Installer | `Battle.net-Setup.exe` | [Lutris](https://lutris.net/games/battlenet/) |
| Folder | `C:\Program Files (x86)\Battle.net` | [Bottles](https://github.com/bottlesdevs/programs/blob/main/Games/battlenet.yml) |
| Programs | `Battle.net.exe` holds the browser, and its helpers have the same name. `Agent.exe` in `C:\ProgramData\Battle.net\Agent` downloads the games | [Unifideck](https://github.com/mubaraknumann/unifideck/blob/staging/docs/feasibility/battlenet.md) |
| Start a game | `Battle.net.exe "--exec=launch CODE"`. It needs a code such as `WTCG`, while the list has `hs_beta`. The recipe's `ids` has the codes. With a wrong one, Battle.net does nothing and says nothing | [Playnite](https://github.com/JosefNemec/PlayniteExtensions/blob/master/source/Libraries/BattleNetLibrary/BattleNetGames.cs), [Unifideck](https://github.com/mubaraknumann/unifideck/blob/staging/docs/feasibility/battlenet.md) |
| Quit | `Battle.net.exe --exec=shutdown` | [Playnite](https://github.com/JosefNemec/PlayniteExtensions/blob/master/source/Libraries/BattleNetLibrary/BattleNetClient.cs) |
| List of games | Windows' list of installed programs in the registry. A game's `UninstallString` has `--uid=ID` | [Playnite](https://github.com/JosefNemec/PlayniteExtensions/blob/master/source/Libraries/BattleNetLibrary/BattleNetLibrary.cs), [Heroic](https://github.com/Heroic-Games-Launcher/HeroicGamesLauncher/blob/main/src/backend/storeManagers/sideload/scan.ts) |
| A game that is downloading | `C:\ProgramData\Battle.net\Agent\product.db`, a protobuf file, says whether a game is complete, but not how far it is. We don't read it, so a game that is downloading may look ready | [Unifideck](https://github.com/mubaraknumann/unifideck/blob/staging/docs/feasibility/battlenet.md) |
| A game that was removed | Its key or its folder is gone | [Playnite](https://github.com/JosefNemec/PlayniteExtensions/blob/master/source/Libraries/BattleNetLibrary/BattleNetLibrary.cs) |

Known failures:

| What happens | Cause and fix |
|---|---|
| Empty window | See above. For a Mac, [Heroic](https://github.com/Heroic-Games-Launcher/HeroicGamesLauncher/blob/main/src/common/sideload_presets.ts) uses `--disable-gpu-compositing --in-process-gpu --use-gl=swiftshader`. Try that next |
| Empty sign-in window | Bottles says that it's drawn by Microsoft Edge WebView2, which has to be installed too, and Lutris and Bottles turn off `locationapi.dll`. Our recipe does the latter |
| The first Play only opens Battle.net | Playnite waits until Battle.net is ready before it asks for the game. We pass the game on at once. If nothing starts, press Play again |
| Setup stops at 45% | Its agent looks for a proxy on the network and gives up after a minute ([Soju issue 256](https://github.com/BCD1210/soju/issues/256)) |
| It ends at once with an error in `libcef` | Reported for Wine 11.8 and 11.10, open ([Wine bug 59839](https://bugs.winehq.org/show_bug.cgi?id=59839)) |
| Broken after an update of Battle.net | CrossOver 23.7.1, 24.0.4, 24.0.6, 24.0.7 and 26.1.0 had to fix this or its installer ([changelog](https://www.codeweavers.com/crossover/changelog)) |
| "You need to restart the application" | It updates itself in the first minutes. Say yes, and open it again if it doesn't come back |

## A launcher that we don't know

Rockstar's launcher, itch, Amazon Games and others have no recipe. They can be installed like a game whose installer needs the internet:

1. In the app, add a game with the launcher's installer and set what it can reach to **Sandbox with internet**. Its programs can't reach your files there. If something doesn't work, try **No sandbox**. Choose a folder for games if they should go on another disk. It becomes drive D:. An assistant can do the same with `install_game`: `internet` for the sandbox with internet or `sandbox` off, and `folder`.
2. Click through the installer. If the launcher opens, quit it from its own menu. Then choose the launcher's program as the "game".
3. Press **Play**, sign in, and install and start games in the launcher's own window.

Nothing had to be added for this, and we haven't tried it with a real launcher. It differs from a launcher with a recipe in four ways:

- **Its games aren't listed.** Only the launcher is in the library. Start games in its window.
- **Its browser gets no switches.** Use an engine that lists `cross-process-windows`, which needs none. If the window stays black, put `--in-process-gpu` in the launcher's **Arguments**. Some launchers pass that on to their browser, and others don't.
- **Its games use the launcher's graphics method.** Automatic is DXMT for most launchers, which suits their games. If the launcher's page shows another one, choose DXMT.
- **Quitting it is a force quit.** Use the launcher's own menu, so that it can finish what it's writing.

If one is worth more than that, write a recipe: see [Game launchers](../core/README.md#game-launchers). The formats `registry` and `epic` may already fit.

## What others changed in Wine for launchers

We fixed two problems that others found with Steam, because a small program of our own shows them. `tests/connections-test.sh` checks both:

- **Steam's window can't connect, with `0x3008` or `0x3016`** ([Wine bug 60704](https://bugs.winehq.org/show_bug.cgi?id=60704)). With some network filters, such as LuLu, macOS says that a new connection's local port is 0 until it's connected. Wine kept that 0, and Steam then refused the connection. Now Wine asks again once it's connected.
- **Steam stops responding after many games** ([Wine bug 55705](https://bugs.winehq.org/show_bug.cgi?id=55705)). Wine could wait for at most 63 of a program's named pipes. From the 64th on, everything that uses COM hung. Now there's no such limit.

We haven't ported these, because we can't test them without the launchers. If something fails, look here first.

| Change | For | Where |
|---|---|---|
| Add switches to `QTWEBENGINE_CHROMIUM_FLAGS` | GOG Galaxy's black window | [Soju](https://github.com/BCD1210/soju/blob/main/patches/chromium-flags-append.patch) |
| Pass on a packet's TOS and TTL | Valve's network code in games | [Alloy 0020](https://github.com/FlakeIdea/alloy/tree/main/patches/wine) |
| Use less memory for Chromium | Every Chromium browser: Wine uses hundreds of MB more for each process | [Wine bug 58805](https://bugs.winehq.org/show_bug.cgi?id=58805) |

CodeWeavers' [changelog](https://www.codeweavers.com/crossover/changelog) names these launcher fixes since version 23, without saying what changed: the EA app (23.0.0, 25.0.1), Steam's black window (23.0.1), Rockstar (24.0.5), GOG Galaxy and Epic (25.0.0, 26.3.0), Ubisoft Connect (24.0.4, 25.1.0), Battle.net (23.7.1, 24.0.4, 24.0.6, 24.0.7, 26.1.0), and Steam's downloads and connections (25.1.0). The code is in the source archive of each release.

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

It can't show that a real launcher works. Its pages are one colour drawn with Direct3D 11, and it doesn't sign in anywhere.

`tests/chromium-test.sh ENGINE` runs real Chromium, as under [What real Chromium did](#what-real-chromium-did).

## Setting one up

You need the app and our own engine, which it installs with one click or `bma engine install`. In the commands, `bma` is `/Applications/BrokeMyArm.app/Contents/MacOS/bma`. For a launcher that nobody has tried, best go in this order: Ubisoft Connect, Battle.net, GOG Galaxy, Epic.

### Steam

1. In the app, **File > Install a Launcher**, choose Steam, **Open Page** and download `SteamSetup.exe`.
2. **Choose…** the file, leave the games in a folder on this Mac (`~/Games/Steam`, drive D:) and press **Install in the Sandbox**. If it warns that the engine can't show a launcher's pages, stop and get a newer engine.
3. Click through the installer. Steam then updates itself for a few minutes and shows its sign-in window. Sign in.
4. In Steam, **Settings > Storage**, add drive D: and make it the default. Install a game without anti-cheat.
5. The game appears on the Steam page and in All Games. Press **Play**.

When something fails, the Steam page has **Show Logs**, the engine and **Advanced** (log detail). **Stop Everything** is in the ⋯ menu at the top right, and in the question that **Quit…** asks. `bma launcher games Steam` says what the app sees.

| Problem | Look at | Try |
|---|---|---|
| Black window | The Steam page, "Its window stays black or empty". If it asks for a newer engine, change to one whose `engine.json` lists `cross-process-windows` | First: **Try the Second Way** there. Steam quits and opens again by itself. **Go Back to the First Way** undoes it |
| Black window both ways | `pgrep -fl steamwebhelper` has to show `--no-sandbox` both ways, and `--in-process-gpu` only with the first. The log may say "cross-process" | Sign-in may still work behind it. Then change `browserArguments` in `recipes/steam/launcher.json` by adding `--single-process`, and add `"arguments": ["-no-cef-sandbox", "-cef-single-process", "-noverifyfiles"]`. Run `app/build.sh`, **Stop Everything**, open Steam again |
| Still black | Same | Add `--disable-d3d11 --enable-unsafe-swiftshader --use-gl=angle --use-angle=swiftshader` to the switches. If nothing works, see [the two ways out](#the-biggest-obstacle-the-window-stays-black) |
| Window can't connect, or 0x3008 | Is the Mac online? | Quit Tailscale, then **Stop Everything** and open Steam again |
| Sign-in fails or waits forever | Log lines with `bcrypt`, `ncrypt`, `secur32` or `winhttp` | Try the QR code, then the password |
| Download stalls | `bma launcher games Steam` (percent, paused), free space on the page's Drives | Pause and resume in Steam; quit Tailscale; **Stop Everything** and open again |
| No window after a crash | | Delete `SingletonLock` in Steam's `htmlcache` folder in the bottle |
| A game ends right after it starts, or stays black | Does it also end when Steam's overlay is off? | Steam draws its overlay into the game, which [has crashed games in Wine](https://bugs.winehq.org/show_bug.cgi?id=46305). Turn it off for the game: right-click it, **Properties > General**. If that isn't enough, add the DLLs `gameoverlayrenderer` and `gameoverlayrenderer64` with **Neither** under **Advanced** on Steam's page |

### EA app

1. **File > Install a Launcher**, choose EA app, **Open Page**, download `EAappInstaller.exe`.
2. **Choose…** the file, keep the games folder (`~/Games/EA app`) and press **Install in the Sandbox**.
3. Click through. It downloads about 2.5 GB, then shows its sign-in window. Sign in.
4. In its settings, set the download location to a folder on drive D:.
5. Its games appear on the EA app page. Press **Play**. To quit the EA app, use its own menu, or **Stop Everything**: there is no known way to ask it.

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

### A game that is already on the Mac

The EA app has no button for this, but it knows a game once the game's own setup has run. Every EA game brings that along. With the game in `/Volumes/Games/Road Racer`:

```sh
bma stop "EA app"
bma folder add "EA app" /Volumes/Games --letter E
bma run "EA app" 'E:\Road Racer\__Installer\Touchup.exe' -- install -locale en_US -installPath 'E:\Road Racer' -autologging
bma launcher open "EA app"
```

`__Installer/installerdata.xml` names the program and its arguments under `touchup`. The setup also installs what the game needs, such as DirectX and Visual C++, and writes a log into the game's folder.

In Steam, add the folder as a drive in the same way, then add that drive under **Settings > Storage**. Steam finds the games in `SteamLibrary` there. Nobody has tried that yet.

## Without the internet

The EA app starts games offline too. That's useful for tests, which then can't change anything of the account's: no cloud saves, no friends, no online games. Tried on 28 December 2026 with a duplicate of its bottle (`bma bottle duplicate`), which stays signed in:

1. Give the bottle the **sandbox with local connections** (`bma bottle sandbox NAME local`). The strict sandbox isn't enough: the EA app, its service and the game talk to each other over TCP on this Mac, at port 3216 and at others that they choose each time. Hot Pursuit also takes a UDP port when it starts. If it doesn't get one, it crashes as soon as you go on from "Cannot connect to the EA servers".
2. The engine has to list `offline-answer` in its `engine.json`. The newest one in Settings > Engines does. Others tell programs that there is internet, and the EA app then stops with `EC:10005` instead of showing its offline page.
3. Open the EA app and press **Play** there. The page with the game is the first thing it shows. Links such as `origin2://game/launch`, which our own **Play** button uses, do nothing on that page.

What to know before you count on it:

- **A game needs a licence that is only a few days old.** Five days after its last start with the internet, Hot Pursuit was refused with `EC:204`, "The game license has expired". One start with the internet brings a new one. That's how EA wants it, so don't look for a way around it.
- **EA wants a sign-in with the internet at least every 30 days** ([EA Help](https://help.ea.com/en/articles/platforms/play-games-offline-ea-app/)).
- **Each start with the internet syncs the saved games in the cloud,** and there is no switch for that in the offline page. So a duplicate that plays online writes to the same saved games as the original.
- **Only one EA app can run at a time,** also in different bottles, because each waits at port 3216.
- **Games with Denuvo count computers,** and a new version of Wine can count as another one. People report five in 24 hours. Don't try one game on many engines on the same day.
- **The EA app crashes now and then** a few seconds after an offline game has started. The game goes on. The cause is in Wine: the app's built-in browser suspends its own threads to see what they are busy with, and Wine could show it a stack that isn't theirs. The newest engine in Settings > Engines doesn't have that fault (its `engine.json` lists `suspended-registers`), but nobody has tried the EA app with it yet.

## In the sandbox

Everything that Steam, the EA app and their two games did above worked in the sandbox with internet.

- **To change it,** stop the launcher. On its page, under **Safety**, **Access** has the levels: with local connections, with internet, and none. If the games folder is also used by another bottle, both need the same setting.
- **What ran without the sandbox could already reach everything,** so turning it on later only protects you from then on. For a clean start, install the launcher again in the sandbox.
- **If something fails,** find out what macOS refused. Our own logs don't show it, but the Mac's log does. Run these right after it:

```sh
# Services of the Mac that the sandbox keeps closed:
log show --last 5m --predicate 'process == "launchd" AND eventMessage CONTAINS "denied lookup"'
# Files, ports and the rest:
log show --last 5m --predicate 'process == "kernel" AND eventMessage CONTAINS "Sandbox:" AND eventMessage CONTAINS "deny"'
```

Some refusals are normal, and Wine works without what it asked for. With both launchers, these are the most frequent: `com.apple.diagnosticd` (one for each line that macOS' own code writes to the Mac's log), `com.apple.lsd.modifydb`, `com.apple.iohideventsystem`, `com.apple.logd`, `com.apple.tccd` and `com.apple.PowerManagement.control`. If one is refused hundreds of times a second, something tries again without end, which keeps the processor busy: that is how we found the trouble with passwords above. The keychain (`com.apple.SecurityServer`) stays closed on purpose. Before anyone opens another service in `tools/sandbox/sandboxed-wine`, find out what else it gives away.
