import BrokeMyArmCore
import Foundation
import Testing
@testable import BrokeMyArmMCP

struct PortToolTests {
    private func ports(_ test: TestServer) throws -> LocalPorts? { try test.store.bottle(test.ref.bottle).settings.ports }

    /// Something that starts like a Mac program.
    private func helper(_ test: TestServer, _ content: [UInt8] = []) throws -> String {
        try test.test.directory.file("relay/relay", Data([0xcf, 0xfa, 0xed, 0xfe] + content), executable: true).path
    }

    @Test func openingAsksThePerson() async throws {
        let test = try await TestServer(), helper = try helper(test)
        let call: JSON = ["bottle": "Tiny Orbit", "ports": [27511, 27510], "helper": .string(helper), "helper_arguments": ["--servers", "my list"]]
        async let answer = test.call("set_ports", call)
        let question = try await test.person(says: true)
        #expect(question.message.contains("UDP ports 27510, 27511 on this Mac") && question.message.contains("\(helper) --servers \"my list\"\n") && question.message.contains("home network"), "\(question.message)")
        let shown: JSON = ["udp": [27510, 27511], "helper": .string(helper), "helper_arguments": ["--servers", "my list"]]
        #expect(try await answer["result"]?["ports"] == shown)
        #expect(try ports(test) == LocalPorts(udp: [27510, 27511], helper: PortHelper(program: helper, arguments: ["--servers", "my list"])))
        #expect(try await test.call("get_bottle", ["bottle": "Tiny Orbit"])["ports"] == shown)
        // Again, there is nothing to ask.
        #expect(try await test.call("set_ports", call)["note"] == "It was already so.")
        try FileManager.default.removeItem(atPath: helper)
        #expect(try await test.call("get_bottle", ["bottle": "Tiny Orbit"])["ports"]?["helper_problem"] == "there is no such file")
    }

    @Test func noMeansNo() async throws {
        let test = try await TestServer()
        async let message = test.error("set_ports", ["bottle": "Tiny Orbit", "ports": [27510]])
        _ = try await test.person(says: false)
        #expect(try await message.contains("said no"))
        #expect(try ports(test) == nil)
        #expect(try await test.call("get_bottle", ["bottle": "Tiny Orbit"])["ports"] == nil)
    }

    @Test func onlyMoreIsAsked() async throws {
        let test = try await TestServer(), helper = PortHelper(program: try helper(test), arguments: ["a"])
        try await test.store.setPorts(test.ref.bottle, LocalPorts(udp: [27510, 27511], helper: helper))
        func set(_ numbers: [Int], _ arguments: [String]? = nil) -> JSON {
            .fields(["bottle": "Tiny Orbit", "ports": .array(numbers.map(JSON.int)), "helper": arguments.map { _ in .string(helper.program) }, "helper_arguments": arguments.map(JSON.strings)])
        }
        _ = try await test.call("set_ports", set([27510], ["a"]))
        #expect(try ports(test) == LocalPorts(udp: [27510], helper: helper))
        for more in [set([27510, 27511], ["a"]), set([27510], ["b"]), set([27512])] {
            async let message = test.error("set_ports", more)
            _ = try await test.person(says: false)
            #expect(try await message.contains("said no"))
        }
        _ = try await test.call("set_ports", set([27510]))
        #expect(try ports(test) == LocalPorts(udp: [27510]))
        #expect(try await test.call("set_ports", set([]))["result"]?["ports"] == "none")
        #expect(try ports(test) == nil && test.assistants.pending().isEmpty)
    }

    @Test func whatCantBeDoneIsNotAsked() async throws {
        let test = try await TestServer(), helper = JSON.string(try helper(test))
        let script = JSON.string(try test.test.directory.file("relay/script", Data("#!/bin/sh\n".utf8), executable: true).path)
        let inside = JSON.string(try test.test.directory.file("bottles/\(test.ref.bottle)/data/relay", Data([0xcf, 0xfa, 0xed, 0xfe]), executable: true).path)
        for (arguments, reason) in [
            (["ports": [53]], "from 1024 to 65535"), (["ports": ["27510"]], "whole numbers"), (["ports": 27510], "list"), ([:], "needs \"ports\""),
            (["ports": [], "helper": helper], "needs a port"), (["ports": [27510], "helper_arguments": ["a"]], "\"helper\" too"),
            (["ports": [27510], "helper": "relay"], "full path"), (["ports": [27510], "helper": "/nothing/relay"], "no file"),
            (["ports": [27510], "helper": script], "A script doesn't work"), (["ports": [27510], "helper": inside], "Windows programs can change"),
        ] as [([String: JSON], String)] {
            let message = try await test.error("set_ports", .object(arguments.merging(["bottle": "Tiny Orbit"]) { $1 }))
            #expect(message.contains(reason), "\(message)")
        }
        #expect(try ports(test) == nil && test.assistants.pending().isEmpty)
    }

    @Test func aHelperThatChangedDoesntCount() async throws {
        let test = try await TestServer(), helper = try helper(test)
        async let answer = test.error("set_ports", ["bottle": "Tiny Orbit", "ports": [27510], "helper": .string(helper)])
        while test.assistants.pending().isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        _ = try self.helper(test, [1])
        _ = try await test.person(says: true)
        #expect(try await answer.contains("changed while the person was asked"))
        #expect(try ports(test) == nil)
    }
}
