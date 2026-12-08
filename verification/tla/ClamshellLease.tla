--------------------------- MODULE ClamshellLease ---------------------------
(* C = Sources/DeckBarCore/Store/DeckBarCoordinator.swift,
   P = Sources/DeckBarCore/Clamshell/ClamshellSafetyController.swift,
   H = Sources/DeckBarMacOS/PrivilegedHelper/DeckBarPowerHelper.swift,
   B = Sources/DeckBarMacOS/PrivilegedHelper/MacClamshellBackend.swift,
   A = Sources/DeckBarMacOS/UI/DeckBarAppModel.swift.
   Start after successful arming and its XPC reply. The app remains running,
   no toggles occur, power and temperature stay safe, and pmset succeeds. *)

(* armed is the coordinator state; helperArmed is the helper's committed
   leaseExpiresAt presence. elapsed observes the 30-second deadline.
   checkedAfterRelease records
   at least one normal app safety pass after watchdog disarm was committed. *)
VARIABLES armed, helperArmed, elapsed, checkedAfterRelease, awake
vars == <<armed, helperArmed, elapsed, checkedAfterRelease, awake>>

Init ==
    /\ armed = TRUE /\ helperArmed = TRUE /\ elapsed = FALSE /\ checkedAfterRelease = FALSE /\ awake = TRUE

(* The periodic evaluator queries the helper and does not renew the lease.
   watchdogDidExpire compares wall time to the expiration set at arming. *)
Deadline ==
    /\ ~elapsed
    /\ elapsed' = TRUE
    /\ UNCHANGED <<armed, helperArmed, checkedAfterRelease, awake>>

(* watchdogDidExpire serializes pmset and lease publication with XPC
   queries. This action observes the completed helper disarm. *)
WatchdogDisarms ==
    /\ elapsed /\ helperArmed
    /\ helperArmed' = FALSE
    /\ UNCHANGED <<armed, elapsed, checkedAfterRelease, awake>>

(* DeckBarCoordinator.applyClamshellSafety queries the live XPC state when
   locally armed. The connected helper reports its completed watchdog disarm. *)
EvaluateAndPublish ==
    /\ awake
    /\ checkedAfterRelease' = (checkedAfterRelease \/ ~helperArmed)
    /\ armed' = helperArmed
    /\ UNCHANGED <<helperArmed, elapsed, awake>>

(* A.updatePowerSchedule pauses during system sleep. The lease
   deadline and helper watchdog remain independent of the app timer. *)
ChangeSystemSleep ==
    /\ awake' = ~awake
    /\ UNCHANGED <<armed, helperArmed, elapsed, checkedAfterRelease>>

Next == Deadline \/ WatchdogDisarms \/ EvaluateAndPublish \/ ChangeSystemSleep
Spec == Init /\ [][Next]_vars

ArmedStateMatchesHelperAfterSafetyPass == checkedAfterRelease => armed = helperArmed
=============================================================================
