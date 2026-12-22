import Foundation
import Testing
@testable import BrokeMyArmCore
import BrokeMyArmTestSupport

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

    @Test func monoAndGeckoMustBeTheExactVersion() throws {
        func text(_ name: String) -> Data { Data([1, 2, 0]) + Data(name.utf8.flatMap { [$0, 0] }) + Data([0, 0, 9]) }
        let engine = try engine()
        let root = "engines/e/"
        // Nothing to go by: assume that Wine would ask.
        #expect(!engine.bundlesMono && !engine.bundlesGecko)
        #expect(WineSupport.overrides(engine: engine)["mscoree"] == .disabled)

        for arch in ["i386", "x86_64"] {
            try directory.file(root + "lib/wine/\(arch)-windows/mscoree.dll", text("wine-mono-8.0.0"))
            try directory.file(root + "lib/wine/\(arch)-windows/mshtml.dll", text("wine-gecko-2.47.4-\(arch == "i386" ? "x86" : arch)"))
        }
        // What the Wine 8.16 engine shipped with.
        try directory.file(root + "share/wine/mono/wine-mono-7.4.0/x")
        try directory.file(root + "share/wine/gecko/wine-gecko-2.47.4-x86/x")
        #expect(!engine.bundlesMono && !engine.bundlesGecko)

        try directory.file(root + "share/wine/mono/wine-mono-8.0.0/x")
        try directory.file(root + "share/wine/gecko/wine-gecko-2.47.4-x86_64/x")
        #expect(engine.bundlesMono && engine.bundlesGecko)
        #expect(WineSupport.overrides(engine: engine)["mscoree"] == nil)
    }

    @Test func findsEnginesAndPicksDefault() throws {
        let store = EngineStore(directory: directory.path("engines"))
        #expect(throws: CoreError.noEngines(directory: store.directory.path)) { try store.engine(nil) }
        try TestWorkspace.addEngine("wine-9", in: directory)
        try TestWorkspace.addEngine("wine-10", in: directory)
        try TestWorkspace.addEngine("wine-11", dxmt: false, in: directory)
        try directory.file("engines/not-an-engine/readme.txt")
        try TestWorkspace.addEngine("wine-12.part", in: directory)
        #expect(store.all().map(\.id) == ["wine-11", "wine-10", "wine-9"])

        // Names of our own builds end in a hash, so they say nothing about age.
        func add(_ name: String, built: String?) throws {
            let field = built.map { #", "built": "\#($0)""# } ?? ""
            try TestWorkspace.addEngine(name, manifest: #"{"manifestVersion": 1\#(field)}"#, in: directory)
        }
        try add("local-12.0-rc3-ff", built: "2026-12-20T10:00:00Z")
        try add("local-12.0-aa", built: "2026-12-21T10:00:00.5Z")
        #expect(try store.engine(nil).id == "local-12.0-aa")
        // Without a usable time, the folder's creation date counts, and that's now.
        try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSince1970: 0)], ofItemAtPath: directory.path("engines/local-12.0-rc3-ff").path)
        try add("local-11-old", built: nil)
        try add("local-11-new", built: "yesterday")
        for (name, day) in [("local-11-old", 23), ("local-11-new", 24)] {
            let date = try Date("2026-12-\(day)T00:00:00Z", strategy: .iso8601)
            try FileManager.default.setAttributes([.creationDate: date], ofItemAtPath: directory.path("engines/\(name)").path)
        }
        #expect(store.all().prefix(4).map(\.id) == ["local-11-new", "local-11-old", "local-12.0-aa", "local-12.0-rc3-ff"])
        #expect(throws: CoreError.self) { try store.engine("../engines/wine-9") }
    }
}
