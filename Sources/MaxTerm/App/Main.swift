import Foundation

/// Entry point: `MaxTerm mcp` serves the Model Context Protocol on stdio, and `MaxTerm export-config` /
/// `MaxTerm import-config` move the configuration, instead of starting the app.
@main
enum Main {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        switch args.first {
        case "mcp":
            MCPServer.runStdio()
        case "export-config", "import-config":
            exit(ConfigTransfer.runCLI(args))
        default:
            MaxTermApp.main()
        }
    }
}
