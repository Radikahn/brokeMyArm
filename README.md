# BrokeMyArm

An open source macOS app for running Windows games and programs on Apple silicon, built on Wine, DXMT and other open source tools.

**Status:** early. The [app](app/README.md) can add games that are already installed and play them, but it can't run installers yet, and you have to build it yourself. The first game, Need for Speed: Most Wanted (2012), is playable, with an Xbox controller too. [Its recipe](recipes/nfs-most-wanted-2012/README.md) installs it.

- [App](app/README.md): build it and what it can do
- [Plan](docs/PLAN.md): how it works, decisions and stages
- [Feasibility results](docs/feasibility.md): what has been proven on real hardware
- [Working in this repo](AGENTS.md): rules and setup

You need an Apple silicon Mac with macOS 27, Rosetta 2 and Xcode.
