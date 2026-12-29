import Foundation

/// What programs in a bottle can reach, from the least to the most.
public enum SandboxLevel: String, CaseIterable, Comparable, Sendable, Codable {
    /// Their own bottle and its folders. No internet.
    case on
    /// The same, and each other over TCP on this Mac, as a launcher and its games do. macOS
    /// can't keep the home network from a program that waits for connections.
    case withLocalConnections
    /// The same, and the internet. macOS can't tell that apart from the home network.
    case withInternet
    /// Everything that the person can reach.
    case off

    public static func < (a: Self, b: Self) -> Bool { allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)! }

    init(isSandboxed: Bool, hasInternet: Bool?, hasLocalConnections: Bool?) {
        self = !isSandboxed ? .off : hasInternet == true ? .withInternet : hasLocalConnections == true ? .withLocalConnections : .on
    }

    public var isSandboxed: Bool { self != .off }

    public var name: String {
        switch self {
        case .on: "Sandbox"
        case .withLocalConnections: "Sandbox with local connections"
        case .withInternet: "Sandbox with internet"
        case .off: "No sandbox"
        }
    }

    /// One line about what programs can reach, for wherever someone chooses.
    public var reach: String {
        switch self {
        case .on: "Programs reach only their own bottle and the folders you give it. No internet."
        case .withLocalConnections: "Programs also connect to each other on this Mac, as a launcher and its games do. No internet."
        case .withInternet: "Programs also reach the internet and your home network, but none of your other files."
        case .off: "Programs reach the internet, and can read, change and delete all your files."
        }
    }

    /// For the question before a bottle gets more than it had: what changes, and what
    /// someone has to think about.
    public var warning: String {
        switch self {
        case .on: ""
        case .withLocalConnections: """
            Everything in this bottle will be able to connect to programs that wait for connections on this Mac, and to wait for them itself, as a \
            launcher and its games do. It still can't use the internet or reach your other files. But if one of its programs waits for connections, \
            another computer in your home network could connect to it, too.
            """
        case .withInternet: """
            Everything in this bottle will be able to use the internet and reach your home network. It still can't reach your other files, \
            but it can send away what is in the bottle and its folders, and what you copy.
            """
        case .off: "Everything in this bottle will be able to read, change and delete your files, and use the internet."
        }
    }

    /// In the middle of a sentence: "which runs ...".
    var phrase: String {
        switch self {
        case .on: "in the sandbox"
        case .withLocalConnections: "in the sandbox with local connections"
        case .withInternet: "in the sandbox with internet"
        case .off: "without the sandbox"
        }
    }

    /// What it has besides the sandbox, after a comma. Empty for the strict one.
    var addition: String {
        switch self {
        case .on, .off: ""
        case .withLocalConnections: ", with local connections"
        case .withInternet: ", with internet"
        }
    }

    /// What `sandboxed-wine` needs for it.
    var toolArguments: [String] {
        switch self {
        case .on, .off: []
        case .withLocalConnections: ["--local"]
        case .withInternet: ["--internet"]
        }
    }
}

extension SandboxLevel {
    /// What won't work at this level with an engine, for whoever chooses. Nil if nothing is known.
    public func caution(_ engine: Engine) -> String? {
        switch self {
        case .on, .off: nil
        case .withLocalConnections: engine.saysWhenOffline ? nil : Engine.offlineCaution
        case .withInternet: engine.checksCertificatesInSandbox ? nil : Engine.certificateCaution
        }
    }
}

extension Engine {
    /// Secure connections fail in the sandbox with a Wine that deletes the certificates
    /// that `sandboxed-wine --internet` puts in a bottle. It looks for the same text.
    public var checksCertificatesInSandbox: Bool {
        let library = directory.appending(path: "lib/wine/x86_64-windows/crypt32.dll")
        guard let data = try? Data(contentsOf: library, options: .mappedIfSafe), let text = "HostImported".data(using: .utf16LittleEndian) else { return false }
        return data.range(of: text) != nil
    }

    public static let certificateCaution = "This engine's Wine is too old for secure connections in the sandbox. Choose a newer engine, or programs won't get far on the internet."

    /// Programs in a sandbox without internet hear from its Wine that no network is connected.
    public var saysWhenOffline: Bool { manifest?.fixes?.contains("offline-answer") == true }

    public static let offlineCaution = "This engine's Wine tells programs that there is internet. A launcher may stop with an error there instead of going offline."
}
