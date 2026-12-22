// Uses the app as a person would, with invented games, and without showing it.
//
//   swift run --package-path app click-through          every check
//   swift run --package-path app click-through NAME     one check, with all details
//
// Each check gets an app of its own, in its own process. See app/README.md.
import AppKit
import AppSamples
import BrokeMyArmUI
import SwiftUI

setvbuf(stdout, nil, _IOLBF, 0)
let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.first == "--inside" {
    guard let check = Check.all.first(where: { $0.name == arguments.dropFirst().first }) else { exit(64) }
    check.runInside()
} else {
    exit(runAll(arguments))
}

/// Starts this program once for each check.
func runAll(_ names: [String]) -> Int32 {
    let unknown = names.filter { name in !Check.all.contains { $0.name == name } }
    guard unknown.isEmpty else {
        print("There is no check called \(unknown[0]). There are: \(Check.all.map(\.name).joined(separator: ", "))")
        return 64
    }
    var failures = 0
    for check in Check.all where names.isEmpty || names.contains(check.name) {
        let process = Process(), pipe = Pipe()
        process.executableURL = Bundle.main.executableURL
        process.arguments = ["--inside", check.name]
        process.standardOutput = pipe
        process.standardError = names.isEmpty ? FileHandle.nullDevice : FileHandle.standardError
        do { try process.run() } catch { print("FAIL \(check.name): \(error)"); return 1 }
        let killer = DispatchWorkItem { process.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 90, execute: killer)
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        killer.cancel()
        // An app that crashes or quits early has said nothing.
        if process.terminationStatus == 0 && process.terminationReason == .exit && output.contains("passed") {
            print("PASS \(check.name)")
        } else {
            failures += 1
            print("FAIL \(check.name): \(output.isEmpty ? "the app ended with status \(process.terminationStatus)" : output)")
        }
    }
    print(failures == 0 ? "Everything works" : "\(failures) failed")
    return failures == 0 ? 0 : 1
}
