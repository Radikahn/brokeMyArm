# BrokeMyArm

An open source macOS app for running Windows games and programs on Apple silicon, built on Wine, DXMT and other open source tools.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/library-dark.png">
  <img alt="The library, with four games, and two more that a launcher installed" src="docs/images/library.png">
</picture>

**Status:** early. Need for Speed: Most Wanted (2012) plays at 60 frames a second in 1920 × 1080, with sound, saved games and an Xbox controller, and [its recipe](recipes/nfs-most-wanted-2012/README.md) has the settings it needs. [Steam and the EA app work](docs/launchers.md#what-works), and each has played a game. Nobody has tried the other four launchers yet.

## What it does

- **Games.** Add one that is already installed, or run its installer. Each gets a separate Windows, called a bottle. Its programs can't use the internet or reach your files unless you allow it.
- **Launchers.** Install Steam, the EA app, GOG Galaxy, the Epic Games Launcher, Ubisoft Connect or Battle.net, and keep their games in any folder or on any disk. Their games show in the library and start from there.
- **Windows.** A game's window can have any size or fill the screen, and comes back where you left it.
- **Speed.** Measure how well a game ran and read what held it back, or limit its frame rate. Launchers step back while you play.
- **Snapshots.** Keep how a game, its saves and its settings are now, and go back to that after a mod.
- **Logs.** See what runs and what it says, live or later, and filter, search and save it.
- **Storage.** See what takes space, and move a game to another folder or disk.
- **Updates.** Choose **Check for Updates…** in the BrokeMyArm menu. It shows what's new, and installs it when you say so.
- **Assistants.** Claude and others can do all of this through the [MCP server](core/README.md#tools-for-assistants), and debug a game that doesn't start. The app asks you before anything risky.

## First steps

You need an Apple silicon Mac with macOS 27. On macOS 15 and 26 you can install and update BrokeMyArm and run small Windows programs, but nobody has tried a game there yet. Paste this line into Terminal and press return:

```sh
curl -fsSL https://github.com/Radikahn/brokeMyArm/releases/latest/download/install.sh | bash
```

It puts BrokeMyArm into Applications and opens it, and offers Rosetta if the Mac doesn't have it yet. [`install.sh`](app/install.sh) is short, so you can read first what it does. If macOS warns you about pasting something into Terminal, choose **Paste Anyway**. From then on, BrokeMyArm offers new versions by itself.

Without Terminal, download `BrokeMyArm.zip` from the [newest release](https://github.com/Radikahn/brokeMyArm/releases/latest), open it and move the app to Applications. macOS blocks it the first time, because we have no developer certificate from Apple. To allow it, go to System Settings > Privacy & Security and choose **Open Anyway**.

Press **Install Engine** in the window (a 212 MB download), then **Add Game…** and choose the folder of an installed game. **Help > BrokeMyArm Help** (⌘?) has short answers for everything after that: launchers, windows, mods, logs and more.

That engine is our own build of [Wine and DXMT](engine/README.md). It runs launchers, and games that use DirectX up to 11, in windows of any size.

## More

- [App](app/README.md): everything it can do
- [Launchers](docs/launchers.md): what works, how to set one up, and what to do when it fails
- [Command line and assistants](core/README.md): `bma` and the MCP server
- [Engine](engine/README.md): Wine and DXMT from source, and what we changed
- [Plan](docs/PLAN.md): how it works, decisions and stages
- [Feasibility results](docs/feasibility.md): what has been proven on real hardware
- [Speed](docs/performance.md): how fast games run, before and after each change
- [What slows Most Wanted down](docs/most-wanted-speed.md): which threads a frame waits for, and what was fixed
- [A Wine without Rosetta](docs/arm64-engine.md): a trial of Mach9, and what an ARM64 engine of our own would take
- [Working in this repo](AGENTS.md): rules and setup

## Licence

BrokeMyArm is free software: its own code is under the [GNU General Public License, version 3](LICENSE). You may use it, change it and pass it on. Whoever passes on a changed version has to share its source under the same licence. It comes without any warranty.

`third_party/` has the source of [Wine](third_party/wine/LICENSE) and [DXMT](third_party/dxmt/LICENSE), with our changes in commits of their own. Both are under the GNU Lesser General Public License, version 2.1 or later, and so are our changes to them.

BrokeMyArm isn't connected with CodeWeavers, Microsoft, Apple or the makers of any game. It has no games in it and needs your own copies.
