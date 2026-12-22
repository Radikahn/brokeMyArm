# BrokeMyArm

An open source macOS app for running Windows games and programs on Apple silicon, built on Wine, DXMT and other open source tools.

**Status:** early. The [app](app/README.md) can run a game's installer or add a game that is already installed, and play it. You have to build it yourself; the app then installs the engine that runs Windows programs. The first game, Need for Speed: Most Wanted (2012), is playable, with an Xbox controller too. [Its recipe](recipes/nfs-most-wanted-2012/README.md) installs it.

- [App](app/README.md): build it and what it can do
- [Plan](docs/PLAN.md): how it works, decisions and stages
- [Feasibility results](docs/feasibility.md): what has been proven on real hardware
- [Working in this repo](AGENTS.md): rules and setup

You need an Apple silicon Mac with macOS 27, Rosetta 2 and Xcode. First steps:

```sh
app/build.sh                       # prints where the app is
open app/build/BrokeMyArm.app
```

Press **Install Engine** in the window (a 308 MB download), then **Add Game…** and choose the folder of an installed game.
