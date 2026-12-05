import Foundation
import VoiceLogCore

/// Stdio entry point for `voicelog-mcp`, a local read-only MCP server over VoiceLog's store.
///
/// Usage:
///   voicelog-mcp [--store /path/to/VoiceLog]
///
/// Configure in Claude Code:
///   claude mcp add voicelog -- /Applications/VoiceLog.app/Contents/Helpers/voicelog-mcp
@main
struct VoiceLogMCPCLI {
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        var storeRoot: URL?

        var index = 0
        while index < args.count {
            switch args[index] {
            case "--store":
                if index + 1 < args.count {
                    storeRoot = URL(fileURLWithPath: args[index + 1], isDirectory: true)
                    index += 2
                } else {
                    fputs("voicelog-mcp: --store requires a directory path\n", stderr)
                    exit(2)
                }
            case "--help", "-h":
                fputs(
                    """
                    usage: voicelog-mcp [--store <directory>]

                    Local read-only Model Context Protocol (MCP) stdio server for VoiceLog recordings.
                    Reads from ~/Library/Application Support/VoiceLog by default.
                    \n
                    """, stderr)
                exit(0)
            default:
                index += 1
            }
        }

        let store = RecordingStore(rootDirectory: storeRoot)
        let server = MCPServer(store: store)

        // Read newline-delimited JSON-RPC 2.0 requests from stdin and flush responses immediately.
        let stdout = FileHandle.standardOutput
        while let line = readLine(strippingNewline: true) {
            if let response = await server.handleLine(line),
                let data = (response + "\n").data(using: .utf8)
            {
                stdout.write(data)
            }
        }
    }
}
