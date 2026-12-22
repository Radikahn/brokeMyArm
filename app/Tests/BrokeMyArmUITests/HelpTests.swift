import BrokeMyArmCore
import Foundation
import Testing

/// The help names buttons and settings. If one is renamed, its text has to follow.
struct HelpTests {
    @Test func namesInBoldAreInTheApp() throws {
        let folder = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Sources/BrokeMyArmUI").standardizedFileURL
        let source = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "swift" && $0.lastPathComponent != "HelpView.swift" }
            .map { try String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
        for topic in HelpTopic.all {
            for match in topic.text.matches(of: /\*\*(.+?):?\*\*/) {
                let name = String(match.1)
                let isLevel = SandboxLevel.allCases.contains { $0.name == name }
                #expect(name == "+" || isLevel || source.contains("\"\(name)\""), "\"\(name)\" in the help on \(topic.id) isn't in the app")
            }
        }
    }
}
