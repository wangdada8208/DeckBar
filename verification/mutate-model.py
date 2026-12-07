"""Break a source-corresponding rule in a disposable model copy."""

from pathlib import Path
import sys


MUTATIONS = {
    "Updater": {
        "RedirectStripsAuthorization": (
            'IF host # "github" THEN FALSE ELSE proposedAuth',
            'proposedAuth',
        ),
        "MismatchLeavesInstalledApp": (
            'stage = "verified"',
            r'stage \in {"verified", "mismatch"}',
        ),
        "SuccessfulInstallIsComplete": (
            "IF success THEN incoming ELSE target",
            "IF success THEN target ELSE target",
        ),
        "TargetIsAlwaysPresent": (
            "IF success THEN incoming ELSE target",
            "IF success THEN incoming ELSE Empty",
        ),
        "InterruptedHelperLeavesTarget": (
            '    /\\ pc\' = "killed"\n    /\\ UNCHANGED <<request, stage, target, incoming, backup>>',
            '    /\\ pc\' = "killed" /\\ target\' = Empty\n    /\\ UNCHANGED <<request, stage, incoming, backup>>',
        ),
        "FailedHelperRestoresTarget": (
            "IF success THEN incoming ELSE target",
            "IF success THEN incoming ELSE Empty",
        ),
    },
    "UpdaterInstallGate": {
        "SingleInstallPerService": (
            r'~installing /\ state = "available"',
            'state = "available"',
        ),
    },
    "AirPods": {
        "NoHighStereoForBlockedSample": (
            'IF Blocked THEN "blockedByBluetoothHID" ELSE "pausedForIdle"',
            'IF Blocked THEN "highStereo" ELSE "pausedForIdle"',
        ),
        "NoFormatWriteDuringPlayback": (
            r'~hal.playing /\ idleWindow /\ ~retry.failed',
            r'idleWindow /\ ~retry.failed',
        ),
        "SuspensionClearsLocalResources": (
            "keeper' = FALSE\n    /\\ cleanupPending'",
            "UNCHANGED keeper\n    /\\ cleanupPending'",
        ),
        "IdleClearsLocalResources": (
            "keeper' = FALSE\n    /\\ cleanupPending'",
            "UNCHANGED keeper\n    /\\ cleanupPending'",
        ),
        "EarlyRefreshRestoresBothChannels": (
            'IF restore THEN session.savedVolume ELSE hal.volume',
            'hal.volume',
        ),
        "SuspensionClearsOrTracksHALFormat": (
            "' = IF session = NoSession THEN cleanupPending ELSE ~disableOK",
            "' = FALSE",
        ),
    },
    "AirPodsVolume": {
        "ReturnedPairIsConsistent": (
            'IF profile = "hfp" THEN "right" ELSE "restore"',
            'IF profile = "hfp" THEN "right" ELSE "returned"',
        ),
        "RightWriteFailureRestoresLeft": (
            "level' = [level EXCEPT ![1] = Prior[1]]",
            "UNCHANGED level",
        ),
    },
    "Clipboard": {
        "ObservedPrivacyStaysOffDisk": (
            r'board.id # ignored /\ ~Sensitive(sampled)',
            'board.id # ignored',
        ),
        "PinnedEntriesSurviveEviction": (
            r'seq[n] \notin protected',
            'TRUE',
        ),
        "SelfWritesAreNotIngested": (
            "ignored' = board'.id /\\ observed' = board'.id",
            "UNCHANGED <<ignored, observed>>",
        ),
        "SettledCacheHasNoOrphans": (
            r"deletions' = IF success THEN deletions \ {id} ELSE deletions",
            r"deletions' = deletions \ {id}",
        ),
    },
    "ClipboardCache": {
        "PinnedFileSurvivesTrim": (
            "IF pin THEN exists ELSE FALSE",
            "FALSE",
        ),
        "ReferencedImageHasThumbnail": (
            "IF pin THEN referenced ELSE FALSE",
            "referenced",
        ),
        "LatestPinSurvivesPersistence": (
            r'/\ \A other \in writes: snapshot.generation <= other.generation',
            '/\\ TRUE',
        ),
    },
    "DisplayBlackout": {
        "ObsoleteSuppressionLeavesPanelVisible": (
            r'LET restore == ~requested \/ ~external',
            'LET restore == FALSE',
        ),
    },
    "ClamshellLease": {
        "ArmedStateMatchesHelperAfterSafetyPass": (
            "armed' = helperArmed",
            "armed' = armed",
        ),
    },
    "BrightnessWriter": {
        "SuccessfulDrainKeepsLatest": (
            r'IF success /\ pending = inFlight THEN None ELSE pending',
            'None',
        ),
    },
    "MouseScroll": {
        "TrackpadPassesThrough": (
            r' \/ Trackpad(input) THEN "pass"',
            ' THEN "pass"',
        ),
        "SyntheticBypassesProcessing": (
            r'input.tagged \/ ~(reverse \/ smooth)',
            r'~(reverse \/ smooth)',
        ),
        "AllPostsAreTagged": (
            "sent |-> TRUE, tagged |-> TRUE",
            "sent |-> TRUE, tagged |-> FALSE",
        ),
        "BothSwitchesOffTearsDownTap": (
            r"tap' = (r \/ s)",
            r"tap' = (r \/ s \/ tap)",
        ),
        "NoSmoothPostAfterDisable": (
            'IF pendingPost = "current" /\\ smooth',
            'IF TRUE',
        ),
    },
}

# Both privacy gates must be bypassed to store a tagged image. Removing only
# the monitor's first gate is enough to get a file on disk.
HISTORY_PRIVACY_MUTATIONS = (
    (r'board.id # ignored /\ ~Sensitive(sampled)', 'board.id # ignored'),
    (r'paused \/ Sensitive(pending)', 'paused'),
)


def main() -> int:
    source_name, destination_name, invariant = sys.argv[1:]
    source = Path(source_name)
    if (source.stem, invariant) == ("Clipboard", "ObservedPrivacyStaysOutOfHistory"):
        replacements = HISTORY_PRIVACY_MUTATIONS
    else:
        mutation = MUTATIONS.get(source.stem, {}).get(invariant)
        if mutation is None:
            return 3
        replacements = (mutation,)
    model = source.read_text(encoding="utf-8")
    for original, replacement in replacements:
        if model.count(original) != 1:
            raise ValueError(f"{source}:{invariant}: expected one match for {original!r}")
        model = model.replace(original, replacement, 1)
    Path(destination_name).write_text(model, encoding="utf-8")
    return 0


if __name__ == "__main__":
    sys.exit(main())
