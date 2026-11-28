#if os(macOS)
import DeckBarMacOS

DeckBarMacOSApp.main()
#else
print("DeckBar is a macOS menu bar app. DeckBarCore builds and tests on Linux.")
#endif
