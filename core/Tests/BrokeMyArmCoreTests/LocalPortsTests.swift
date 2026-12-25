@testable import BrokeMyArmCore
import BrokeMyArmTestSupport
import Foundation
@testable import LogWriting
import Testing

/// Ports on this Mac that a bottle's programs may use, and the program that waits there.
struct LocalPortsTests {
    let test: TestWorkspace
    var store: BottleStore { test.bottles }
    var runner: ProgramRunner { test.runner }

    init() throws { test = try TestWorkspace() }

    /// Something that starts like a Mac program.
    private func helper(_ name: String = "relay/relay") throws -> PortHelper {
        PortHelper(program: try test.directory.file(name, Data([0xcf, 0xfa, 0xed, 0xfe]), executable: true).path, arguments: ["--port", "27510", "a b"])
    }

    // MARK: Settings

    @Test func settingsFile() async throws {
        func read(_ ports: String) throws -> LocalPorts? {
            try BottleSettings.read(Data(#"{"version": 1, "name": "A", "ports": \#(ports)}"#.utf8), path: "x").ports
        }
        #expect(try read(#"{"udp": [27510, 1024]}"#)?.toolArguments == ["--udp-port", "27510", "--udp-port", "1024"])
        #expect(try read(#"{"udp": [65535], "helper": {"program": "/x/y", "arguments": ["z"]}}"#) == LocalPorts(udp: [65535], helper: PortHelper(program: "/x/y", arguments: ["z"])))
        for wrong in ["[27510]", #"{"udp": []}"#, #"{"udp": [53]}"#, #"{"udp": [65536]}"#, #"{"udp": [-1]}"#, #"{"udp": ["27510"]}"#, #"{"helper": {"program": "/x/y", "arguments": []}}"#,
                      #"{"udp": [27510], "helper": {"program": "y", "arguments": []}}"#, #"{"udp": [27510], "helper": {"program": "/x/../y", "arguments": []}}"#,
                      #"{"udp": [27510], "helper": {"program": "/x\ny", "arguments": []}}"#, #"{"udp": [27510], "helper": {"program": "/x", "arguments": ["\u0000"]}}"#] {
            #expect(throws: CoreError.self, "\(wrong)") { try read(wrong) }
        }

        // Without the key when there are none, so that an older app still opens the bottle.
        let bottle = try await store.create(name: "A")
        func keys() throws -> [String] { try #require(JSONSerialization.jsonObject(with: Data(contentsOf: bottle.paths.settings)) as? [String: Any]).keys.sorted() }
        let before = try keys()
        #expect(try await store.setPorts(bottle.id, LocalPorts(udp: [27511, 27510, 27511])).settings.ports?.udp == [27510, 27511])
        #expect(try keys() == (before + ["ports"]).sorted())
        #expect(try await store.setPorts(bottle.id, nil).settings.ports == nil)
        #expect(try keys() == before)
    }

    @Test func aChangeReplacesEverythingAndNeedsAStoppedBottle() async throws {
        let bottle = try await store.create(name: "A"), helper = try helper()
        try FileManager.default.createSymbolicLink(atPath: test.directory.path("shortcut").path, withDestinationPath: helper.program)
        let ports = LocalPorts(udp: [27510], helper: helper)
        // The place that the link leads to is what counts.
        #expect(try await store.setPorts(bottle.id, LocalPorts(udp: [27510], helper: PortHelper(program: test.directory.path("shortcut").path, arguments: helper.arguments))).settings.ports == ports)

        _ = try await runner.launch(LaunchRequest(program: test.program()), in: bottle.id)
        await #expect(throws: CoreError.bottleRunning(name: "A", action: "change the ports of")) { try await store.setPorts(bottle.id, nil) }
        try await store.setPorts(bottle.id, ports)
        #expect(try store.bottle(bottle.id).settings.ports == ports)
        try await runner.stop(bottle.id)
        #expect(try await store.setPorts(bottle.id, LocalPorts(udp: [27512])).settings.ports == LocalPorts(udp: [27512]))
    }

    @Test func snapshotsLeaveThem() async throws {
        let bottle = try await store.create(name: "A")
        try await store.setPorts(bottle.id, LocalPorts(udp: [27510], helper: helper()))
        let snapshot = try await store.takeSnapshot(of: bottle.id, name: "x")
        // What someone closed since then stays closed.
        try await store.setPorts(bottle.id, nil)
        _ = try await store.goBack(to: snapshot.id, in: bottle.id)
        #expect(try store.bottle(bottle.id).settings.ports == nil)
    }

    // MARK: Which programs

    @Test func whatCantBeAHelper() async throws {
        let bottle = try await store.create(name: "A"), other = try await store.create(name: "B")
        #expect(store.problem(with: PortHelper(program: "/usr/bin/true")) == nil)
        #expect(store.problem(with: try helper()) == nil)
        let script = try test.directory.file("relay/script", Data("#!/bin/sh\n".utf8), executable: true), document = try test.directory.file("relay/document", Data([0xcf, 0xfa, 0xed, 0xfe]))
        try FileManager.default.createSymbolicLink(atPath: test.directory.path("relay/link").path, withDestinationPath: "relay")
        try FileManager.default.createDirectory(at: test.directory.path("disk/Games"), withIntermediateDirectories: true)
        try await store.addFolder(test.directory.path("disk/Games"), to: other.id)
        let refused = [test.directory.path("relay/nothing"), script, document, test.directory.path("relay/link"), test.directory.path("relay"),
                       URL(filePath: try helper("bottles/\(bottle.id)/data/relay").program), URL(filePath: try helper("bottles/relay").program),
                       // In a drive, and in a folder that holds one.
                       URL(filePath: try helper("disk/Games/relay/relay").program), URL(filePath: try helper("disk/relay").program)]
        for program in refused { #expect(store.problem(with: PortHelper(program: program.path)) != nil, "\(program.path)") }
        for program in refused where program.lastPathComponent != "link" {
            await #expect(throws: CoreError.self, "\(program.path)") { try await store.setPorts(bottle.id, LocalPorts(udp: [27510], helper: PortHelper(program: program.path))) }
        }
        #expect(try store.bottle(bottle.id).settings.ports == nil)
    }

    @Test func aHelperNeedsAFolderOfItsOwn() {
        let home = test.directory.path("me").path, personal = PersonalFolders(home: test.directory.path("me"))
        try? FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        for folder in ["", "/Library/Application Support/Relay", "/Projects/relay/target/release"] { #expect(personal.isTooBroadForHelper(URL(filePath: home + folder)) == folder.isEmpty, "\(folder)") }
        for folder in [home + "/Library", home + "/Library/Application Support", home + "/Documents", "/Applications", "/private/tmp", "/Volumes/Disk", "/"] {
            #expect(personal.isTooBroadForHelper(URL(filePath: folder)), "\(folder)")
        }
    }

    /// Otherwise a Windows program could put another program in its place.
    @Test func itsFolderCantBecomeADrive() async throws {
        let bottle = try await store.create(name: "A"), other = try await store.create(name: "B", sandbox: .off)
        try FileManager.default.createDirectory(at: test.directory.path("disk/relay/sub"), withIntermediateDirectories: true)
        try await store.setPorts(bottle.id, LocalPorts(udp: [27510], helper: helper("disk/relay/relay")))
        for folder in ["disk", "disk/relay", "disk/relay/sub"] {
            for id in [bottle.id, other.id] { await #expect(throws: CoreError.self, "\(folder)") { try await store.addFolder(test.directory.path(folder), to: id) } }
        }
        try await store.setPorts(bottle.id, LocalPorts(udp: [27510]))
        try await store.addFolder(test.directory.path("disk/relay"), to: other.id)
    }

    // MARK: Starting

    @Test(arguments: SandboxLevel.allCases)
    func theSandboxGetsThePorts(_ level: SandboxLevel) async throws {
        let bottle = try await store.create(name: "A", sandbox: level), helper = try helper(), program = try test.program()
        #expect(try runner.plan(LaunchRequest(program: program), in: bottle.id).process.helper == nil)
        try await store.setPorts(bottle.id, LocalPorts(udp: [27511, 27510], helper: helper))
        let running = try await runner.launch(LaunchRequest(program: program, arguments: ["--udp-port"]), in: bottle.id), process = running.plan.process
        let options = process.arguments.prefix { $0 != "--" }, wanted = ["--udp-port", "27510", "--udp-port", "27511"]
        // Without the sandbox, programs reach every port anyway.
        #expect(options.filter { wanted.contains($0) } == (level.isSandboxed ? wanted : ["--udp-port"]))
        // The helper has a sandbox of its own, whatever the bottle has.
        #expect(process.helper == .init(name: "relay", command: [test.directory.path("sandboxed-helper").path] + wanted + ["--", helper.program] + helper.arguments))
        #expect(test.wine.state.withLock { $0.specs.last?.helper } == process.helper)
        let header = try String(contentsOf: running.log.url, encoding: .utf8)
        #expect(header.contains("# Ports on this Mac: UDP 27510, 27511\n") && header.contains("-- \(helper.program) --port 27510 \"a b\"\n"))
    }

    @Test func aGameStartsWithoutItsHelper() async throws {
        let bottle = try await store.create(name: "A"), helper = try helper()
        try await store.setPorts(bottle.id, LocalPorts(udp: [27510], helper: helper))
        try FileManager.default.removeItem(atPath: helper.program)
        let plan = try await runner.launch(LaunchRequest(program: test.program()), in: bottle.id).plan
        #expect(plan.process.helper == nil && plan.process.arguments.contains("27510"))
        #expect(plan.notes.contains("\(helper.program) doesn't run beside it: there is no such file."))
    }

    // MARK: Beside a program

    /// Runs a shell command, and another one beside it as its helper. Returns the lines of
    /// the log, which the first one finds at `$LOG`: its `see` waits until they have a text.
    private func run(_ helper: String, beside program: String, shell: String = "/bin/sh", folder: String = "logs") async throws -> [String] {
        let log = try test.directory.file("\(folder)/\(UUID()).log")
        var spec = ProcessSpec(executable: URL(filePath: "/bin/sh"), arguments: ["-c", #"see() { until grep -qF "$1" "$LOG"; do sleep 0.05; done; }; "# + program],
                               environment: ["LOG": log.path], workingDirectory: test.directory.url, log: log)
        spec.helper = .init(name: "relay", command: [shell, "-c", helper, "x", test.directory.url.path])
        #expect(try await SystemProcessLauncher().launch(spec).waitForExit() == .exited(0))
        // Whoever writes the log holds a lock on it until the last line is in there.
        let file = open(log.path, O_RDONLY | O_CLOEXEC)
        defer { close(file) }
        for _ in 0..<600 where flock(file, LOCK_EX | LOCK_NB) != 0 { try await Task.sleep(for: .milliseconds(50)) }
        return try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map { String($0.dropFirst(24)) }
    }

    @Test func itRunsAsLongAsTheProgram() async throws {
        let lines = try await run("echo ready; echo problem >&2; cat; printf 'last words'", beside: "see problem; echo 'from the game'; see game")
        #expect(lines == ["[relay] ready", "[relay] problem", "[] from the game", "[relay] last words"])
    }

    @Test func itGetsNothingOfOurs() async throws {
        let lines = try await run("ls /dev/fd | tr '\\n' ' '; echo; env | grep -vc '^\\(PWD\\|SHLVL\\|_\\)='; ps -o pgid= -p $$ | grep -c $$; echo end; cat", beside: "see end")
        // Only its input and output, and two that `ls` opens. No variables, and a group of its own.
        #expect(lines == ["[relay] 0 1 2 3 4 ", "[relay] 0", "[relay] 1", "[relay] end"])
        // `bma-log` ignores the first two, and the thread that starts it blocks all three.
        for signal in [SIGHUP, SIGINT, SIGTERM] {
            #expect(try await run("kill -\(signal) $$; echo ignored", beside: "see ')'").first?.hasPrefix("[] (relay has ended, because of signal \(signal).") == true)
        }
    }

    @Test func oneThatEndsEarly() async throws {
        #expect(try await run("echo 'the port is taken'; exit 2", beside: "see 'has ended'; echo x")
            == ["[relay] the port is taken", "[] (relay has ended, with code 2. What needs it won't work until the next start)", "[] x"])
        #expect(try await run("kill -9 $$", beside: "see 'has ended'") == ["[] (relay has ended, because of signal 9. What needs it won't work until the next start)"])
        #expect(try await run("", beside: "see start; echo x", shell: "/nothing") == ["[] (relay couldn't start: No such file or directory)", "[] x"])
    }

    @Test func oneThatDoesntEnd() async throws {
        let stopped = "[] (relay is still running, so it's stopped now)"
        #expect(try await run("trap 'echo asked; exit' TERM; echo ready; while :; do sleep 0.1; done", beside: "see ready") == ["[relay] ready", stopped, "[relay] asked"])
        #expect(try await run("trap '' TERM; echo ready; exec sleep 60", beside: "see ready") == ["[relay] ready", stopped])
    }

    /// The helper of the first program in a bottle serves the others too. Only when that has
    /// ended can another one start, because two can't wait at one port.
    @Test func oneAtATimeInABottle() async throws {
        let order = test.directory.path("order")
        async let first = run(#"echo first; echo first >> "$1/order"; cat; sleep 0.3; echo done >> "$1/order""#, beside: "until [ -e go ]; do sleep 0.05; done")
        while !FileManager.default.fileExists(atPath: order.path) { try await Task.sleep(for: .milliseconds(50)) }
        #expect(try await run("echo another", beside: "echo x; see x") == ["[] x"])
        #expect(try await run("echo elsewhere", beside: "see elsewhere", folder: "other").first == "[relay] elsewhere")
        async let second = run(#"echo second >> "$1/order"; echo second"#, beside: "touch go; see second")
        #expect(try await first == ["[relay] first"])
        #expect(try await second.first == "[relay] second")
        #expect(try String(contentsOf: order, encoding: .utf8) == "first\ndone\nsecond\n")
    }

    @Test func itsLinesGoBetweenThoseOfTheGame() {
        var formatter = LogFormatter(hidesModules: true), output: [UInt8] = []
        Data("half a ".utf8).withUnsafeBytes { formatter.format($0, time: 0, into: &output) }
        formatter.add(Array("one\r\n\ntwo\n".utf8) + [UInt8](repeating: 0x78, count: LogFormatter.longestLine + 1), from: "a]b", time: 0, into: &output)
        Data("line\n".utf8).withUnsafeBytes { formatter.format($0, time: 0, into: &output) }
        let lines = String(decoding: output, as: UTF8.self).split(separator: "\n").map { String($0.dropFirst(24)) }
        #expect(lines.map { $0.prefix(12) } == ["[] half a ", "[a_b] one", "[a_b] two", "[a_b] xxxxxx", "[a_b] x", "[] line"])
    }
}
