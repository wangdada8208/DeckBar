---
name: verify-deckbar-invariants
description: Run and maintain DeckBar's bounded TLC checks when changing the updater, AirPods High Stereo, clipboard history or cache, mouse scroll event tap, live brightness writer, built-in display blackout, or clamshell sleep lease.
---

# Verify DeckBar invariants

Source sync commit `4f94adc8a060d52eae5130eca8085d5070393826`.

## Run the checker

From the repository root, using Java 21 and the official TLA+ Toolbox v1.7.4 CLI jar (TLC 2.19, 8 August 2024):

```sh
verification/run-tlc.sh
verification/run-tlc.sh Updater InterruptedHelperLeavesTarget
verification/run-tlc.sh --mutations
verification/run-tlc.sh --diagnostics
```

The default jar path is `/var/tmp/agent-work/tla2tools/tla2tools.jar`. Set `TLA2TOOLS_JAR` to use another location outside the repository. The v1.7.4 release jar has SHA-256 `936a262061c914694dfd669a543be24573c45d5aa0ff20a8b96b23d01e050e88`. The mutation command also requires Python 3. The runner uses one worker and checks one invariant at a time, so a failure cannot hide the next check. It prints every shortest breadth-first witness and deletes its temporary files.

The default run checks 31 bounded properties. It exits 0 on a clean run, 1 on an invariant violation, and 2 on a tool or configuration error. The mutation run exits 0 when all 31 selected mutations produce the corresponding invariant violations. The diagnostic run retains four original Phase 1 properties and is expected to exit 1 with the counterexamples below. Use the pstack `/statechart` skill to translate a trace into code steps.

## Coverage

| Model | Source files and symbols |
|---|---|
| Updater | `Sources/DeckBarCore/Update/AppUpdaterService.swift` (`installAvailableUpdate`), `Sources/DeckBarMacOS/Update/MacUpdateNetworkBackend.swift` (`UpdateNetworkSessionDelegate.urlSession(_:task:willPerformHTTPRedirection:newRequest:completionHandler:)`), `Sources/DeckBarMacOS/Update/MacUpdateInstallerBackend.swift` (`verifyAndStage`, `scheduleInstallation`, `replacementShellScript`), `Sources/DeckBarCore/Update/UpdateInstallPlanner.swift` (`makeReplacementPlan`). One updater, original versus other host, distinct sibling paths on one volume. |
| UpdaterInstallGate | `Sources/DeckBarCore/Update/AppUpdaterService.swift` (`installAvailableUpdate`). Two callers, one live service and one offer. |
| AirPods | `Sources/DeckBarCore/Peripherals/AirPodsHighStereo.swift` (`AirPodsHighStereoPolicy.evaluate`), `Sources/DeckBarMacOS/Peripherals/AirPods/AirPodsHighStereoEngine.swift` (`refresh`, `engage`, `updateVolume`, `release`, `setSleeping`, `shutdown`), `AirPodsAudioHardware.swift` (`discover`, `setHighStereo`, `volume`), `AirPodsInputKeeper.swift` (`start`, `stop`) and `MacAirPodsHighStereoController.swift` (`start`, `stop`) in the same directory. One headset, successful paired volume writes, sampled HAL state and time classes up to first sleep or shutdown. |
| AirPodsVolume | `Sources/DeckBarMacOS/Peripherals/AirPods/AirPodsAudioHardware.swift` (`setVolume`). Two writable channel scalars and an asynchronous profile change. |
| Clipboard | `Sources/DeckBarMacOS/Clipboard/MacClipboardMonitor.swift` (`setPollingState`, `startPollingIfNeeded`, `stopPolling`, `copyEntryToPasteboard`, `pollPasteboardOnce`, `applyIngestion`, `togglePin`, `delete`, `clearUnpinned`, `deleteFiles`, `createImageThumbnail`), `Sources/DeckBarCore/Clipboard/ClipboardPrivacyFilter.swift` (`shouldIgnore`), `Sources/DeckBarCore/Clipboard/ClipboardHistoryStore.swift` (`ingest`, `togglePin`, `delete`, `clearUnpinned`). Up to three image generations, empty history, two slots, separate writer and observed foreground app. Suspension blocks new polls. A replacement poll waits for the canceled poll to finish. |
| ClipboardCache | `Sources/DeckBarMacOS/Clipboard/MacClipboardMonitor.swift` (`togglePin`, `persistHistory`, `reconcileCache`) and `Sources/DeckBarCore/Clipboard/ClipboardHistoryStore.swift` (`togglePin`). One monitored image under cache pressure and two snapshots submitted to one serial queue. |
| MouseScroll | `Sources/DeckBarCore/Peripherals/MouseScrollEngine.swift` (`ScrollWheelProcessor.decide`) and `Sources/DeckBarMacOS/Peripherals/MacMouseScrollController.swift` (`configure`, `teardownTapOnMain`, `handleScrollEvent`, `processSmoothTimerTick`). Wheel flag classes and one pending timer emission. |
| BrightnessWriter | `Sources/DeckBarCore/Store/LatestValueWriter.swift` (`submit`), `Sources/DeckBarCore/Store/DeckBarCoordinator.swift` (`setBrightness`), `Sources/DeckBarMacOS/UI/DeckBarAppModel.swift` (`submitLevel`). One key, three brightness levels and backend success or failure. |
| DisplayBlackout | `Sources/DeckBarCore/Store/DeckBarCoordinator.swift` (`refreshDisplays`, `setExternalOnlyMode`, `applyBuiltInPanelPolicy`), `Sources/DeckBarCore/Display/BuiltInPanelPolicy.swift` (`decision`), `Sources/DeckBarMacOS/Display/MacDisplayBackend.swift` (`setBuiltInPanelSuppressed`), `Sources/DeckBarMacOS/Display/SoftwareDimmingOverlayController.swift` (`setBuiltInBlackout`). One suppression and one competing disable or unplug refresh. |
| ClamshellLease | `Sources/DeckBarCore/Store/DeckBarCoordinator.swift` (`evaluateClamshellSafety`, `evaluatePowerSafety`), `Sources/DeckBarCore/Clamshell/ClamshellSafetyController.swift` (`decision`), `Sources/DeckBarCore/Clamshell/ClamshellTypes.swift` (`ClamshellSafetyInput`), `Sources/DeckBarMacOS/PrivilegedHelper/DeckBarPowerHelper.swift` (`setDisableSleep`, `watchdogDidExpire`), `Sources/DeckBarMacOS/PrivilegedHelper/MacClamshellBackend.swift` (`helperStatus`), and `Sources/DeckBarMacOS/UI/DeckBarAppModel.swift` (`updatePowerSchedule`, `updateSampling`, `publishState`). One successful arm and watchdog disarm without subsequent user input. System sleep pauses app safety passes while the helper retains its lease deadline. |

## Read and maintain results

The updater exchanges two sibling bundles in one macOS rename operation. The monitor serializes JSON writes, reconciles pin state and image references on MainActor, and tracks failed unlinks until retry. Smooth-scroll posting uses the configuration lock and rejects old generations. Blackout checks the current request and online displays around the overlay commit. The clamshell safety pass reads the helper’s live state. AirPods rolls back the first channel when the profile changes and records rejected format cleanup for retry.

| Retained diagnostic | Boundary |
|---|---|
| `AirPods.HIDBlockStopsScheduling` | The feature polls while HID-restricted so that it can recover without user action. The playback and sample guards still apply. |
| `AirPods.SuspensionClearsHALFormat` | HAL can reject a disable request. The default run checks that suspension clears the format or tracks the failure. Physical cleanup depends on HAL accepting a write. |
| `BrightnessWriter.EveryDrainKeepsLatest` | A failed hardware write can finish the drain. Successful drains preserve the latest target, and the app reverts optimistic presentation on failure. |
| `Clipboard.ExcludedWriterStaysOutOfHistory` | The pasteboard snapshot exposes privacy types and the monitor sees the sampled foreground app. Writer identity can differ. |

Read each action's source anchor and check its guard, effects and execution context. For a new witness, walk the trace through the Swift or shell code. Check actor suspension, lock scope, run loop and queue ownership. Confirm each external outcome is possible within the declared boundary. Record a feasible sequence as a finding, with any hardware or filesystem prerequisites. If the model admitted an impossible transition or missed a real constraint, fix its source mapping and rerun. Keep the original property while evaluating a new failure.

When the covered code changes, compare it with the sync commit. Update the actions for intentional changes, run the baseline, and make every passing check fail on its scratch mutation. Update counts and known findings from the rerun. Move the sync commit only after confirming the source anchors and the model still agree. Use `/maintain-formal-verification-skill` for a later sync audit.
