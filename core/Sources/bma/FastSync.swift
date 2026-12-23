import ArgumentParser
import BrokeMyArmCore

extension BottleCommand {
    struct FastSync: AsyncParsableCommand {
        enum Setting: String, ExpressibleByArgument, CaseIterable { case on, off }

        static let configuration = CommandConfiguration(
            commandName: "fast-sync", abstract: "Turn fast sync on or off for a bottle.",
            discussion: """
                With fast sync, which is on unless you turn it off, threads of Windows programs wait for each other without \
                asking Wine's server each time. Turn it off if a program hangs. It needs an engine that has it.
                """)
        @Argument(help: "The bottle's name.") var bottle: String
        @Argument(help: "on or off.") var setting: Setting

        func run() async throws {
            let bottle = try workspace.bottles.bottle(named: bottle)
            guard try workspace.engines.engine(bottle.settings.engine).hasFastSync else { throw ValidationError(Engine.noFastSync) }
            _ = try await workspace.bottles.updateSettings(bottle.id) { $0.usesFastSync = setting == .on }
            print("\"\(bottle.name)\": fast sync is \(setting.rawValue)")
            if workspace.bottles.activity(bottle.id).isRunning { printError(BottleSettings.fastSyncNextStart) }
        }
    }
}
