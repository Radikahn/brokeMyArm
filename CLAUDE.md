@AGENTS.md

# New features need a tool

People use BrokeMyArm by asking an assistant, as well as in the app. So **every new feature must be accessible through the MCP server** (`bma mcp`, in `core/Sources/BrokeMyArmMCP`), in the same pull request that adds it to the app or to `bma`:

- A new action or setting gets a tool, or a parameter of a tool that already exists. Something new to look at goes in the answer of a tool.
- Put the work in `core/`, so that the app, `bma` and the tool share it.
- Ask the person with `job.ask` before anything risky: turning a sandbox off, giving a bottle access to more files, deleting something, or running a program that isn't in the library yet.
- Test the tool in `core/Tests/BrokeMyArmMCPTests`.

[Tools for assistants](core/README.md#tools-for-assistants) shows how. `app/Tests/BrokeMyArmUITests/ToolParityTests.swift` fails for an action of the app that has no tool. A feature without a tool isn't finished.
