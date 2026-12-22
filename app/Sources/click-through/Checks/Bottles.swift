import AppSamples
import BrokeMyArmCore

/// The Bottles page.
let bottleChecks = [
    Check(name: "bottles-empty") { app in
        try app.key("1")
        try app.see("No bottles yet")
        try app.checkLabels("the empty Bottles page")
        try app.press("New Bottle…")
        try app.checkLabels("the sheet for a new bottle")
        try app.type("", into: "Name")
        try app.isDisabled("Create")
        try app.type("Tools", into: "Name")
        try app.press("Create")
        try app.expect("a bottle") { app.model.bottles.map(\.name) == ["Tools"] }
        try app.see("Empty")
        try app.press("Details of Tools")
        try app.see("Access")
    },
    Check(name: "bottles", prepare: { samples in
        _ = try await samples.addAll()
        try samples.damage()
        await samples.model.refresh()
    }) { app in
        try app.see("One bottle can't be used")
        try app.press("Show Bottles")
        try app.see("5 bottles")
        try app.checkLabels("the Bottles page")
        try app.seeNo("Access")
        try app.rightClick("Details of Tiny Orbit", choose: "Rename…")
        try app.press("Cancel")
        try app.press("Details of Tiny Orbit")
        try app.see("Access")
        try app.checkLabels("the details of a bottle")
        try app.press("Rename Tiny Orbit")
        try app.checkLabels("the sheet for a bottle's name")
        try app.type("night signal", into: "Name")
        try app.isDisabled("Rename")
        try app.type("Orbiter", into: "Name")
        try app.key("\r", [])
        try app.press("Duplicate Orbiter")
        try app.press("Duplicate")
        try app.see("Orbiter copy")
        try app.press("Details of Orbiter")
        try app.press("Delete Orbiter")
        try app.see("This deletes Tiny Orbit, with its files")
        try app.press("Cancel")
        try app.press("Delete Orbiter")
        try app.press("Delete Bottle")
        try app.expect("only the copy") { app.model.bottles.map(\.name).filter { $0.hasPrefix("Orbiter") } == ["Orbiter copy"] }
        try app.press("Show in Finder")
        try app.expectInFinder("bottle.json")
        try app.press("Delete the damaged bottle")
        try app.press("Delete Bottle")
        try app.expect("no damaged bottle") { app.model.damaged.isEmpty }
        try app.press("Details of Night Signal")
        try app.press("Night Signal")
        try app.title("Night Signal")
        try app.press("Play Night Signal")
        try app.key("1")
        try app.press("Details of Night Signal")
        try app.isDisabled("Delete Night Signal")
        try app.press("Stop everything in Night Signal")
        try app.press("Stop")
        try app.expect("everything stopped") { !app.model.bottles.contains { app.model.isBottleRunning($0.id) } }
    },
]
