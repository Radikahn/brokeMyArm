# App

`BrokeMyArm.app`: a library of Windows games. It's a SwiftUI app on top of [`core/`](../core/README.md), which does all the work. There is no Xcode project.

```sh
tools/fetch-prebuilt-engine.sh wine-8.16-3shain   # an engine, if you have none
app/build.sh                                      # prints where the app is
open app/build/BrokeMyArm.app
```

`build.sh` signs the app for this Mac only. It has the sandbox tool inside but no engine: it uses the ones in `~/Library/Caches/brokemyarm/engines`.

## What it does

- **Add a game** that is already installed: press + or ⌘O, or drop its folder or `.exe` on the window or the Dock icon. The app finds the program to play, copies the folder into a new bottle and leaves the original alone. On the same disk the copy is a clone, which takes no space.
- **Run an installer** (`.exe` or `.msi`), chosen or dropped in the same way. It runs in a new bottle, in its own windows. When it's done, the app offers the most likely of the programs that it installed.
- **Choose whether a new bottle uses the sandbox,** when you add a game or run an installer. It's on unless you turn it off. In the sandbox a program has no internet, so launchers such as Steam and installers that download something need it off. They can then also read, change and delete every file you can. If an installer leaves nothing behind in the sandbox, the app offers to run it again without.
- **Play and stop.** Stop force quits everything in the bottle. Quitting the app doesn't end a game, and the next start of the app shows what still runs.
- **Settings per game**: graphics method, window size, program, arguments, engine, sandbox, DLL overrides and environment variables. They apply from the next start.
- **In-game settings** that matter on a Mac, such as reverberation in Most Wanted, for games with a [recipe](../core/README.md#recipes).
- **Say what went wrong** and what to try. `RunReport` in `core/` works that out from the log.
- **Manage bottles** on the Bottles page (⌘1): each bottle's games, engine, sandbox, size on disk and whether it runs. Make an empty one, rename, duplicate or delete. A bottle whose settings can't be read shows there too, with the reason.

- **Assistants** such as Claude can use the app through `bma mcp`, which the app has inside. Settings > Assistants has what to tell each one, and asks before risky actions unless you turn that off. See [Tools for assistants](../core/README.md#tools-for-assistants).

## How it's put together

| Part | Contents |
|---|---|
| `Sources/BrokeMyArmUI/AppModel.swift` | What the main window shows. Every change goes through it |
| `Sources/BrokeMyArmUI/NewGameModel.swift` | The sheet for adding a game |
| `Sources/BrokeMyArmUI/*View.swift`, `GamePage.swift`, … | Views |
| `Sources/BrokeMyArm` | The app itself: windows, menus, quitting |
| `Sources/pictures` | Draws the windows into files |
| `bundle/` | `Info.plist`, and the script that draws the icon |

The model reads the bottles from disk every second, so it also shows what `bma` changes. Put anything that isn't about the window in `core/`, so that `bma` has it too.

## Tests

```sh
swift test --package-path app                     # the models, with a stand-in for Wine
swift run --package-path app pictures FOLDER      # every page as a PNG file, light and dark
core/integration-test.sh "$engine"                # adding and playing with a real engine, through bma
tools/test-turn app/play-check.sh GAME_FOLDER     # a real game through the app's models, in a scratch library
```

The pictures show invented games in windows that never open, so drawing them disturbs nobody. macOS draws some controls in them as if the window weren't active.
