import Foundation

/// Entry point: `MaxTerm mcp` serves the Model Context Protocol on stdio instead of starting the app.
@main
enum Main {
    static func main() {
        if CommandLine.arguments.dropFirst().first == "mcp" {
            MCPServer.runStdio()
            return
        }
        MaxTermApp.main()
    }
}
