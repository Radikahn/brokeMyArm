import BrokeMyArmCore
import Foundation

extension Tool {
    static let engines = [listEngines, installEngine, removeEngine]

    private static let listEngines = Tool(
        "list_engines", title: "List engines", .reads,
        """
        Lists the installed engines (the software that runs Windows programs) with their size, what they can do and which bottles use them, \
        and the ready-made ones that install_engine can install. Call it when list_library shows no engine, or before removing one.
        """
    ) { call in
        let installed = try await call.workspace.bottles.installedEngines()
        let ready = try? await call.workspace.engineInstaller.available()
        return .fields([
            "installed": .array(installed.map { item in
                let engine = item.engine
                return .fields([
                    "id": .string(engine.id), "name": .name(engine.displayName), "purpose": engine.purpose.map(JSON.string),
                    "runs": .strings(engine.bitness.sorted().map(\.description)),
                    "features": .strings(engine.manifest?.features ?? []), "fixes": .strings(engine.manifest?.fixes ?? []),
                    "size": item.size.map { .string($0.formatted(.byteCount(style: .file))) },
                    "used_by_bottles": .array(item.bottles.map(JSON.name)),
                ])
            }),
            "can_install": .array((ready ?? []).filter { ready in !installed.contains { $0.id == ready.id } }.map { engine in
                [
                    "engine": .string(engine.name), "name": .string(engine.displayName), "purpose": .string(engine.purpose),
                    "recommended": .bool(engine.isRecommended), "download": .string(engine.downloadSize.formatted(.byteCount(style: .file))),
                    "takes": .string(engine.installedSize.formatted(.byteCount(style: .file))),
                ]
            }),
            "own_build": "Our own build from source can do the most, but isn't published: the person builds it with engine/build.sh.",
        ])
    }

    private static let installEngine = Tool(
        "install_engine", title: "Install an engine", .changes,
        """
        Downloads and installs a ready-made engine, 200 to 300 MB. The person is asked first. Use it when no engine is installed; \
        the default is the recommended one. It takes minutes, so follow the job with wait_for_job.
        """,
        parameters: [.text("engine", "The engine from list_engines' can_install. Defaults to the recommended one.")]
    ) { call in
        let wanted = call.text("engine")
        return try await call.job("Install an engine") { job in
            let available = try await call.workspace.engineInstaller.available()
            guard let engine = wanted.map({ name in available.first { $0.name == name || $0.id == name } }) ?? available.first else {
                throw CoreError.engineNotReadyMade(name: wanted ?? "", available: available.map(\.name))
            }
            if call.workspace.engines.all().contains(where: { $0.id == engine.id }) {
                return ["engine": .string(engine.id), "already_installed": true]
            }
            try await job.ask("Download and install \(engine.displayName)?",
                              message: "This downloads \(engine.downloadSize.formatted(.byteCount(style: .file))) from GitHub and winehq.org, and takes \(engine.installedSize.formatted(.byteCount(style: .file))) of disk space.")
            let installed = try await call.workspace.engineInstaller.install(engine.id) { step in
                if case .downloading(let progress) = step {
                    job.report("\(step.message) \(Int(progress.fraction * 100))%")
                } else {
                    job.report(step.message)
                }
            }
            return ["engine": .string(installed.id), "name": .name(installed.displayName), "next": "add_game or install_game can use it now."]
        }
    }

    private static let removeEngine = Tool(
        "remove_engine", title: "Remove an engine", .destroys,
        "Deletes an installed engine to free about 1 GB. Refused while a bottle uses it. The person is asked first.",
        parameters: [.text("engine", "The engine id from list_engines.").required]
    ) { call in
        let engine = try call.workspace.engines.engine(call.required("engine"))
        if let bottles = try call.workspace.bottles.bottlesByEngine()[engine.id] {
            throw CoreError.engineInUse(engine: engine.displayName, bottles: bottles)
        }
        return try await call.job("Remove \(engine.id)", canCancel: false) { job in
            try await job.ask("Remove the engine \(engine.displayName)?", message: "This deletes \(engine.id). Installing it again means downloading or building it again.")
            try await call.workspace.bottles.removeEngine(engine.id)
            return ["removed": .string(engine.id)]
        }
    }
}
