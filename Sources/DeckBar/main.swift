#if os(macOS)
import Darwin
import DeckBarMacOS

if let status = MacUpdateInstallerBackend.runSwapCommand(Array(CommandLine.arguments.dropFirst())) {
    exit(status)
}

DeckBarMacOSApp.main()
#else
print("DeckBar is a macOS menu bar app. DeckBarCore builds and tests on Linux.")
#endif
