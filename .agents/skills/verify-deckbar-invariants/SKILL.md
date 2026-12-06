---
name: verify-deckbar-invariants
description: Run and maintain DeckBar's bounded TLC checks when changing the updater, AirPods High Stereo, clipboard history or cache, mouse scroll event tap, live brightness writer, built-in display blackout, or clamshell sleep lease.
---

# Verify DeckBar invariants

Source sync commit `c9273d586ef57d04296cf51346d2cacaa7ec2e20` (`v0.8.0`).

## Run the checker

From the repository root, using Java 21 and the official TLA+ Toolbox v1.7.4 CLI jar (TLC 2.19, 8 August 2024):

```sh
verification/run-tlc.sh
verification/run-tlc.sh Updater InterruptedHelperLeavesTarget
verification/run-tlc.sh --mutations
```

The default jar path is `/var/tmp/agent-work/tla2tools/tla2tools.jar`. Set `TLA2TOOLS_JAR` to use another location outside the repository. The v1.7.4 release jar has SHA-256 `936a262061c914694dfd669a543be24573c45d5aa0ff20a8b96b23d01e050e88`. The mutation command also requires Python 3. The runner uses one worker and checks one invariant at a time, so a failure cannot hide the next check. It prints every shortest breadth-first witness and deletes its temporary files.

The baseline exits 1 when it finds invariant violations and 2 on a tool or configuration error. A clean scoped run exits 0. The mutation run exits 0 only when each selected mutation produces the corresponding invariant violation. Compare the baseline findings below with the current traces. Use the pstack `/statechart` skill to translate a trace into code steps or visualize the states and actions.

## Coverage

| Model | Source files and symbols |
|---|---|
| Updater | `Sources/DeckBarCore/Update/AppUpdaterService.swift` (`installAvailableUpdate`), `Sources/DeckBarMacOS/Update/MacUpdateNetworkBackend.swift` (`UpdateNetworkSessionDelegate.urlSession(_:task:willPerformHTTPRedirection:newRequest:completionHandler:)`), `Sources/DeckBarMacOS/Update/MacUpdateInstallerBackend.swift` (`verifyAndStage`, `scheduleInstallation`, `replacementShellScript`), `Sources/DeckBarCore/Update/UpdateInstallPlanner.swift` (`makeReplacementPlan`). One updater, original versus other host, distinct sibling paths on one volume. |
| UpdaterInstallGate | `Sources/DeckBarCore/Update/AppUpdaterService.swift` (`installAvailableUpdate`). Two callers, one live service and one offer. |
| AirPods | `Sources/DeckBarCore/Peripherals/AirPodsHighStereo.swift` (`AirPodsHighStereoPolicy.evaluate`), `Sources/DeckBarMacOS/Peripherals/AirPods/AirPodsHighStereoEngine.swift` (`refresh`, `engage`, `updateVolume`, `release`, `setSleeping`, `shutdown`), `AirPodsAudioHardware.swift` (`discover`, `setHighStereo`, `volume`), `AirPodsInputKeeper.swift` (`start`, `stop`) and `MacAirPodsHighStereoController.swift` (`start`, `stop`) in the same directory. One headset, successful paired volume writes, sampled HAL state and time classes up to first sleep or shutdown. |
| AirPodsVolume | `Sources/DeckBarMacOS/Peripherals/AirPods/AirPodsAudioHardware.swift` (`setVolume`). Two writable channel scalars and an asynchronous profile change. |
| Clipboard | `Sources/DeckBarMacOS/Clipboard/MacClipboardMonitor.swift` (`copyEntryToPasteboard`, `pollPasteboardOnce`, `applyIngestion`, `togglePin`, `delete`, `clearUnpinned`, `deleteFiles`, `createImageThumbnail`), `Sources/DeckBarCore/Clipboard/ClipboardPrivacyFilter.swift` (`shouldIgnore`), `Sources/DeckBarCore/Clipboard/ClipboardHistoryStore.swift` (`ingest`, `togglePin`, `delete`, `clearUnpinned`). Up to three image generations, empty history, two slots, one poll job, separate writer and observed foreground app. |
| ClipboardCache | `Sources/DeckBarMacOS/Clipboard/MacClipboardMonitor.swift` (`togglePin`, `persistHistory`, `enforceDiskCacheLimit`) and `Sources/DeckBarCore/Clipboard/ClipboardHistoryStore.swift` (`togglePin`). One monitored image under cache pressure and two detached snapshots. |
| MouseScroll | `Sources/DeckBarCore/Peripherals/MouseScrollEngine.swift` (`ScrollWheelProcessor.decide`) and `Sources/DeckBarMacOS/Peripherals/MacMouseScrollController.swift` (`configure`, `teardownTapOnMain`, `handleScrollEvent`, `processSmoothTimerTick`). Wheel flag classes and one pending timer emission. |
| BrightnessWriter | `Sources/DeckBarCore/Store/LatestValueWriter.swift` (`submit`), `Sources/DeckBarCore/Store/DeckBarCoordinator.swift` (`setBrightness`), `Sources/DeckBarMacOS/UI/DeckBarAppModel.swift` (`submitLevel`). One key, three brightness levels and backend success or failure. |
| DisplayBlackout | `Sources/DeckBarCore/Store/DeckBarCoordinator.swift` (`refreshDisplays`, `setExternalOnlyMode`, `applyBuiltInPanelPolicy`), `Sources/DeckBarCore/Display/BuiltInPanelPolicy.swift` (`decision`), `Sources/DeckBarMacOS/Display/MacDisplayBackend.swift` (`setBuiltInPanelSuppressed`), `Sources/DeckBarMacOS/Display/SoftwareDimmingOverlayController.swift` (`setBuiltInBlackout`). One suppression and one competing disable or unplug refresh. |
| ClamshellLease | `Sources/DeckBarCore/Store/DeckBarCoordinator.swift` (`evaluateClamshellSafety`, `evaluatePowerSafety`), `Sources/DeckBarCore/Clamshell/ClamshellSafetyController.swift` (`decision`), `Sources/DeckBarCore/Clamshell/ClamshellTypes.swift` (`ClamshellSafetyInput`), `Sources/DeckBarMacOS/PrivilegedHelper/DeckBarPowerHelper.swift` (`setDisableSleep`, `watchdogDidExpire`), `Sources/DeckBarMacOS/PrivilegedHelper/MacClamshellBackend.swift` (`helperStatus`, `heartbeat`), and `Sources/DeckBarMacOS/UI/DeckBarAppModel.swift` (`start`, `publishState`). One successful arm and watchdog disarm without subsequent user input. |

## Read and maintain results

At the sync commit the updater exposes a missing app between renames and can leave it missing after interruption or a failed rollback. AirPods continues passive HID polling, clears the session after a rejected HAL disable, and can return from a channel write with mismatched levels after a profile change. Clipboard polling can misattribute the source, failed unlinks can leave files, quota trimming can delete a referenced or newly pinned thumbnail, and detached persistence can commit older metadata last. Mouse scroll can post after the switch goes off. Brightness can drain after a failed write, and blackout can commit after a concurrent disable or unplug refresh. The app can report clamshell sleep prevention as armed after the helper lease expired and the watchdog restored sleep.

Read each action's source anchor and check its guard, effects and execution context. For a new witness, walk the trace through the Swift or shell code. Check actor suspension, lock scope, run loop and queue ownership. Confirm each external outcome is possible within the declared boundary. Record a feasible sequence as a finding, with any hardware or filesystem prerequisites. If the model admitted an impossible transition or missed a real constraint, fix its source mapping and rerun. Keep the original property while evaluating a new failure.

When the covered code changes, compare it with the sync commit. Update the actions for intentional changes, run the baseline, and make every passing check fail on its scratch mutation. Update counts and known findings from the rerun. Move the sync commit only after confirming the source anchors and the model still agree. Use `/maintain-formal-verification-skill` for a later sync audit.
