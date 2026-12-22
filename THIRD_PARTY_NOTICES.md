# Third-Party Notices

## Airband

DeckBar adapts Bluetooth audio profile switching and microphone prewarming from [Airband](https://github.com/kaedendev/airband).

MIT License

Copyright (c) 2026 Kaeden Murphy

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.

## macOS 27.3+ Protection Override Indicator References

DeckBar's native hiding mechanism for the macOS 27.3+ `AXVisualSupportAgent` menu bar icon and Live Activity indicator (`group.com.apple.controlcenter` `trackedApplications`, `NSStatusItem VisibleCC Item-0`, `DisplayInUseState`, `APIUsageLiveActivityHiddenClients`, `_AXAPIUsageSetLiveActivityHiddenForClient`, and security-scoped `NSOpenPanel` grants) follows the documented rootless user-preference techniques pioneered by:

- [Disbar](https://github.com/stuible/disbar) (MIT License) — per-file `NSOpenPanel` security-scoped bookmark flow and snapshot-based restoration design.
- [QuietAX](https://github.com/maxchang3/QuietAX) — `trackedApplications` `true → false` allowlist transition timing, `AnyHost` recreation signal handling, and Darwin/FSEvents/workspace wake triggers.
- [NoLive](https://github.com/syscl/NoLive) — documenting the `cfprefsd` cache pitfall when verifying `com.apple.universalaccess` writes via a separate `defaults export` process and per-file access grants without Full Disk Access. (No source code from NoLive is included in DeckBar.)
