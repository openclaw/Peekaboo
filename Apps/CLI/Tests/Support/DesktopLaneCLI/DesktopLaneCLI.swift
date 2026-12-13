import PeekabooCLI

/// Run the real command router with an isolated lane directory.
@main
struct DesktopLaneCLI {
    static func main() async {
        await runPeekabooCLI()
    }
}
