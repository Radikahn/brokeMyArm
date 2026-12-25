import Foundation

/// One subject of the help. The app shows it and `bma mcp` tells it to assistants.
public struct HelpTopic: Identifiable, Hashable, Sendable {
    /// Where the button under a topic goes.
    public enum Destination: Hashable, Sendable {
        case addGame, installLauncher, bottles, storage, logs, engines, assistants, updates
    }

    public let id: String
    public let title: String
    /// Two to five short sentences in Markdown. What is bold is the name of something
    /// in the app, exactly as it's written there: a test looks for it in the source.
    public let text: String
    /// Other words that people may search for.
    let keywords: String
    public let destination: Destination?

    init(_ id: String, _ title: String, _ text: String, keywords: String, destination: Destination? = nil) {
        (self.id, self.title, self.text, self.keywords, self.destination) = (id, title, text, keywords, destination)
    }

    /// Only what works today. What is planned is in docs/PLAN.md.
    public static let all = [
        HelpTopic("add-game", "Add a game", """
            Press **+**, or drop the game's folder or its .exe on the window. BrokeMyArm copies the game into a bottle, \
            which is a small Windows of its own, and leaves the original alone. An installer works too: follow its steps, then choose which program is the game.

            Under **Files**, you can also keep the game in a folder that you choose, or play it where it is.
            """, keywords: "new install installer setup exe msi import open bottle copy disk drive start", destination: .addGame),
        HelpTopic("install-launcher", "Launchers and other disks", """
            Choose **Install a Launcher…** in the File menu. It opens the official page, where you download the installer yourself.

            For games on another disk, choose **In a folder on this Mac** and then the folder. The launcher sees it as drive D:, \
            so choose that drive when it asks where to install a game. If its window stays black, its page offers **Try the Second Way**.
            """, keywords: "steam ea epic gog galaxy ubisoft battle.net store external drive black empty window library", destination: .installLauncher),
        HelpTopic("game-does-not-start", "The game doesn't start", """
            If a game stops by itself, its page says what probably went wrong and what to try. Some engines crash 32-bit games at random, \
            so play it again first, then choose another **Engine** under **Advanced**.

            If a DLL is missing, the game's folder often has an installer for it: start that with **Run Another Program** in the ⋯ menu. \
            Games with kernel anti-cheat don't work. If a game hangs, try turning **Fast sync** off under **Advanced**, where the engine has that switch.

            If a 64-bit game says that the processor isn't supported or has no AVX, add the environment variable ROSETTA_ADVERTISE_AVX with the value 1 under **Advanced**.
            """, keywords: "crash crashes quits closes error avx avx2 cpu processor unsupported dll missing broken nothing happens launch redist visual c++ engine wine hang hangs stuck frozen fast sync", destination: .logs),
        HelpTopic("window", "Window and full screen", """
            Choose the **Window size** on the game's page, and set the same resolution in the game's own settings. \
            For a launcher's game, click the window symbol next to it on the launcher's page.

            If the engine can do it, you can drag the window to any size, press its green button for full screen, or choose under **Starts as** how the game opens. \
            Otherwise, a note there says so and offers another engine if you have one that can.
            """, keywords: "fullscreen resolution size resize bigger small scale stretch display screen monitor engine", destination: .engines),
        HelpTopic("slow", "My game is slow", """
            Click **Measure Speed** on the game's page and play as usual. Afterwards, **How it ran** says what held the game back and what to try; \
            a launcher's game has a small gauge next to it for the same.

            If a game can't keep up with your display all the time, a **Frame rate limit** that it can hold, such as 30 or 60, makes its frames come evenly. \
            Otherwise, try a lower resolution in the game's own settings, quit other busy programs, and check that **Log detail** under **Advanced** is Normal. \
            Measuring and the limit work in games that DXMT draws.
            """, keywords: "performance speed slow lag stutter stuttering choppy jerky freeze freezes hitch fps frame rate frames per second hud overlay limit cap measure hot fan"),
        HelpTopic("graphics", "The picture is wrong", """
            Click **Graphics method** on the game's page to see every method, and why it fits the game or can't be used. \
            Automatic is right for almost every game. If the picture is wrong, try another method, then another **Engine** under **Advanced**.

            **Show frame rate** puts Metal's overlay on a game that DXMT draws. Changes apply when the game starts next.
            """, keywords: "directx d3d dxmt dxvk d3dmetal opengl black screen flicker colors display glitch"),
        HelpTopic("mods", "Mods", """
            Quit the game, open its folder with **Show in Finder** in the ⋯ menu, and put the mod's files where its instructions say. Keep a copy of every file that you replace. Or first choose **Snapshots…** in the ⋯ menu and take one, so that you can go back to how it was before the mod.

            If the mod has a DLL that Windows has too, such as dinput8, add its name under **Advanced**, so that the game loads the mod's. \
            Start the mod's own tools with **Run Another Program** in the ⋯ menu.
            """, keywords: "mod modding asi loader dll override dinput8 texture patch plugin trainer"),
        HelpTopic("access", "What programs can reach", """
            Choose one of these under **Access** on the game's page. It counts for everything in the game's bottle, so give more only if you trust every program there.

            \(SandboxLevel.allCases.map { "**\($0.name):** \($0.reach)" }.joined(separator: "\n\n"))

            A mod for playing together can have a small Mac program beside the game, which passes on what the game sends. Then the page shows it under **On This Mac**, where you can turn it off.
            """, keywords: "sandbox safe safety security internet network online multiplayer port udp relay helper files folders privacy virus permission bottle"),
        HelpTopic("logs", "Logs", """
            A log has the messages of the game and of Wine, which runs it. Choose **Show Logs** in the ⋯ menu for one game, or **All Logs** in the Game menu. \
            You can show only the errors, search, copy and save.

            If a log says too little, set **Log detail** under **Advanced** to Detailed and play again. Set it back afterwards, because it can slow games down a lot.
            """, keywords: "log error warning message report copy save find problem debug wine", destination: .logs),
        HelpTopic("storage", "Storage and moving games", """
            **Storage** shows what takes space on each disk, the largest first. To move a game to another folder or disk, quit it and choose **Move…** on its page. \
            Before anything moves, you see how much space it takes and what happens to the old folder.

            A launcher moves its own games, in its own settings.
            """, keywords: "disk space full free external drive ssd delete large size move moving folder", destination: .storage),
        HelpTopic("saved-games", "Saved games", """
            Saved games stay in the game's bottle, unless the game keeps them in its own folder. Moving a game or changing its engine keeps them. A snapshot (**Snapshots…** in the ⋯ menu of a game) keeps them as they are now, so that you can go back.

            Removing a game deletes them if the game has a bottle of its own; the question says so first. \
            On the Bottles page, open a bottle and choose **Duplicate…** to copy all that is inside it.
            """, keywords: "save saves progress backup back up lost profile settings delete remove copy", destination: .bottles),
        HelpTopic("update", "Keep BrokeMyArm up to date", """
            BrokeMyArm looks for a new version by itself and says so in one line under your games. To look now, choose **Check for Updates…** in the BrokeMyArm menu. \
            It shows what the new version brings, and nothing is installed until you press **Update**.

            The new version is built on this Mac, which takes a few minutes. Then BrokeMyArm opens again, with your games and saves as they were. \
            Quit games first. If the new version doesn't start, the old one comes back by itself. An assistant can do this too.
            """, keywords: "update upgrade version latest release newer download install", destination: .updates),
        HelpTopic("assistants", "Let Claude do it", """
            An assistant such as Claude can add, play, change and fix your games. In Settings, open **Assistants**, choose yours and copy the text to where it says.

            Then ask in your own words, for example: “Why does my game close after the menu?” It asks you before anything risky, unless you turn that off.
            """, keywords: "ai claude code cursor codex vs chatgpt mcp automatic help connect assistant", destination: .assistants),
    ]

    /// The topics with every word of the search, those with all of them in the title first.
    public static func search(_ text: String) -> [HelpTopic] {
        let words = text.split(whereSeparator: \.isWhitespace)
        func has(_ place: String) -> Bool { words.allSatisfy { place.localizedStandardContains($0) } }
        let found = all.filter { has("\($0.title) \($0.text) \($0.keywords)") }
        return found.filter { has($0.title) } + found.filter { !has($0.title) }
    }
}
