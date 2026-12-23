import AppSamples
import BrokeMyArmCore

/// How fast a game ran, and measuring it again.
let speedChecks = [
    Check(name: "speed", prepare: { samples in
        let ref = try await samples.addAll()[1]
        try await samples.measure(.game(ref.game), in: ref.bottle)
        samples.model.selection = .game(ref)
    }) { app in
        let name = try app.main { try require(app.model.selectedGame?.name, "a game") }
        try app.see("39.9 frames a second, 2 short freezes")
        try app.press("How it ran")
        try app.see("The graphics chip held it back")
        try app.see("It froze 2 times")
        try app.checkLabels("how a game ran")
        try app.press("Measure Speed")
        try app.see("\(name) is measured the next time you press Play")
        try app.seeNo("Measure again")
        try app.press("Don't measure \(name)")
        try app.see("Measure again")
    },
]
