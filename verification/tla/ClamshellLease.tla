--------------------------- MODULE ClamshellLease ---------------------------
(* c9273d5. C = Sources/DeckBarCore/Store/DeckBarCoordinator.swift,
   P = Sources/DeckBarCore/Clamshell/ClamshellSafetyController.swift,
   H = Sources/DeckBarMacOS/PrivilegedHelper/DeckBarPowerHelper.swift,
   B = Sources/DeckBarMacOS/PrivilegedHelper/MacClamshellBackend.swift,
   A = Sources/DeckBarMacOS/UI/DeckBarAppModel.swift.
   Start after successful arming and its XPC reply. The app remains running,
   no toggles occur, power and temperature stay safe, and pmset succeeds. *)

(* armed is C:262,275-277. helperArmed is H:56,152. elapsed observes the
   30-second lease boundary in H:54-57,145-148. checkedAfterRelease records
   at least one normal app safety pass after watchdog disarm was committed. *)
VARIABLES armed, helperArmed, elapsed, checkedAfterRelease
vars == <<armed, helperArmed, elapsed, checkedAfterRelease>>

Init ==
    /\ armed = TRUE /\ helperArmed = TRUE /\ elapsed = FALSE /\ checkedAfterRelease = FALSE

(* The app's periodic evaluator does not call B:64-81 to renew the lease.
   H:148 compares wall-clock time to the expiration captured at arming. *)
Deadline ==
    /\ ~elapsed
    /\ elapsed' = TRUE
    /\ UNCHANGED <<armed, helperArmed, checkedAfterRelease>>

(* H:142-155. The helper's successful pmset operation and state publication
   can happen independently of the app's next safety pass. This action
   observes the completed helper disarm. *)
WatchdogDisarms ==
    /\ elapsed /\ helperArmed
    /\ helperArmed' = FALSE
    /\ UNCHANGED <<armed, elapsed, checkedAfterRelease>>

(* A:212-220 and C:337-349 call the safety evaluator. C:259 only queries
   registration (B:18-31). C:260-267 reads cached armed and omits
   watchdogDidExpire, whose default in ClamshellTypes.swift:49-65 is false.
   P:68-69 therefore returns .none, and C:271-273 leaves armed untouched. *)
EvaluateAndPublish ==
    /\ checkedAfterRelease' = (checkedAfterRelease \/ ~helperArmed)
    /\ UNCHANGED <<armed, helperArmed, elapsed>>

Next == Deadline \/ WatchdogDisarms \/ EvaluateAndPublish
Spec == Init /\ [][Next]_vars

ArmedStateMatchesHelperAfterSafetyPass == checkedAfterRelease => armed = helperArmed
=============================================================================
