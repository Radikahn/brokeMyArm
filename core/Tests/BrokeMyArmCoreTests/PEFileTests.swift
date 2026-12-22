import Foundation
import Testing
@testable import BrokeMyArmCore
import BrokeMyArmTestSupport

struct PEFileTests {
    @Test(arguments: [false, true])
    func readsBitnessAndImports(is64: Bool) throws {
        let data = PEBuilder(is64: is64, imports: ["KERNEL32.dll", "d3d11.dll"], delayedImports: ["D3D9.DLL"]).build()
        let file = try PEFile(data: data)
        #expect(file.bitness == (is64 ? .bits64 : .bits32))
        #expect(file.imports == ["kernel32.dll", "d3d11.dll"])
        #expect(file.delayedImports == ["d3d9.dll"])
        #expect(file.importProblem == nil)
        #expect(!file.isDotNet)
    }

    @Test func readsDelayedImportsWithAbsoluteAddresses() throws {
        let file = try PEFile(data: PEBuilder(delayedImports: ["ddraw.dll"], absoluteDelayedAddresses: true).build())
        #expect(file.delayedImports == ["ddraw.dll"])
    }

    @Test func programWithoutImportsIsFine() throws {
        let file = try PEFile(data: PEBuilder().build())
        #expect(file.imports.isEmpty)
        #expect(file.importProblem == nil)
    }

    @Test(arguments: [(UInt32(1), Bitness.bits64), (3, .bits32), (0x20003, .bits32), (0, .bits32)])
    func dotNetFlagsDecideBitness(flags: UInt32, expected: Bitness) throws {
        let file = try PEFile(data: PEBuilder(imports: ["mscoree.dll"], dotNetFlags: flags).build())
        #expect(file.isDotNet)
        #expect(file.bitness == expected)
    }

    @Test func rejectsOtherFiles() {
        func error(_ data: Data) -> CoreError? {
            do { _ = try PEFile(data: data); return nil } catch { return error as? CoreError }
        }
        guard case .notAWindowsProgram = error(Data()) else { Issue.record("empty"); return }
        guard case .notAWindowsProgram = error(Data("#!/bin/sh\n".utf8)) else { Issue.record("script"); return }
        guard case .notAWindowsProgram = error(PEBuilder(characteristics: 0x2102).build()) else { Issue.record("DLL"); return }
        guard case .unsupportedProgram = error(PEBuilder(is64: true, machine: 0xaa64).build()) else { Issue.record("ARM64"); return }
        guard case .damagedProgram = error(PEBuilder(is64: true, machine: 0x14c).build()) else { Issue.record("contradiction"); return }
        var windows3 = PEBuilder().build()
        windows3.replaceSubrange(PEBuilder.peOffset..<PEBuilder.peOffset + 2, with: Data("NE".utf8))
        guard case .unsupportedProgram = error(windows3) else { Issue.record("16-bit"); return }
    }

    @Test func readsFromDisk() throws {
        let directory = TemporaryDirectory()
        let file = try directory.file("a.exe", PEBuilder(imports: ["d3d8.dll"]).build())
        #expect(try PEFile(contentsOf: file).imports == ["d3d8.dll"])
        #expect(throws: CoreError.fileNotFound(path: directory.path("b.exe").path)) { try PEFile(contentsOf: directory.path("b.exe")) }
        #expect(throws: CoreError.self) { try PEFile(contentsOf: directory.url) }
        mkfifo(directory.path("pipe").path, 0o600)
        #expect(throws: CoreError.self) { try PEFile(contentsOf: directory.path("pipe")) }
    }

    // The next tests pass if nothing crashes, hangs or throws something unexpected.

    private func parse(_ data: Data) {
        do {
            let file = try PEFile(data: data)
            for name in file.imports + file.delayedImports {
                #expect(name.utf8.allSatisfy { $0 >= 0x20 && $0 < 0x7f })
            }
        } catch {
            #expect(error is CoreError)
        }
    }

    private static let samples = [
        PEBuilder(imports: ["kernel32.dll", "d3d9.dll"], delayedImports: ["d3d11.dll"], absoluteDelayedAddresses: true, dotNetFlags: 1).build(),
        PEBuilder(is64: true, imports: ["kernel32.dll", "d3d12.dll"], delayedImports: ["dxgi.dll"]).build(),
    ]

    @Test func survivesTruncationAtEveryLength() {
        for sample in Self.samples {
            for length in 0..<sample.count { parse(sample.prefix(length)) }
        }
    }

    @Test func survivesExtremeValuesInEveryField() {
        for sample in Self.samples {
            for offset in 0..<sample.count - 3 {
                for value: UInt32 in [0, 1, 0x7fff_ffff, 0x8000_0000, 0xffff_ffff] {
                    var data = sample
                    data.replaceSubrange(offset..<offset + 4, with: PEBuilder.le(value))
                    parse(data)
                }
            }
        }
    }

    @Test func survivesRandomDamage() {
        var random = SplitMix(state: 42)
        for round in 0..<20_000 {
            var data = Self.samples[round % 2]
            for _ in 0..<Int.random(in: 1...12, using: &random) {
                data[Int.random(in: 0..<data.count, using: &random)] = UInt8.random(in: 0...255, using: &random)
            }
            parse(data)
        }
        for _ in 0..<2_000 {
            parse(Data("MZ".utf8) + Data((0..<Int.random(in: 0..<600, using: &random)).map { _ in UInt8.random(in: 0...255, using: &random) }))
        }
    }

    @Test func endlessImportListStops() throws {
        // Every record of the table reads as the same import, up to the end of a large section.
        var data = PEBuilder(imports: ["a.dll"]).build()
        let table = PEBuilder.sectionOffset + 6
        let record = data[table..<table + 20]
        data.removeSubrange((table + 20)...)
        for _ in 0..<5000 { data.append(record) }
        let sizeField = PEBuilder.peOffset + 24 + 96 + 128 + 16
        data.replaceSubrange(sizeField..<sizeField + 4, with: PEBuilder.le(UInt32(200_000)))
        let file = try PEFile(data: data)
        #expect(file.imports == ["a.dll"])
        #expect(file.importProblem != nil)
    }

    /// Repeatable random numbers, so that a failure can be reproduced.
    private struct SplitMix: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9e37_79b9_7f4a_7c15
            var z = state
            z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
            z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
            return z ^ (z >> 31)
        }
    }
}
