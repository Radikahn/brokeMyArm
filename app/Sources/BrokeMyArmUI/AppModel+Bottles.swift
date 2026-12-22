import BrokeMyArmCore
import Foundation

/// A bottle without a game in it yet.
public struct NewBottle: Hashable, Sendable {
    public var name: String
    /// Nil means the default engine.
    public var engine: String?
    public var sandbox: SandboxLevel

    public init(name: String, engine: String? = nil, sandbox: SandboxLevel = .on) {
        self.name = name
        self.engine = engine
        self.sandbox = sandbox
    }
}

/// What the Bottles page does.
extension AppModel {
    public func create(_ new: NewBottle) { add(Addition(work: .bottle(new), icon: nil)) }

    /// The bottle has to be stopped.
    public func duplicate(_ bottle: Bottle, as name: String) { add(Addition(work: .duplicate(bottle.id, name: name), icon: nil)) }

    public func rename(_ id: Bottle.ID, to name: String) async {
        await finishSaving()
        do {
            _ = try await workspace.bottles.rename(id, to: name)
        } catch {
            show(error, title: "The bottle couldn't be renamed")
        }
        await refresh()
    }

    /// Deletes a bottle with everything in it, damaged or not. Ask the person first.
    public func deleteBottle(_ id: Bottle.ID) async {
        if refusesWhileMoving(id) { return }
        if installation(id) != nil { return await cancelInstallation(id) }
        await finishSaving()
        do {
            try await workspace.bottles.delete(id)
        } catch {
            show(error, title: "The bottle couldn't be deleted")
        }
        await refresh()
    }

    /// Why a bottle can't be called this, or nil if it can.
    public func nameProblem(_ name: String, for id: Bottle.ID? = nil) -> String? {
        do {
            try BottleSettings.validateName(name)
        } catch {
            return (error as? CoreError)?.description ?? error.localizedDescription
        }
        return isTaken(name, except: id) ? CoreError.bottleNameTaken(name: name).description : nil
    }

    /// The name, or the name with a number after it if a bottle has it already.
    public func freeName(_ wanted: String) -> String {
        var name = wanted, number = 2
        while isTaken(name) {
            name = "\(wanted) \(number)"
            number += 1
        }
        return name
    }

    private func isTaken(_ name: String, except id: Bottle.ID? = nil) -> Bool {
        bottles.contains { $0.id != id && $0.name.compare(name, options: .caseInsensitive) == .orderedSame }
    }
}

extension Addition {
    /// Whether it makes a bottle without adding a game.
    var isBottle: Bool {
        switch work {
        case .bottle, .duplicate: true
        case .copy, .install: false
        }
    }
}
