------------------------------ MODULE Updater ------------------------------
(* I = MacUpdateInstallerBackend.swift,
   N = MacUpdateNetworkBackend.swift, S = AppUpdaterService.swift. *)
EXTENDS Naturals

(* Request is an original GitHub request (N:24-40, 83-92) or the latest
   redirect accepted by the delegate (N:154-168). Stage is the result at
   I:28-31, 40-65. target/incoming are the two paths passed to renamex_np.
   pc is the helper's command position, including the caller before spawn.
   "killed" represents process termination between shell commands. *)
VARIABLES request, stage, target, incoming, backup, pc
vars == <<request, stage, target, incoming, backup, pc>>
Empty == "absent"

Init ==
    /\ request = [host |-> "github", auth |-> TRUE]
    /\ stage = "unchecked"
    /\ target = "old"
    /\ incoming = Empty
    /\ backup = Empty
    /\ pc = "beforeCopy"

(* Authorization is what Foundation supplies in newRequest, after the
   delegate drops it on original-host inequality. Both possible inputs
   model the delegate's contract without assuming how Foundation fills it. *)
Redirect(host, proposedAuth) ==
    /\ request' = [host |-> host, auth |-> IF host # "github" THEN FALSE ELSE proposedAuth]
    /\ UNCHANGED <<stage, target, incoming, backup, pc>>

(* I:28-31 and S:160-167. Local temporary paths are outside the bundle. *)
Verify(result) ==
    /\ stage = "unchecked"
    /\ stage' = result
    /\ UNCHANGED <<request, target, incoming, backup, pc>>

(* I:33-61. Extract, bundle facts, codesign and quarantine operations
   affect staging only. This action observes a successful return. *)
FinishStaging ==
    /\ stage = "hashMatched"
    /\ stage' = "verified"
    /\ UNCHANGED <<request, target, incoming, backup, pc>>

(* I:89-108. The target exists and both per-PID siblings start absent.
   Observe successful ditto completion, when the sibling is complete. *)
CopyIncoming ==
    /\ stage = "verified"
    /\ pc = "beforeCopy"
    /\ incoming' = "new"
    /\ pc' = "quarantine"
    /\ UNCHANGED <<request, stage, target, backup>>

(* I:109-120 and I:144-157. The quarantine command succeeds; the script
   is prepared before spawn. The helper separately observes the parent exit
   before its preflight. Neither step writes a modeled bundle. *)
AdvanceHelper(from, to) ==
    /\ pc = from
    /\ pc' = to
    /\ UNCHANGED <<request, stage, target, incoming, backup>>

(* renamex_np(RENAME_SWAP) atomically exchanges sibling directories on
   a supported volume. On failure the original remains in place. The old
   directory is now incoming and can be cleaned after successful exchange. *)
Exchange(success) ==
    /\ pc = "exchange"
    /\ target' = IF success THEN incoming ELSE target
    /\ incoming' = IF success THEN target ELSE incoming
    /\ pc' = IF success THEN "cleanupOld" ELSE "cleanupIncoming"
    /\ UNCHANGED <<request, stage, backup>>

Cleanup(from, to) ==
    /\ pc = from
    /\ incoming' = Empty
    /\ pc' = to
    /\ UNCHANGED <<request, stage, target, backup>>

InterruptHelper ==
    /\ pc \in {"waitParent", "preflight", "exchange", "cleanupIncoming", "cleanupOld"}
    /\ pc' = "killed"
    /\ UNCHANGED <<request, stage, target, incoming, backup>>

Next ==
    \/ \E host \in {"github", "other"}, proposedAuth \in BOOLEAN: Redirect(host, proposedAuth)
    \/ \E result \in {"hashMatched", "mismatch"}: Verify(result)
    \/ FinishStaging \/ CopyIncoming
    \/ AdvanceHelper("quarantine", "readyToSpawn")
    \/ AdvanceHelper("readyToSpawn", "waitParent")
    \/ AdvanceHelper("waitParent", "preflight")
    \/ AdvanceHelper("preflight", "exchange")
    \/ \E success \in BOOLEAN: Exchange(success)
    \/ Cleanup("cleanupIncoming", "failed")
    \/ Cleanup("cleanupOld", "installed")
    \/ InterruptHelper

Spec == Init /\ [][Next]_vars

RedirectStripsAuthorization == request.host # "github" => ~request.auth
MismatchLeavesInstalledApp == stage = "mismatch" => target = "old" /\ backup = Empty
SuccessfulInstallIsComplete == pc = "installed" => target = "new"
TargetIsAlwaysPresent == target # Empty
InterruptedHelperLeavesTarget == pc = "killed" => target # Empty
FailedHelperRestoresTarget == pc = "failed" => target = "old"
=============================================================================
