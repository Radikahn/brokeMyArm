import Foundation

/// A way for a program to draw.
public enum GraphicsAPI: Hashable, Sendable, CustomStringConvertible {
    /// `7` stands for every version up to 7, which share the same DLL.
    case directX(Int)
    case openGL
    case vulkan

    public var description: String {
        switch self {
        case .directX(7): "DirectX 7 or older"
        case .directX(let version): "DirectX \(version)"
        case .openGL: "OpenGL"
        case .vulkan: "Vulkan"
        }
    }

    /// What importing a DLL says about how a program draws. DLLs that several
    /// versions share, such as dxgi and d3dcompiler, say nothing definite.
    static func implied(by dll: String) -> GraphicsAPI? {
        switch dll {
        case "ddraw.dll", "d3dim.dll", "d3dim700.dll", "d3drm.dll": .directX(7)
        case "d3d8.dll": .directX(8)
        case "d3d9.dll": .directX(9)
        case "d3d10.dll", "d3d10_1.dll", "d3d10core.dll": .directX(10)
        case "d3d11.dll": .directX(11)
        case "d3d12.dll", "d3d12core.dll": .directX(12)
        case "opengl32.dll": .openGL
        case "vulkan-1.dll": .vulkan
        case _ where dll.hasPrefix("d3dx9_"): .directX(9)
        case _ where dll.hasPrefix("d3dx10_"): .directX(10)
        case _ where dll.hasPrefix("d3dx11_"): .directX(11)
        default: nil
        }
    }
}

/// A Windows `.exe` and what its header says about running it.
public struct WindowsProgram: Sendable, Hashable {
    public let url: URL
    public let header: PEFile

    public var name: String { url.lastPathComponent }
    public var bitness: Bitness { header.bitness }

    /// How the program draws, as far as its header shows. Nil means unknown, not
    /// "no graphics": games often choose DirectX at run time, and launchers start
    /// the real game as a separate program.
    public let graphics: Set<GraphicsAPI>?

    /// The DirectX versions in `graphics`, newest first.
    public var directXVersions: [Int] {
        (graphics ?? []).compactMap { if case .directX(let v) = $0 { v } else { nil } }.sorted(by: >)
    }

    /// Reads the program's header. Never runs it.
    public init(url: URL) throws {
        self.init(url: url, header: try PEFile(contentsOf: url))
    }

    public init(url: URL, header: PEFile) {
        self.url = url
        self.header = header
        let found = Set((header.imports + header.delayedImports).compactMap(GraphicsAPI.implied(by:)))
        graphics = found.isEmpty ? nil : found
    }
}
