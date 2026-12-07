-------------------------- MODULE UpdaterInstallGate -------------------------
(* 5aa051dc7868f3c65c17ed9ece54bac2fa36e705 Sources/DeckBarCore/Update/AppUpdaterService.swift.
   Two callers, one live actor, one available offer. No new update checks
   after that offer. Calls can reenter while authentication/checksum awaits
   with state still .available. Scope is service admission, through return. *)
EXTENDS Naturals, FiniteSets

(* installing is S:39,135,169,172. state denotes the visible state of the
   offer at S:134,149,159,166,174. active records still-running invocations
   between the flag write at 135 and reset at 169/172. *)
VARIABLES installing, state, active
vars == <<installing, state, active>>
Callers == {"first", "second"}

Init ==
    /\ installing = FALSE /\ state = "available" /\ active = {}

(* S:133-139. The guard and flag write execute in the same actor turn. *)
Enter(caller) ==
    /\ ~installing /\ state = "available" /\ caller \notin active
    /\ installing' = TRUE /\ active' = active \cup {caller}
    /\ UNCHANGED state

(* S:143-168. Awaiting checksum precedes the first visible state transition.
   Download, verification and helper scheduling do not reopen admission. *)
Advance ==
    /\ active # {}
    /\ state \in {"available", "downloading", "verifying"}
    /\ state' = CASE state = "available" -> "downloading"
                  [] state = "downloading" -> "verifying"
                  [] OTHER -> "installing"
    /\ UNCHANGED <<installing, active>>

(* S:168-175. Either finish closes the active call. Success leaves the
   published state at .installing pending process quit. *)
Return(caller, success) ==
    /\ caller \in active
    /\ ~success \/ state = "installing"
    /\ installing' = FALSE /\ active' = active \ {caller}
    /\ state' = IF success THEN state ELSE "failed"

Next ==
    \/ Advance
    \/ \E caller \in Callers: Enter(caller)
    \/ \E caller \in active, success \in BOOLEAN: Return(caller, success)
Spec == Init /\ [][Next]_vars

SingleInstallPerService == Cardinality(active) <= 1
=============================================================================
