------------------------------ MODULE Updater ------------------------------
(* Source references are for c9273d5. I = MacUpdateInstallerBackend.swift,
   N = MacUpdateNetworkBackend.swift, S = AppUpdaterService.swift. *)
EXTENDS Naturals

(* Request is an original GitHub request (N:24-40, 83-92) or the latest
   redirect accepted by the delegate (N:154-168). Stage is the result at
   I:28-31, 40-65. target/incoming/backup are I:85-108 and 133-171.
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

(* Each shell mv is separate, and a successful rename of siblings on the same
   filesystem moves a whole directory. Model failures before rename. *)
MoveTarget ==
    /\ pc = "moveTarget"
    /\ target' = Empty
    /\ backup' = target
    /\ pc' = "moveIncoming"
    /\ UNCHANGED <<request, stage, incoming>>

MoveIncoming ==
    /\ pc = "moveIncoming"
    /\ target' = incoming
    /\ incoming' = Empty
    /\ pc' = "cleanupBackup"
    /\ UNCHANGED <<request, stage, backup>>

MoveIncomingFails ==
    /\ pc = "moveIncoming"
    /\ pc' = "rollback"
    /\ UNCHANGED <<request, stage, target, incoming, backup>>

(* I:167. The exit status is discarded, so both outcomes proceed to cleanup. *)
RestoreBackup(success) ==
    /\ pc = "rollback"
    /\ target' = IF success THEN backup ELSE target
    /\ backup' = IF success THEN Empty ELSE backup
    /\ pc' = "cleanupIncoming"
    /\ UNCHANGED <<request, stage, incoming>>

(* I:168-169 and I:171-179. Temporary archive/stage files and relaunch
   do not affect modeled bundle paths. *)
ExitFailure ==
    /\ pc = "cleanupIncoming"
    /\ incoming' = Empty
    /\ pc' = "failed"
    /\ UNCHANGED <<request, stage, target, backup>>

ExitSuccess ==
    /\ pc = "cleanupBackup"
    /\ backup' = Empty
    /\ pc' = "installed"
    /\ UNCHANGED <<request, stage, target, incoming>>

InterruptHelper ==
    /\ pc \in {"waitParent", "preflight", "moveTarget", "moveIncoming",
              "rollback", "cleanupIncoming", "cleanupBackup"}
    /\ pc' = "killed"
    /\ UNCHANGED <<request, stage, target, incoming, backup>>

Next ==
    \/ \E host \in {"github", "other"}, proposedAuth \in BOOLEAN: Redirect(host, proposedAuth)
    \/ \E result \in {"hashMatched", "mismatch"}: Verify(result)
    \/ FinishStaging \/ CopyIncoming
    \/ AdvanceHelper("quarantine", "readyToSpawn")
    \/ AdvanceHelper("readyToSpawn", "waitParent")
    \/ AdvanceHelper("waitParent", "preflight")
    \/ AdvanceHelper("preflight", "moveTarget")
    \/ MoveTarget \/ MoveIncoming \/ MoveIncomingFails
    \/ \E success \in BOOLEAN: RestoreBackup(success)
    \/ ExitFailure \/ ExitSuccess \/ InterruptHelper

Spec == Init /\ [][Next]_vars

RedirectStripsAuthorization == request.host # "github" => ~request.auth
MismatchLeavesInstalledApp == stage = "mismatch" => target = "old" /\ backup = Empty
SuccessfulInstallIsComplete == pc = "installed" => target = "new"
TargetIsAlwaysPresent == target # Empty
InterruptedHelperLeavesTarget == pc = "killed" => target # Empty
FailedHelperRestoresTarget == pc = "failed" => target = "old"
=============================================================================
