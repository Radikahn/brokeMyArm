# App

`BrokeMyArm.app`: a library of Windows games. It's a SwiftUI app on top of [`core/`](../core/README.md), which does all the work. There is no Xcode project.

To only use it, [install a finished one](../README.md#first-steps). To build it, you need Xcode:

```sh
app/build.sh                                      # prints where the app is
open app/build/BrokeMyArm.app
```

`build.sh` signs the app for this Mac only. The app has the sandbox tool and `bma-log`, which writes the logs, inside and the script that installs engines, but no engine: it uses the ones in `~/Library/Caches/brokemyarm/engines`.

## What it does

- **Get an engine.** Without one, that is all the library asks for: a click installs [our own](../engine/README.md) (a 212 MB download, 1 GB on the disk), with progress and a way to stop. Settings > Engines lists the installed ones with what they are good for, their size and the bottles that use them, removes one that no bottle uses, and installs others.
- **Add a game** that is already installed: press + or ⌘O, or drop its folder or `.exe` on the window or the Dock icon. The app finds the program to play, copies the folder into a new bottle and leaves the original alone. On the same disk the copy is a clone, which takes no space.
- **Run an installer** (`.exe` or `.msi`), chosen or dropped in the same way. It runs in a new bottle, in its own windows. When it's done, the app offers the most likely of the programs that it installed.
- **Choose what a new bottle can reach,** when you add a game or run an installer: the sandbox (the default, no internet), the sandbox with internet, or no sandbox. Without it, programs can also read, change and delete every file you can. If an installer leaves nothing behind, the app offers to run it again with more access.
- **Play and quit.** Quit asks first, and force quits everything in the game's bottle. Quitting the app doesn't end a game, and the next start of the app shows what still runs.
- **Find a game** with the search field above the library (⌘F from any page), and sort by name or by when you last played. The order is remembered. ⌘R plays the game that shows, or opens the launcher.
- **Settings per game**, those that people change most first: window size and full screen, graphics method, frame rate and a limit for it, in-game settings, name, files and access. A click on the graphics method shows every method, with the reason why one fits or can't be used. Advanced has the program, arguments, engine, DLL overrides, environment variables, log detail and drives, and its row says what is set there. They apply from the next start. While a game with a window size runs, drag its window to any size or press the green button for full screen; this needs our own [engine](../engine/README.md#game-windows-of-any-size).
- **In-game settings** that matter on a Mac, such as reverberation in Most Wanted, for games with a [recipe](../core/README.md#recipes).
- **Say what went wrong** and what to try. `RunReport` in `core/` works that out from the log.
- **Logs** (⇧⌘L, or Show Logs on a game): what runs now, which can be quit one program at a time, and earlier runs of all bottles. Lines can be filtered, searched, copied and saved. The window adds new lines as they come, keeps a few thousand at most, and reads nothing while it can't be seen. Log detail is in a game's Advanced settings. While it follows a log that grows by 20,000 lines a second, the app takes about 0.06 of a processor core, half of it on the main thread. It then updates the text once a second, otherwise at most twice.
- **Manage bottles** on the Bottles page (⌘1): one row for each, with what's in it, its size on disk and whether it runs. A click shows its games, engine and sandbox, and buttons to rename, duplicate or delete it. New Bottle makes an empty one. A bottle whose settings can't be read shows there too, with the reason.
- **Move a game** to another folder or disk, or back into its bottle (Move… on its page or in its menu). The sheet says first what moves, how much space it takes and whether the old folder goes. While it moves, the game's page shows how far it is and can stop it, and nothing in that bottle starts. A launcher moves its own games, and the app says where.
- **Snapshots** (⋯ menu of a game): keep how its bottle is now, with saved games, settings and the games inside it, and go back after a mod. How it was before going back is kept too.
- **See how a game ran.** **Measure Speed** on a game's page records the next time you play it. Afterwards the page says it in one line, such as frames a second and freezes, and behind that what held it back and what to try. A launcher's game has the same as a small gauge next to it; quit the launcher before you press Play. Only for games that DXMT draws.
- **See what takes space** on the Storage page (⌘2): games, bottles, launchers, engines and logs on each disk, the largest first, each with what can be done about it. It measures only when the page is open.
- **Help** (⌘?): short topics that can be searched, with a button to the right place. The texts are in [`Help.swift`](../core/Sources/BrokeMyArmCore/Help.swift), and assistants read them with `get_help`. When you change what a topic describes, change it too; a test looks for the names in bold in the app's source.

- **Update itself.** The app looks for a new version when it starts and every few hours, and says so in one line under the library. **Check for Updates…** in the BrokeMyArm menu looks at once. A small window says what the new version brings, and nothing is installed until you press **Update**. It waits while a game or launcher runs. Afterwards it says once how it went. See [Updates](../core/README.md#updates).

- **Assistants** such as Claude can use the app through `bma mcp`, which the app has inside. Settings > Assistants has what to tell each one, and asks before risky actions unless you turn that off. See [Tools for assistants](../core/README.md#tools-for-assistants).

- **Install a game launcher** such as Steam (File, Install a Launcher). It opens the official page for you to download the installer, asks where games should go, and what it can reach. The sandbox with internet is the default. The launcher gets a page with its games, and its games are in the library too. Quitting a game leaves the launcher and its downloads running. Icons come from the programs themselves; for a launcher's game, the app guesses the program from the files in its folder. If the launcher's window stays black, its page offers a second way to draw it.

## How it's put together

| Part | Contents |
|---|---|
| `Sources/BrokeMyArmUI/AppModel.swift` | What the main window shows. Every change goes through it |
| `Sources/BrokeMyArmUI/NewGameModel.swift` | The sheet for adding a game |
| `Sources/BrokeMyArmUI/GameViews.swift` | What games and launchers share: tiles, the top of a page, Play and Quit |
| `Sources/BrokeMyArmUI/Commands.swift` | The menu bar |
| `Sources/BrokeMyArmUI/AppModel+Updates.swift`, `UpdateViews.swift` | Looking for new versions, the line in the library and the window about an update |
| `Sources/BrokeMyArmUI/*View.swift`, `GamePage.swift`, … | Views |
| `Sources/BrokeMyArmUI/Scenes.swift` | The app's windows, and what happens when it starts and quits |
| `Sources/BrokeMyArm` | Starts all that with the person's own library |
| `Sources/AppSamples` | Invented games, for the next two |
| `Sources/pictures` | Draws the windows into files |
| `Sources/click-through` | Uses the app without a person |
| `bundle/` | `Info.plist`, and the script that draws the icon |

The model reads the bottles from disk every second, so it also shows what `bma` changes. Put anything that isn't about the window in `core/`, so that `bma` has it too.

## Tests

```sh
swift test --package-path app                     # the models, with a stand-in for Wine
swift run --package-path app click-through        # uses every page as a person would, in about a minute
swift run --package-path app pictures FOLDER      # every page as a PNG file, light and dark
core/integration-test.sh "$engine"                # adding and playing with a real engine, through bma
tools/test-turn app/play-check.sh GAME_FOLDER     # a real game through the app's models, in a scratch library
tools/test-turn app/update-test.sh                # installs a real app and updates it a few times
```

The pictures show invented games in windows that never open, so drawing them disturbs nobody. macOS draws some controls in them as if the window weren't active.

### Trying an update for real

`app/update-test.sh` builds BrokeMyArm from what is committed, installs it in a scratch folder with `app/install.sh`, and updates it there with `bma update`. The place where it gets new versions, the library, the cache and the signing key are scratch too, so it never touches the installed app or your games. It needs no internet, but it opens the app's window. It checks:

- a first installation, and half a download, which is refused
- one version to the next, with a sheet open in the app, and on to a third
- that nothing is swapped while a pretend game runs, and that the update works once the game has quit
- a version that doesn't start: the old one comes back
- a lost signing key, and no internet

With the folder of a version that is packed already, such as `releases` from a run on GitHub, it builds nothing and takes about two minutes. `KEEP=1` leaves the scratch folder there to look at. Run the test when you change one of the scripts in `app/`, how the app starts, or anything about updates.

### Publishing

**What lands on `main` reaches everybody who uses BrokeMyArm.** After each change of the app there, GitHub runs its tests, builds it, puts the developer tools away, runs `app/update-test.sh`, and publishes it as a [release](https://github.com/Radikahn/brokeMyArm/releases). Every installed copy looks for a new version when it starts and every four hours. [`app.yml`](../.github/workflows/app.yml) has the steps, and [`publish.sh`](publish.sh) does the work.

- **To take a version back,** revert its change on `main`. That makes a newer version without it. Deleting a release only keeps others from getting it.
- **GitHub doesn't always have a Mac at once.** It gives up after 15 minutes, and tries again every three hours until the change is published.
- **If you don't want to wait for GitHub,** any Mac with Xcode and `gh` can: `app/publish.sh pack FOLDER`, try it with `app/update-test.sh FOLDER`, then `app/publish.sh send FOLDER`. It never publishes something older than what's there.
- **A copy of the repo on GitHub** gets its own releases, and apps built from it look there.
- The app isn't signed with a certificate from Apple. Each Mac signs it for itself: see [The signature](../core/README.md#the-signature).

### Clicking through the app

`click-through` starts the app's real windows and menus, with invented games and a stand-in for Wine, and uses them from the inside: buttons through the actions that VoiceOver uses, menus, shortcuts, sheets, alerts, typing and dropped files. It needs no permission and no turn with `tools/test-turn`. The windows are fully transparent, the app never becomes the active one, and file dialogs, Finder and the clipboard are replaced. Every step checks that this is still so.

Each check runs in a process of its own. If one fails, it says what it did last and prints everything VoiceOver sees. Run one alone with `click-through NAME`.

**When you add a page or a control, add it here too.** Put a file in `Sources/click-through/Checks` and its list into `Check.all` in `Check.swift`:

```swift
let folderChecks = [
    Check(name: "folders", prepare: { samples in samples.model.selection = .game(try await samples.addAll()[1]) }) { app in
        try app.checkLabels("the folders of a game")          // everything has a name for VoiceOver
        try app.press("Add Folder…")                          // any button, switch or link
        try app.answerPanel(folder, saying: "Choose a folder")
        try app.choose("E:", from: "Drive letter")            // a pop-up button or a menu
        try app.type("Big disk", into: "Name", thenReturn: true)
        try app.key("s")                                      // ⌘S
        try app.see("Big disk")                               // waits for a text
        try app.expect("one folder") { app.model.games.count == 4 }   // waits for anything else
    },
]
```

- A control goes by the name that VoiceOver reads, so give two equal buttons on a page different `accessibilityLabel`s.
- Steps run outside the main thread. Use `app.main { … }` to reach the model, and `app.prepare { … }` for async functions.
- A control that opens another app, or a dialog of macOS, needs a stand-in in `Stage.swift` first. A menu mustn't really open either, because it would show on the screen.
- It can't tell how things look (`pictures` can), or what VoiceOver says aloud.
