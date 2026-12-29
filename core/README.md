# Core

`BrokeMyArmCore` is the Swift library that the app is built on: engines, graphics methods, bottles, launching and logs. It has no user interface. `bma` is a command-line tool that uses it. `BrokeMyArmMCP` lets assistants such as Claude use it, see [Tools for assistants](#tools-for-assistants).

```sh
engine=$(tools/fetch-prebuilt-engine.sh)
swift build --package-path core
bma=core/.build/debug/bma

$bma bottle create "My game"          # sandboxed, without internet: see "Limits of the isolation"
$bma inspect ~/Games/MyGame/game.exe
$bma run "My game" ~/Games/MyGame/game.exe --method wine -- -windowed
$bma logs "My game"
$bma logs "My game" --severity warning --times   # also --search, --program, --list
$bma ps                               # what runs in any bottle, whatever started it
$bma quit "My game" game.exe          # one program; `bma stop` ends the whole bottle
```

The app's library is a list of games, each in a bottle. `bma` can add and play them too:

```sh
$bma game add ~/Games/MyGame          # copies the folder into a new sandboxed bottle
$bma game install ~/Discs/setup.exe   # runs an installer in a new sandboxed bottle, then lists what it installed
$bma game list
$bma game play "My Game"              # with the settings it has in the app
$bma game settings "My Game" Reverb off
$bma game window "My Game" 1280x720 --full-screen     # --no-full-screen for a window of any size
$bma game window "My Game" --frame-rate                # Metal's overlay, for games that DXMT draws
$bma game window "My Game" --limit 60                  # at most 60 frames a second, for those games
$bma game add ~/Games/MyGame --copy-to /Volumes/Games    # copies to a folder of your choice, seen as a drive
$bma game add /Volumes/Games/MyGame --in-place           # plays it where it is, without a copy
$bma game install ~/Discs/setup.exe --folder /Volumes/Games/Installed   # the installer can install there
$bma game rename "My Game" "My Game (modded)"            # its name in the library
$bma game move "My Game" --to /Volumes/Games             # moves it to another folder or disk; --to-bottle moves it back
$bma storage                                             # what takes space on each disk
$bma game remove "My Game"                               # takes it off the list; files stay
$bma game remove "My Game" --delete-files                # also deletes a folder that BrokeMyArm made
```

The last one changes a setting of the game itself, in the game's own file. That works for games with a [`game.json`](#recipes).

Programs in a bottle can keep their files in a folder anywhere on the Mac, which they see as a drive:

```sh
$bma folder add "My launcher" /Volumes/Games/Library   # drive D:, or --letter G
$bma folder list "My launcher"                         # free space, and whether it can be used
$bma run "My launcher" 'D:\MyGame\game.exe'
$bma folder move "My launcher" D /Volumes/New/Library  # after you moved the folder yourself
$bma folder remove "My launcher" D                     # the folder and its files stay

$bma launcher list                                    # the launchers we know and their official pages
$bma launcher install steam ~/Downloads/SteamSetup.exe --games-folder ~/Games/Steam
$bma launcher games "Steam"                           # its games, downloads and what runs
$bma launcher play "Steam" "Tiny Orbit"
$bma launcher quit "Steam" --game "Tiny Orbit"        # without --game, asks the launcher to end
$bma launcher browser "Steam" separate-process        # if its window stays black; then quit it and open it again
```

New bottles use the latest of our own engines, if there is one (`built` in its `engine.json`, or else the date of its folder), and otherwise the ready-made one with the newest Wine. `bottle create --engine` picks another. For a game, `game add` and the app pick by program instead: an engine whose `engine.json` lists `"fixes": ["wow64-mode-switch"]` comes first for a 32-bit one, because the others crash 32-bit programs at random, and then Wine 8.16, which is the one that has been seen to run a 32-bit game well. The newest ready-made engine can't show DirectX 10 and 11 games in a window. `$bma engine list` lists each engine's limits.

```sh
$bma engine list                      # installed, with size and the bottles that use each, and what can be installed
$bma engine install                   # our own, which is the recommended one; or a name from the list
$bma engine remove prebuilt-wine-11.23-dxmt-0.81   # refused while a bottle uses it
$bma bottle engine "My game" prebuilt-wine-8.16-3shain-dxmt-0.81   # changes a bottle's engine; games, settings and saved games stay
```

`install` runs [`tools/fetch-prebuilt-engine.sh`](../tools/fetch-prebuilt-engine.sh), the only place that knows where engines come from. It leaves nothing half done, also when it's cancelled or the program that runs it ends. Assistants have `list_engines`, `install_engine` and `remove_engine`, and the last two ask the person first.

To see how fast a game runs, play it with `bma speed`:

```sh
$bma speed "My Game"                          # skips 30 s of loading, then records 60 s
$bma speed "Tiny Orbit" --seconds 0           # until it closes; also a game that a launcher installed
```

It starts the game with Metal's overlay writing its frame times to the log, and keeps the overlay invisible. Nothing is put into the game. The report has frames per second, the slowest 1% of frames, freezes, and the processor cores used. It says when the Mac was busy, so that such numbers aren't compared. A launcher passes the setting on only to a game that it starts after it was opened this way, so quit it first. Only games that draw with Metal, such as with DXMT, can be recorded.

Under the numbers it says in plain words how the game ran, what held it back and what to try (`SpeedVerdict`): other programs that kept the Mac busy, the graphics chip, one program that kept a processor core busy, a limit that it kept to, and freezes. The last report of each game stays beside its bottle's settings: `bma speed "My Game" --last` shows it again, `get_game` and `list_library` tell it to assistants, and the game's page in the app shows it. Assistants record with `measure_speed`.

`bma help` lists the other commands. `bma run` exits with the program's exit code, or 125 if the program couldn't be started.

| Variable | Default | Contents |
|---|---|---|
| `BMA_CACHE` | `~/Library/Caches/brokemyarm` | Engines, in its `engines` folder |
| `BMA_BOTTLES` | `~/Library/Application Support/BrokeMyArm/Bottles` | Bottles |
| `BMA_APP` | The app that contains `bma`, or else the installed one | The app that `bma mcp` opens to ask something. It opens none if only `BMA_BOTTLES` is set |
| `BMA_SANDBOX_TOOL` | Found from the location of `bma` | `tools/sandbox/sandboxed-wine`. `sandboxed-helper` has to be beside it |

## Tests

```sh
swift test --package-path core         # the library, without Wine
core/integration-test.sh "$engine"     # bma with a real engine
tools/test-turn core/logs-test.sh "$engine"  # what runs in a bottle and what it logs, with a real engine and small windows
tools/test-turn core/mcp-test.sh "$engine"   # bma mcp with a real engine and a small window
tools/test-turn core/folders-test.sh "$engine"          # games on another disk, played by a disk image; also: exfat, fat
tools/test-turn core/installers-test.sh "$engine"   # 7-Zip's .exe and .msi installers, Downloads, "let the game decide"
```

The integration test prints `KNOWN ENGINE CRASH` when Wine 11.23 crashes in the 32-bit DirectX 8 test at one of two places that are known to be the engine's fault. Any other crash is a failure.

## Using the library in the app

Start with a `Workspace`. Everything hangs off it, and all of it can be used from any task.

```swift
let workspace = Workspace.standard()

// Bottles
let listing = try workspace.bottles.list()          // .bottles, and .damaged with the reason
let bottle = try await workspace.bottles.create(name: "My game") { progress in
    // .preparing, .installingWindows, ... with a .message to show
}

// Which method?
let program = try WindowsProgram(url: exe)          // reads the header, never runs the file
let engine = try workspace.engines.engine(bottle.settings.engine)
let advice = MethodAdvice(program: program, engine: engine)
advice.recommended                                  // nil if nothing fits
advice.explanation                                  // why
advice.assessments                                  // every method, with its .problems

// Run it
let running = try await workspace.runner.launch(
    LaunchRequest(program: exe.path, method: .method(.dxmt)), in: bottle.id)
running.state                                       // observable: .running, then .ended(status)
for await text in running.output() { }              // what it prints
try await workspace.runner.stop(bottle.id)          // force quits the whole bottle

// What runs, whatever started it
let programs = workspace.bottles.processes(in: bottle.id).filter { !$0.isPartOfWindows }
try await workspace.runner.quit(programs[0], in: bottle.id)     // one program, not the bottle

// Logs, in pieces
let reader = LogReader(workspace.runner.logs(bottle.id)[0])
let latest = reader.read(.earlier, limit: 200, matching: LogFilter(severity: .warning, program: "game.exe"))
let new = reader.read(.later, from: latest.end)     // later, for what was added

// Games
let scan = try await GameScan.scan(folder)          // .best, .candidates, .suggestedName
let ref = try await workspace.bottles.addGame(NewGame(scan)) { progress in }
let played = try await workspace.runner.launch(game: ref.game, in: ref.bottle)
let report = RunReport(name: "My Game", status: await played.waitUntilEnded(), duration: 60,
                       log: played.log.text(), wasStopped: false)
report.isProblem                                    // then show .title, .message and .suggestions
```

| Type | Job |
|---|---|
| `EngineStore`, `Engine` | Find engines, and say what each one can run |
| `GraphicsMethod`, `MethodAdvice` | Describe the methods, and judge them for a program |
| `PEFile`, `WindowsProgram` | Read an `.exe` header safely |
| `BottleStore`, `Bottle`, `BottleSettings` | Create, list, change, duplicate and delete bottles |
| `ProgramRunner`, `LaunchPlan`, `RunningProgram` | Plan, start, follow and stop programs |
| `GameScan`, `ProgramResources` | Find the program to play in a folder, with its name and icon |
| `Game`, `NewGame`, `CopyEstimate` | A game in a bottle, and what adding one takes |
| `GameRecipe`, `GameSettingValues` | Read and change a game's own settings, from `recipes/*/game.json` |
| `NewInstallation`, `InstalledProgram` | Run an installer in a bottle of its own, and find what it installed |
| `BottleProcess` | A Windows program that is running |
| `BottleFolder`, `FolderNote` | A folder that a bottle sees as a drive, its state, and what to know before using one |
| `LocalPorts`, `PortHelper` | [Ports on this Mac](#ports-on-this-mac) that a bottle's programs reach, and the program that waits there |
| `LauncherRecipe`, `LauncherLibrary`, `LauncherGame` | Install and open a game launcher, list its games and start one, from `recipes/*/launcher.json` |
| `LogFile`, `LogReader`, `LogFilter` | Find logs, and read them from any position in either direction |
| `LogDetail` | How much Wine logs, for a bottle or a single run |
| `RunReport` | Say in plain words why a program ended, and what to try |
| `ActivityMonitor` | Observable list of running bottles and the programs in them, including ones started with `bma` |
| `AssistantStore`, `Approval` | What assistants may do, and their questions for the person |
| `AppPage`, `AppOpener` | Links to pages of the app, and opening it from another program |
| `CoreError` | Every error, with a message that can be shown as it is |

Things to know when you build on it:

- **A program ending isn't the bottle stopping.** A launcher can exit while its game runs. `RunningProgram` follows the program you started, and `ActivityMonitor` follows the bottle.
- **A game that runs isn't started again.** `ProgramRunner.launch(game:)` throws `CoreError.gameRunning` then, because two at once could spoil its saved games. It looks while it has the bottle's lock, so that also holds when the app, `bma` and an assistant start a game at the same moment. This is only for games that need no launcher: Steam and the EA app decide themselves what a second start does. `launch(_:in:)`, which `bma run` uses, starts whatever it's given.
- **Programs outlive the app.** After a restart, `ActivityMonitor` shows what is still running, but there is no `RunningProgram` for it. `ProgramRunner.logs` still has its log.
- **`BottleStore.processes` asks macOS, not Wine**, so it starts nothing and also sees what a launcher started. It takes about 2 milliseconds of processor time, and 5 more for each program it hasn't seen before. Call it off the main thread, or read `ActivityMonitor.processes`. The path comes from the file that the program has mapped, because its command line can claim anything. A hostile program can still hide itself or change what's shown, so never decide what's safe by it.
- **A log page can be empty although there is more**, because a call looks through 4 MB at most. Go on from `start` or `end` until `isAtStart` or `isAtEnd`.
- **Creating a bottle is slow**, about 13 seconds on an M6. Cancel the task to stop it. Nothing is left behind.
- **In a Windows desktop the exit status is always 0**, even after a crash. `RunReport` goes by the log.
- **An installation outlives the app.** `installation` in `bottle.json` marks a bottle whose installer runs, or has ended without anyone picking the game. `finishInstallation` removes it.
- **`ProgramRunner.changeEngine` works on a copy** and swaps it in when Windows has been updated, so a failure changes nothing. Saved games stay.
- **Offer `forceMethod` only when `MethodAssessment.canBeForced` is true.**
- **`LaunchRequest.isSandboxed` can turn the strict sandbox on, never off.** Check `RunningProgram.plan.sandbox` for what happened. `BottleStore.setSandbox` changes the level. Ask the person before giving a bottle more, with `SandboxLevel.warning`.
- **A new bottle is sandboxed unless you say otherwise** (`sandbox` of `create`, `NewGame` and `NewInstallation`). It's a `SandboxLevel`: `.on`, `.withLocalConnections`, `.withInternet` or `.off`. More than `.on` is the person's choice. `SandboxLevel.reach` says in one line what programs can reach.
- **Ask before you add a folder, with `folderNotes` in front of the person.** Programs may change everything in it. `BottleFolder.state` and `freeSpace` look at the disk, so call them off the main thread.
- **Use `Bottle.macURL` and `Bottle.windowsPath` to translate paths.** They know the bottle's folders.
- **Crashes show no window.** Wine's crash dialog is off, so it's up to the app to say that a program crashed. To get backtraces in the log, set `"winedbg.exe": "builtin"` in a bottle's `dllOverrides`.

For tests and previews, make a `Workspace` with a `WineRuntime` of your own. The `BrokeMyArmTestSupport` library has one that needs no Wine.

## Tools for assistants

`bma mcp` is a server for the [Model Context Protocol](https://modelcontextprotocol.io) on standard input and output. The assistant's program starts it. `app/build.sh` puts `bma` in the app, at `BrokeMyArm.app/Contents/MacOS/bma`. For Claude Code:

```sh
claude mcp add brokemyarm -- /path/to/BrokeMyArm.app/Contents/MacOS/bma mcp
```

It works on the same files as the app, which shows changes within a second and doesn't have to run.

### Adding a tool

Everything a person can do in the app needs one. Tools are in `Sources/BrokeMyArmMCP/Tools`. Make a file of your own there, and add its list to `Tool.all` in `AllTools.swift`:

```swift
import BrokeMyArmCore

extension Tool {
    static let folders = [removeFolder]

    private static let removeFolder = Tool(
        "remove_folder", title: "Remove a folder from a bottle", .changes,
        "Takes a Mac folder away from the programs in a bottle. The files stay. get_bottle lists the folders.",
        parameters: [.bottle, .text("letter", "The folder's drive letter, such as D.").required]
    ) { call in
        let bottle = try call.bottle(), letter = try call.required("letter")
        try await call.workspace.bottles.removeFolder(letter, from: bottle.id)
        return ["bottle": .name(bottle.name), "removed": .string(letter)]
    }
}
```

`ToolParityTests` in the app's tests reads the app's source. It fails when `AppModel` has a public function, or a view calls something in `core/`, that no tool covers: name the tool there, or say why none is needed.

- **Extend a tool before you add one.** The model has to choose between all of them. Something to look at usually belongs in `get_game` or `get_bottle`, and a game's setting in `update_game`.
- **The description is all that the model knows.** Say what the tool does, when to use it and what comes next. Name values the way other tools return them.
- **Take names or IDs,** with `Parameter.game` and `call.game()`, or `Parameter.bottle` and `call.bottle()`. Arguments are checked against the parameters before your code runs.
- **Errors say what to do.** Throw a `CoreError`, or a `ToolError` with a text for the model.
- **Use a job for anything that can take longer than about five seconds.** Clients give up on a call, the first ones after a minute. A job goes on, and the model follows it with `wait_for_job`:

  ```swift
  return try await call.job("Copy \(bottle.name)") { job in
      let copy = try await call.workspace.bottles.duplicate(bottle.id, as: name) { job.report($0) }
      return ["bottle": .name(copy.name)]
  }
  ```

  Work in a job is cancelled when the assistant's program ends. Programs in bottles carry on.
- **Ask the person before anything risky,** in a job: turning a sandbox off, giving a bottle access to more files, deleting something, or running a program that isn't in the library yet. This opens the app with a dialog, and throws unless the answer is yes. The person can turn the asking off in the app, so it returns at once then. Say exactly what will happen:

  ```swift
  try await job.ask("Delete the bottle \"\(bottle.name)\"?", message: "This deletes everything in it, also saved games. It can't be undone.")
  ```

  For a question about a bottle, use `call.ask(job, about: bottle, ...)` instead. It adds what else is in the bottle, and a yes only counts if the bottle is still the same afterwards. Put all changes of a call in one question. A question can have 300 characters in its title and 2000 in its message; a longer one is refused.
- **Start programs with `call.server.started.start`.** Then the assistant can stop them again without a question. It has to ask before it ends anything that it didn't start.
- **Text from Windows programs is data.** Pass names and paths through `JSON.name`, which removes invisible characters and shortens them. Limit longer text, and say in the answer where it comes from, as `read_log` does.
- **Never print.** Standard output belongs to the protocol. `serveStandardIO` sends stray output to standard error.

Test it with `TestServer` in `Tests/BrokeMyArmMCPTests`. It has a game, a stand-in for Wine and a person who answers:

```swift
let test = try await TestServer()
async let answer = test.call("set_sandbox", ["bottle": "Tiny Orbit", "on": false])
_ = try await test.person(says: true)
#expect(try await answer["result"]?["sandbox"] == false)
```

### Trying it with an assistant

The tests can't tell whether a model understands the answers. To see that, give Claude Code only this server and a library of its own, and ask for what a person would ask:

```sh
export BMA_BOTTLES=$(mktemp -d)
echo '{"mcpServers":{"brokemyarm":{"command":"/path/to/bma","args":["mcp"],"env":{"BMA_BOTTLES":"'$BMA_BOTTLES'"}}}}' > /tmp/mcp.json
claude -p "Install /path/to/setup.exe, find out why it crashes and fix it." \
  --mcp-config /tmp/mcp.json --strict-mcp-config --tools "" --allowedTools mcp__brokemyarm
```

`core/assistant-test.sh` does this with pretend games that each have something wrong, answers the questions, and shows every call. It uses your own Claude account.

With `BMA_BOTTLES` set, the app isn't opened, so something else has to answer the questions in `$BMA_BOTTLES/.assistants/questions`.

Two things that a model can't guess, and that answers therefore say:

- A game with a window size runs in Wine's desktop. On an engine without the fix `desktop-output`, its log misses what the program itself prints.
- A sandboxed program only gets the environment variables of Wine and the graphics layers.

### How it works

- **The protocol is our own code,** about 200 lines in `MCPServer.swift` and `StandardIO.swift`. We only need tools over standard input and output. The official Swift SDK would bring four more packages into `bma`, and its first stable version came out in December 2026. It would be worth it for a server over HTTP.
- **It speaks 2026-07-28,** where every request stands alone, and the older versions that start with `initialize`. Claude Code tries the new one first.
- **Questions for the person are files** in `.assistants` in the bottles folder, because the app is another program. `AssistantStore` writes and reads them. The app shows `pending()` and calls `answer`, and an answer only counts for exactly the text that was asked. A question goes away after five minutes, or with the server.
- **This protects against a confused or misled assistant, not against a hostile program on the Mac.** One that runs without a sandbox under your account can change these files, and the bottles too.

## What's in a bottle

```
<UUID>/
  bottle.json     settings
  session.json    what is running, and in which mode
  logs/           the last 20 logs
  data/           everything that programs may write
    prefix/       the Wine prefix, with drive_c
    home/         stands in for the Mac home folder
    tmp/
```

The folder's name is an ID, so renaming a bottle moves nothing and a name can never be used as a path. The settings and logs are outside `data` so that a sandboxed program can't change them.

`bottle.json` can be edited by hand. Only `version` and `name` are required:

```json
{
  "version": 1,
  "name": "My game",
  "engine": "prebuilt-wine-11.23-dxmt-0.81",
  "graphicsMethod": "automatic",
  "sandbox": false,
  "dllOverrides": { "d3d8": "native,builtin" },
  "environment": { "DXMT_LOG_LEVEL": "info" },
  "wineDebug": "fixme-all",
  "folders": [{ "letter": "D", "path": "/Volumes/Games/Library" }],
  "ports": { "udp": [27510], "helper": { "program": "/Users/me/Relay/relay", "arguments": ["--port", "27510"] } },
  "games": [
    {
      "id": "0B6E3C5E-6F0B-4E0E-9C39-0D6B8C6B7B11",
      "name": "My Game",
      "program": "C:\\Games\\MyGame\\game.exe",
      "folder": "C:\\Games\\MyGame",
      "arguments": ["-windowed"],
      "graphicsMethod": "automatic",
      "desktop": "1280x720"
    }
  ]
}
```

A game needs an `id`, a `name` and a `program`. `desktop` is the size of the Wine desktop it runs in. Without one, the game opens its own windows.

With an engine that has [fast sync](../engine/README.md#fast-sync), `"fastSync": false` turns it off for the bottle. It's on when the key is missing, and counts from the bottle's next start. `bma bottle fast-sync NAME off` and `fast_sync` of `update_bottle` set it.

A mistake in the file is an error that names the problem, and so is a setting that doesn't exist. Files that are damaged or from a newer version are never overwritten. `dllOverrides` win over the graphics method's own, which is how a mod that replaces `d3d8.dll` or `d3d11.dll` gets loaded.

## Folders as drives

`folders` in `bottle.json` lists folders on the Mac that programs in the bottle see as drives, with letters from D to Y. Wine finds drives through links in `prefix/dosdevices` and types in its registry. Programs can change both, so the settings decide, and each start puts them right.

- **It looks like a fixed disk**, with the free space of the disk it's on, which is what launchers ask for. A network disk looks like one, and launchers usually refuse those.
- **The bottle has to be stopped** to add, move or remove a folder. Wine looks for drives when it starts.
- **Some folders can't be a drive:** a whole disk, your home folder, Documents and the like, `Library`, hidden folders in your home folder, apps and system folders, and anything with bottles or engines in it. A folder *in* Documents is fine. Neither can two folders of one bottle overlap.
- **If the disk isn't connected,** programs on it don't start and the message says why. Everything else in the bottle still starts, and the letter stays reserved.
- **A link is never followed.** If something replaced the folder with one, it counts as unusable until you choose the folder again.
- **Several bottles can share a folder,** and a duplicate shares its original's. All of them have to have the same sandbox setting. Otherwise a sandboxed program could change a game that then runs with more access.
- **Deleting a bottle or removing a drive never touches the folder.** A drive can't be removed while a game on the list is on it.
- **A game can live on a drive.** `NewGame.destination` copies it to a folder or plays it where it is, and the folder becomes a drive of its bottle. A single program file can't be played where it is, because its folder usually holds other things.
- **Removing a game can delete only a folder that BrokeMyArm made for it** (`Game.madeFolder`, `BottleStore.files(of:in:)`). It refuses if another game's program is inside, if the folder was moved or replaced, or if any part of the way to it is a link. A game played where it is is never deleted.
- **A copy to another disk needs room there for the game**, and room for Windows on the disk with the bottles.
- **A disk that was disconnected and connected again** is the same to us, also on exFAT and FAT: a folder that BrokeMyArm made can still be deleted, and one that took its place can't. `core/folders-test.sh` checks this with a disk image.
- **APFS works best.** On exFAT and FAT, macOS adds files whose names start with `._`, and Windows programs see them. FAT can't hold files of 4 GB or more. Disks with the Windows format NTFS are read-only on a Mac: games on them can be played, but not installed or updated.

Wine also gives letters of its own to removable disks, such as USB sticks. Those come and go with the disk, and programs see them as removable.

## Ports on this Mac

A mod for playing together can need a program on the Mac, a relay, that the game talks to and that passes everything on to a server. With `ports` in `bottle.json` the game itself stays without internet: its sandbox opens single UDP ports on this Mac, and a helper waits there.

```sh
$bma bottle ports "My game"                    # what is open now
$bma bottle ports "My game" 27510 --helper ~/Relay/relay -- --port 27510 --servers servers.txt
$bma bottle ports "My game" 27510,27511        # replaces all of it: two ports and no helper
$bma bottle ports "My game" --none
```

- **The game reaches these ports on this Mac and nothing else.** It has to connect its socket to `127.0.0.1` without binding it first. Ports below 1024 can't be opened, because macOS's own services wait there. Without the sandbox, a program reaches every port anyway.
- **The helper has a sandbox of its own,** [`sandboxed-helper`](../tools/sandbox/sandboxed-helper), whatever the bottle has. It can wait at these ports, send UDP packets to any address, look up names, and read the folder that it's in. Nothing else. It starts in that folder and gets no environment variables.
- **It should wait at `127.0.0.1`.** macOS has no rule for that: a helper that waits at all of the Mac's addresses can also be reached from the home network.
- **It starts with the first program in the bottle and ends with the last,** also when the app has quit, because `bma-log` runs it. At the end its input is closed. Two seconds later it's stopped if it's still there. What it prints is in the log, with its name.
- **The game goes on without it.** If the helper can't start or ends early, the log says so. `LaunchPlan.notes` has the reason if it's known before the start.
- **It has to be a program for the Mac,** not a script, in a folder of its own where no Windows program can write: outside the bottles and their drives. Such a folder can't become a drive either. Both are checked at each start, too.
- **The bottle has to be stopped** to change any of this. Going back to a snapshot leaves it as it is now. A duplicate has the same ports and helper, so only one of the two can use them at a time.
- **An older version of the app refuses to open such a bottle,** because it doesn't know the setting. `--none` removes it again.

A helper can send what the game tells it to any address, so ask the person before you set one. The assistants' `set_ports` does, and `get_bottle` shows what is set. The app shows it too, under "On This Mac", where a person can turn it off.

## Moving a game

`BottleStore.moveGame` moves a game between its bottle and folders anywhere on the Mac. `planMove` says beforehand what would happen, or why it can't be done. Saved games and settings stay in the bottle, unless the game keeps them in its own folder.

1. **Note it down.** The new folder's name goes into `leftovers` in `bottle.json`. It's a hidden one, `.bma-` and a UUID.
2. **Copy.** On the same APFS disk it's a clone, which takes a moment and no space.
3. **Check.** A real copy is written to the disk, then read back and compared byte by byte with the original. If the original changed in the meantime, the move is off.
4. **Switch.** The folder gets its name, and one write of `bottle.json` changes the game's program, folder, arguments and drive, and notes down the old folder as the next leftover. Before this write the game is in the old place, and after it in the new one.
5. **Delete the old folder.** If something in it changed since the comparison, it stays, and the person is told.

Whatever interrupts this, taking the bottle's lock (`BottleStore.lock`) or `finishMoves` deletes the leftovers. If their disk isn't connected, they stay on the list. A folder that can't be cloned, on one exFAT or FAT disk, is renamed instead, and an interrupted move puts it back. `GameMoveTests` stops a move after each step, and `core/folders-test.sh` kills `bma` halfway on a disk image.

- **What is deleted:** outside the bottle, only what `GameFiles.canDelete` allows. On the bottle's own C: drive also the folders of installed games, because no person made those.
- **Installed games:** the registry has the place that the installer chose (`Game.installedFolder`). When such a game leaves the C: drive, a link stays there, and each start checks it. A game that was installed on a drive keeps the letter and the path, or it can't be moved.
- **Drives:** one that was made along with a game (`BottleFolder.isAutomatic`) goes when its last game leaves. Others stay.
- **It's refused** while programs run in the bottle, or in another one that uses either folder, and for a launcher's games: `LauncherRecipe.howToMoveGames` says what to do there (`moveHelp` in the recipe).

## Snapshots

A snapshot keeps a bottle's `data` (a clone, so it needs APFS) with its `bottle.json`, in `snapshots/ID` beside `data`, where sandboxed programs can't reach it.

```sh
bma bottle snapshot take "Most Wanted" "before the mod"
bma bottle snapshot list "Most Wanted"
bma bottle snapshot restore "Most Wanted" "before the mod"
bma bottle snapshot delete "Most Wanted" "before the mod"
```

Going back first keeps the present state as "Before going back". The engine and the settings for programs go back too. The name, the folders that are drives, the ports and the launcher's own setup stay, and the sandbox never gets weaker. Games in folders outside the bottle aren't in a snapshot.

The new files are swapped in with one rename. Before that, the settings that belong to them are written to `.going-back`, so that whoever takes the bottle's lock next writes them if a crash came in between.

Duplicating a bottle doesn't copy its snapshots, and deleting it deletes them.

## What takes space

`BottleStore.storage` lists games, bottles, launchers and their games, engines and logs for each disk, with the largest first. Everything counts once: a game isn't part of its bottle's size, and one that two bottles share is listed once. It looks at every file and wakes sleeping disks, so call it only when someone asks. A clone counts in full, so deleting one can free less than its size.

## Logs

A small program, `bma-log`, writes each log (`Sources/LogWriting`). It runs beside the Windows programs, so they carry on when the app quits, and it ends when they do. It has to be in the same folder as `bma` or the app.

- **Programs don't wait for the disk.** One thread only empties the pipe that they print to, and another writes. When programs print faster than 4 MB a second for long, some of it is left out, and the log says how much. The same happens when the disk is full.
- **A log takes up to about 16 MB:** the first 4 MB, and the latest 8 to 12 MB in parts beside it. All logs of a bottle together stay near 100 MB. The oldest go first, 20 are kept at most, and a log that is being written stays.
- **Each line says when it was written and by which program:** `2026-12-22 03:06:07.123 [game.exe] 0020:0024:err:module:...`. Wine puts the number of the process in its messages (`+pid`) and names the files that it loads (`+loaddll`), which is how `bma-log` knows the program. It doesn't keep those messages. What a program prints itself has no number, so when a bottle runs several programs, it says `[]`.
- **It also keeps the display on while a game is in front,** because macOS doesn't count a game controller as activity. It runs outside the sandbox, where programs may not ask for that themselves. It looks twice a minute which window is in front. The program counts as a game if a controller is connected or its window covers a whole display, so a settings window that someone leaves open doesn't keep the display on. A launcher (`ownPrograms` in its recipe) doesn't count, and neither does a locked Mac. `pmset -g assertions` shows it as "BrokeMyArm: a game is in front".
- **`logDetail` in `bottle.json`** is `normal` or `detailed`. `bma run --detailed-log` and `bma game play --detailed-log` do it for one run. For Wine's own channels there is still `wineDebug`.

### What it costs

Measured on an M-series Mac with the display off, with [`tests/programs/prints_lines.c`](../tests/programs/prints_lines.c) on Wine 12, one run each. Read small differences as noise.

| The program prints | Sandbox | Its processor time without `bma-log`, into a file | With `bma-log` | `bma-log` itself | Log on disk |
| --- | --- | --- | --- | --- | --- |
| 200,000 lines at once | off | 0.53 s (2.6 µs a line) | 0.45 s (2.6 µs) | 0.30 s, 10 MB of memory | 15 MB |
| 200,000 lines at once | on | 0.44 s (2.1 µs) | 0.41 s (2.6 µs) | 0.32 s, 10 MB | 15 MB |
| 20,000 lines a second for 5 s | off | 0.67 s | 0.37 s | 0.05 s, 4 MB | 12 MB |
| 20,000 lines a second for 5 s | on | 0.29 s | 0.27 s | 0.04 s, 4 MB | 12 MB |

How fast a game then draws hasn't been measured.

## Updates

`workspace.updater` replaces the installed app with a newer version. The app uses it, and so do `bma update` and the assistant's tool `update_app`.

```swift
if let update = try await workspace.updater.check() {         // seconds
    print(update.title(installed: "0.4"), update.whatItBrings)
    _ = try await workspace.updater.install(update, inFront: true) { print($0.message) }
}
```

1. **Look and get** (`UpdateSource.swift`). `ReleaseUpdates` reads `update.json` of the newest [release](../app/README.md#publishing), and offers it if its build number is higher than the installed one's. That number is the time of the commit it was built from, such as `20261225.223148`. Then it downloads the app, compares its SHA-256, and signs it for this Mac. Nothing about the Mac or its person is sent.
2. **Check.** It has to be the version that was wanted, with a whole signature, and its `bma` has to run.
3. **Swap** (`UpdateHelper.swift`). The installed app is opened a second time, without windows. This helper asks the app to quit, swaps the two in one step, opens the new one and waits until that has read its engines and bottles (`reportStart`) and stayed open for three seconds. If it doesn't, the old one is put back and opened. macOS lets an app change itself but may stop other programs, so it's always BrokeMyArm that does this, also when `bma` or an assistant asked for it.
4. **Say how it went.** `lastOutcome` reads it from a file, because the app that asked has quit by then.

While the app is being replaced it has to quit when asked, also with a sheet open, which would keep it open otherwise.

While something runs in a bottle, nothing is swapped (`CoreError.updateWaits`). If it started during the download, the new version is kept and installed later. The replaced version stays in `$BMA_CACHE/update/previous`. To go back by hand, copy it to Applications as `BrokeMyArm.app`.

A `bma mcp` that runs during an update stays the old version until the assistant's program starts it again. `updater.isOutdated` tells.

**What it brings** comes from [`WhatsNew.md`](../app/bundle/WhatsNew.md): the lines that the installed app doesn't have yet. The version is in [`Info.plist`](../app/bundle/Info.plist) and nowhere else.

**Older versions have to understand `update.json`.** They only read what they know in it, so more can be added. For a change that they can't cope with, raise its `format` in [`publish.sh`](../app/publish.sh): they then ask the person to install the new version by hand.

**BrokeMyArm 0.4 and older** cloned the repo and built new versions with Xcode. They still get to the newest one that way, so `app/build.sh FOLDER` has to work in a clone that has only `app`, `core`, `recipes`, `tools` and the files beside them.

**Every new version has to call `reportStart` and understand `--finish-update`,** or it can't be installed or updated any more. `app/update-test.sh` finds that out. Call `reportStart` before anything that opens a path outside the library and the cache, such as a launcher's games or a bottle's folders. macOS may ask the person whether BrokeMyArm may open another disk, and until somebody answers, the app waits. The old version would come back after a minute though nothing is wrong. `LaunchTests` checks the order.

### The signature

[`sign.sh`](../app/sign.sh) signs with a certificate that [`signing-identity.sh`](../app/signing-identity.sh) makes on this Mac the first time. `app/build.sh`, `app/install.sh` and the updater use it, so a downloaded version gets the same signature as the one before, and no key has to leave a Mac. macOS remembers permissions, such as for an external disk, for the signature. So with the same certificate they last over an update, and without one it asks again each time. Seen on 23 December 2026 with an external disk: macOS asked about it for the first version with this certificate. After that was answered, the next update brought no new question.

- The key is in `~/Library/Application Support/BrokeMyArm Signing`, which only the user can open. Whoever has it can sign a program that macOS takes for BrokeMyArm. No sandboxed program can read it, whatever folders are opened to it: `tests/signing-key-test.sh` checks that. A program without a sandbox can, like all your files.
- If it's lost, the next update makes a new one. Updates still work, and macOS asks for the permissions once more.
- It isn't in the cache, so that emptying the cache doesn't lose it. The login keychain isn't used, and the list of keychains that all programs search stays as it is. Before macOS 27, `codesign` only finds a key through such a list, so `sign.sh` gives it a scratch home folder with one of its own.

## Recipes

`recipes/*/game.json` says which of a game's own settings matter here and where the game keeps them. The app shows them as switches and menus on the game's page. A new game needs a new file, no code.

```json
{
  "version": 1,
  "programs": ["orbit.exe"],
  "settingsFile": "Documents/Tiny Orbit/orbit.cfg",
  "settings": [
    {
      "section": "Sound",
      "key": "Echo",
      "label": "Echo",
      "explanation": "Sounds repeat when it's on.",
      "values": [{ "value": "0", "label": "Off" }, { "value": "1", "label": "On" }],
      "recommended": "0"
    }
  ]
}
```

- `programs` are the file names of the game's program.
- `settingsFile` is relative to the Windows user's folder. It has to be a text file with `[Section]` and `key=value` lines.
- Values called Off and On, in this order, make a switch. Anything else makes a menu.
- A game without a settings file gets one with the `recommended` values when it starts. After that the file is the person's: the app only shows what is recommended.

Changing a setting keeps every other byte of the file. It only works while the bottle is stopped, because a game writes its settings when it ends. The file belongs to a program we don't trust, so no link on the way to it is followed.

### Game launchers

`recipes/*/launcher.json` describes a launcher such as Steam, so that a new one needs a new file and no code. [docs/launchers.md](../docs/launchers.md) says what is known about the real ones.

```json
{
  "version": 1,
  "id": "moonbase",
  "name": "Moonbase",
  "page": "https://moonbase.example/download",
  "installer": { "fileNames": ["MoonbaseSetup.exe"], "arguments": [] },
  "programs": ["C:\\Program Files (x86)\\Moonbase\\moonbase.exe"],
  "ownPrograms": ["moonbase.exe", "moonweb.exe"],
  "arguments": [],
  "playArguments": ["-applaunch", "{id}"],
  "quitArguments": ["-shutdown"],
  "library": { "format": "steam", "folder": "C:\\Program Files (x86)\\Moonbase", "hidden": ["228980"] },
  "browserArguments": { "moonweb.exe": "--in-process-gpu" },
  "dllOverrides": {},
  "environment": {},
  "registry": [{ "key": "HKEY_CURRENT_USER\\Software\\Moonbase", "name": "Quiet", "number": 1 }]
}
```

- `id` is also the name of the recipe's folder. A bottle's `bottle.json` has it in `launcher`.
- `page` is where a person downloads the installer. We never do that for them.
- `programs` are the places where the launcher can be. The first one that exists counts.
- `ownPrograms` are the file names of everything that belongs to the launcher itself, such as its browser. While a game is in front, engines with `launchers-step-back` run them on the small cores.
- A file name in `installer` can have one `*` for a part that changes, such as a version.
- `{id}` in `playArguments` is the ID that the launcher gives a game. `{urlID}` is the same for use in a link, and `{folder}` is the game's folder. If the launcher wants another ID than the one in its list, `library.ids` says which.
- `library.format` is `steam`, `ea`, `epic` or `registry`. `folderSetting` names a file and a key in which the launcher writes down another folder for games.
- `epic` reads Epic's `*.item` files in `folder`. `registry` reads one key per game from the bottle's registry and has no `folder`, but this:

  ```json
  "registry": {
    "key": "HKEY_LOCAL_MACHINE\\Software\\Moonbase\\Games",
    "folder": "InstallDir",
    "name": "Title",
    "id": { "value": "Uninstall", "after": "--game=" },
    "partOf": "BaseGame",
    "state": { "file": "install.state", "installed": 10 }
  }
  ```

  Only `key` and `folder` are needed. `folder` and `name` are values of a game's key. Without `id`, the ID is the name of the key. A key with the value `partOf` is an extra and isn't listed. If the game's folder has the file in `state`, the game is installed once that file starts with the byte `installed`. Wine writes the registry to disk about half a minute after a change, so a new game shows up that much later.
- `browserArguments` are switches for the launcher's built-in browser, by the name of its program. They need an engine that adds them.
- `registry` values have a `text` or a `number`.
- `worksInSandbox` is `true` once someone has installed the real launcher in the sandbox with internet, signed in and played a game with it. Until then, people are told that nobody has tried.
- `moveHelp` is one sentence that says where the launcher moves an installed game to another folder. Without it, people are told to look in its settings.
- After a change to a recipe, the next start of the launcher sets up the bottle again, so you can try something else without installing the launcher again.

```swift
let steam = workspace.recipes.launcher("steam")!
let installing = try await workspace.runner.install(
    NewInstallation(name: steam.name, installer: downloaded, sandbox: .withInternet, launcher: steam))
workspace.bottles.launcherProgram(steam, in: bottle)               // nil until it's installed
try await workspace.runner.openLauncher(in: bottle)
let library = try await workspace.bottles.launcherLibrary(steam, in: bottle)   // .games, .folders, .missingFolders
try await workspace.runner.play(library.games[0].id, withLauncherIn: bottle)
try await workspace.runner.quitLauncher(in: bottle)                // false if the launcher can't be asked
```

`launcherStatus(of:recipe:)` puts it all together for a screen: whether it's installed and running, its games and downloads, and which of them run. A game counts as running when a program runs from its folder. `quitGame` ends one game and leaves the launcher running.

The app, `bma launcher` and the MCP tools `install_launcher`, `open_launcher`, `quit_launcher` and `play_game` use these.

A launcher draws its pages with a built-in browser, and that needs help on a Mac. `BottleStore.setLauncherBrowser` chooses between two ways, which `launcher.browser` in `bottle.json` keeps: `one-process`, the default, gives the browser the recipe's `browserArguments`. `separate-process` leaves the browser as it is and needs an engine that lists `cross-process-windows`; on another one, the switches are used after all. It counts from the next time the launcher starts. In MCP, it's `launcher_browser` of `update_bottle`.

The list of games is the launcher's own, read each time from its files. Nothing about them is saved in the bottle's settings.

Games can also be in one of the bottle's folders, such as `D:`. When a disk isn't connected, `missingFolders` says so for each folder of games on it. Its games aren't in the list then, but don't tell anyone that they are gone.

A launcher needs the internet, so `NewInstallation` refuses the sandbox without it. The app, `bma` and the tool start with `.withInternet`: Steam and the EA app work in it. A launcher can't use a folder that a bottle with another sandbox setting uses. Give it a folder of its own, and add it before the installer starts, because the bottle has to be stopped for that.

## Limits of the isolation

- **New bottles use the sandbox**, unless they are made with `--internet` or `--no-sandbox`. It blocks all of the network, apart from single [ports on this Mac](#ports-on-this-mac) that a person opened.
- **The sandbox with internet** (`bma bottle sandbox NAME internet`) is for online games, launchers and installers that download something. Programs still can't reach your other files. They can reach your home network, and send away what is in the bottle and its folders, and what you copy. In `bottle.json` it's `"sandboxInternet": true` next to `"sandbox": true`. An older version of the app refuses to open such a bottle.
- **The sandbox with local connections** (`bma bottle sandbox NAME local`) is for a launcher that starts games offline: the two talk over TCP on this Mac, at ports they choose themselves. Programs also get UDP ports, as on every PC, but can send nothing through them: some crash without one. There's no internet and no home network, and programs can't connect to anything of yours that waits at a port below 49152. But macOS can't tell which computer calls a program that waits, so another one in your home network could connect to one of the bottle's programs. In `bottle.json` it's `"sandboxLocalConnections": true` next to `"sandbox": true`. Needs an engine that lists `offline-answer` (`Engine.saysWhenOffline`): others tell programs that there is internet, and the EA app then stops with an error instead of going offline.
- **Secure connections in the sandbox need a newer Wine.** `Engine.checksCertificatesInSandbox` says whether an engine has it.
- **Without the sandbox, a program can use the internet, and read, change and delete every file you can.** A new bottle has no links to your Documents, Desktop and so on, but Wine's `Z:` drive is the whole Mac.
- **In the sandbox, a program can read its whole folder**, so `bma` refuses to run one that sits directly in your home folder, Downloads or a similar place. It can't write there, only inside the bottle and [the bottle's folders](#folders-as-drives), where it can change everything.
- **The sandbox isn't perfect.** A program can still see which other programs are running, and use the clipboard. `tools/sandbox/sandboxed-wine` lists what's left.
- **A bottle stays in the strict sandbox after its first run with `--sandbox`**, and so do copies of it. The program could have changed the bottle's Windows files, which a normal run would then load. If you trust everything that has run there, change it with `bma bottle sandbox NAME local`, `internet` or `off`. No option of `bma run` does that.
- **All programs in a bottle run with the same access.** Wine's server opens files and connections for all of them, so one could reach more through another. That's why a bottle has to be stopped before it gets more. It also keeps the folders that the first program could open, so a program from another folder outside the bottle is refused until the bottle is stopped (`folderOutOfReach`).
