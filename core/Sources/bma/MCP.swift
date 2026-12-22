import ArgumentParser
import BrokeMyArmMCP

struct MCP: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mcp",
        abstract: "Let an assistant such as Claude use BrokeMyArm.",
        discussion: """
            A server for the Model Context Protocol, on standard input and output. The assistant's program starts it. \
            For Claude Code:

              claude mcp add brokemyarm -- /path/to/bma mcp
            """)

    func run() async throws { await MCPServer(workspace: workspace).serveStandardIO() }
}
