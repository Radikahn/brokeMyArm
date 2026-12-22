import Foundation
import Testing
@testable import BrokeMyArmCore

struct MethodTests {
    let directory = TemporaryDirectory()

    private func program(is64: Bool = false, _ imports: [String]) throws -> WindowsProgram {
        WindowsProgram(url: URL(filePath: "/x/game.exe"), header: try PEFile(data: PEBuilder(is64: is64, imports: imports).build()))
    }

    private func engine(dxmt: Bool = true, windows: Bool = true, manifest: String? = nil) throws -> Engine {
        try TestWorkspace.addEngine("e", dxmt: dxmt, windows: windows, manifest: manifest, in: directory)
        return try EngineStore(directory: directory.path("engines")).engine("e")
    }

    @Test(arguments: [
        (["d3d11.dll", "dxgi.dll"], GraphicsMethod.ID.dxmt), (["d3d10_1.dll"], .dxmt), (["d3dx11_43.dll"], .dxmt),
        (["d3d9.dll"], .wine), (["d3dx9_31.dll"], .wine), (["d3d8.dll"], .wine), (["ddraw.dll"], .wine), (["opengl32.dll"], .wine),
        (["d3d9.dll", "d3d11.dll"], .dxmt), (["d3d12.dll", "d3d11.dll"], .dxmt),
    ])
    func recommends(imports: [String], expected: GraphicsMethod.ID) throws {
        let advice = MethodAdvice(program: try program(imports), engine: try engine())
        #expect(advice.recommended?.id == expected)
        #expect(advice[expected].isRecommended && advice[expected].isSuitable)
    }

    @Test func missingImportsMeanUnknown() throws {
        for imports in [[], ["kernel32.dll"], ["dxgi.dll"], ["d3dcompiler_47.dll"]] {
            let program = try program(imports)
            #expect(program.graphics == nil)
            let advice = MethodAdvice(program: program, engine: try engine())
            #expect(advice.recommended?.id == .dxmt)
            #expect(advice[.wine].isSuitable)
            #expect(advice.explanation.contains("doesn't say"))
        }
    }

    @Test func withoutDXMT() throws {
        let engine = try engine(dxmt: false)
        #expect(MethodAdvice(program: try program([]), engine: engine).recommended?.id == .wine)
        let advice = MethodAdvice(program: try program(["d3d11.dll"]), engine: engine)
        #expect(advice.recommended == nil)
        #expect(advice.explanation.contains("DXMT"))
        #expect(advice[.wine].isInstalled)
        #expect(!advice[.dxmt].isInstalled)
    }

    @Test func dxmtThatCannotOpenWindowsIsNotRecommended() throws {
        let engine = try engine(windows: false)
        #expect(engine.methods == [.wine])
        #expect(MethodAdvice(program: try program([]), engine: engine).recommended?.id == .wine)
        let advice = MethodAdvice(program: try program(["d3d11.dll"]), engine: engine)
        #expect(advice.recommended == nil)
        #expect(advice[.dxmt].isInstalled && !advice[.dxmt].isSuitable && advice[.dxmt].canBeForced)
        #expect(advice[.dxmt].problems.first?.message.contains("window") == true)
    }

    @Test func limitationForOneBitness() throws {
        try TestWorkspace.addEngine("prebuilt-wine-8.16-3shain-dxmt-0.81", in: directory)
        let engine = try EngineStore(directory: directory.path("engines")).engine(nil)
        #expect(engine.methods == [.dxmt, .wine] && engine.limitation(of: .wine) == nil)
        #expect(MethodAdvice(program: try program(["d3d9.dll"]), engine: engine).recommended == nil)
        #expect(MethodAdvice(program: try program(is64: true, ["d3d9.dll"]), engine: engine).recommended?.id == .wine)
        #expect(MethodAdvice(program: try program(["d3d11.dll"]), engine: engine).recommended?.id == .dxmt)
        #expect(!MethodAdvice(program: try program([]), engine: engine).explanation.contains("safest"))
    }

    @Test func manifestIsTrustedAboutDXMT() throws {
        let engine = try engine(windows: false, manifest: #"{"manifestVersion": 1, "graphicsMethods": ["dxmt", "wine"]}"#)
        #expect(engine.methods == [.dxmt, .wine])
        #expect(engine.limitations.isEmpty)
    }

    @Test func explainsWhyMethodsDoNotFit() throws {
        let advice = MethodAdvice(program: try program(["d3d11.dll"]), engine: try engine())
        #expect(advice[.wine].problems == [.graphics(needs: [11], supports: 1...9)])
        #expect(advice[.wine].canBeForced)
        #expect(advice[.d3dmetal].problems.contains(.bitness(program: .bits32)))
        #expect(!advice[.d3dmetal].canBeForced)
        #expect(!advice[.dxvk].isInstalled)
    }

    @Test func directX12NeedsD3DMetal() throws {
        let sixtyFour = MethodAdvice(program: try program(is64: true, ["d3d12.dll"]), engine: try engine())
        #expect(sixtyFour.recommended == nil)
        #expect(sixtyFour.explanation.contains("Apple D3DMetal could run it"))
        let thirtyTwo = MethodAdvice(program: try program(["d3d12.dll"]), engine: try engine())
        #expect(thirtyTwo.explanation.contains("No method supports that"))
    }

    @Test func noEngine() {
        let advice = MethodAdvice(program: nil, engine: nil)
        #expect(advice.recommended == nil)
        #expect(advice.assessments.count == GraphicsMethod.ID.allCases.count)
        #expect(advice.assessments.allSatisfy { !$0.isInstalled })
    }

    // MARK: Engines

    @Test func readsManifest() throws {
        let engine = try engine(manifest: """
            {"manifestVersion": 1, "components": {"wine": "12.0"}, "windowsArchitectures": ["x86_64", "mips"],
             "graphicsMethods": ["wine", "future"], "somethingElse": [1]}
            """)
        #expect(engine.manifest?.components == ["wine": "12.0"])
        #expect(engine.bitness == [.bits64])
        #expect(engine.methods == [.wine])
        #expect(engine.warning == nil)
    }

    @Test(arguments: ["{", "[]", #"{"manifestVersion": 99}"#])
    func unusableManifestFallsBackToFiles(text: String) throws {
        let engine = try engine(manifest: text)
        #expect(engine.manifest == nil)
        #expect(engine.warning != nil)
        #expect(engine.methods == [.dxmt, .wine])
        #expect(engine.bitness == [.bits32, .bits64])
    }

    @Test func findsEnginesAndPicksDefault() throws {
        let store = EngineStore(directory: directory.path("engines"))
        #expect(throws: CoreError.noEngines(directory: store.directory.path)) { try store.engine(nil) }
        try TestWorkspace.addEngine("wine-9", in: directory)
        try TestWorkspace.addEngine("wine-10", in: directory)
        try TestWorkspace.addEngine("wine-11", dxmt: false, in: directory)
        try directory.file("engines/not-an-engine/readme.txt")
        #expect(store.all().map(\.id) == ["wine-11", "wine-10", "wine-9"])
        try TestWorkspace.addEngine("local-1", manifest: #"{"manifestVersion": 1}"#, in: directory)
        #expect(try store.engine(nil).id == "local-1")
        #expect(throws: CoreError.self) { try store.engine("../engines/wine-9") }
    }
}
