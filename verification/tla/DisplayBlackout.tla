-------------------------- MODULE DisplayBlackout ---------------------------
(* C = Sources/DeckBarCore/Store/DeckBarCoordinator.swift,
   P = Sources/DeckBarCore/Display/BuiltInPanelPolicy.swift,
   D = Sources/DeckBarMacOS/Display/MacDisplayBackend.swift,
   O = Sources/DeckBarMacOS/Display/SoftwareDimmingOverlayController.swift.
   One internal panel and initially one online external display. One request
   to suppress, then at most one cancellation or unplug refresh while the
   original request is suspended. Assume the refresh sees the unplug, hardware
   writes and window operations succeed and no further refresh intervenes. *)

(* requested/external/coordinatorBlack correspond to C.refreshDisplays,
   C.setExternalOnlyMode and C.reconcileBuiltInPanel. backlight/blackout
   are D.suppressBuiltInPanel and O.setBuiltInBlackout. pc tracks one async
   suppression call across the coordinator, backend and MainActor. *)
VARIABLES requested, external, coordinatorBlack, backlight, blackout, pc
vars == <<requested, external, coordinatorBlack, backlight, blackout, pc>>

Init ==
    /\ requested = FALSE /\ external = TRUE /\ coordinatorBlack = FALSE
    /\ backlight = "visible" /\ blackout = FALSE /\ pc = "idle"

(* The coordinator starts one suppressed-panel transition at a time. *)
RequestSuppression ==
    /\ pc = "idle" /\ external
    /\ requested' = TRUE /\ pc' = "backend"
    /\ UNCHANGED <<external, coordinatorBlack, backlight, blackout>>

(* The concurrent caller invalidates the current request. For this bound,
   requested and external summarize both the token and native topology. *)
CancelOrUnplug(cancellation) ==
    /\ pc \in {"backend", "window", "commit"}
    /\ requested /\ external /\ ~coordinatorBlack
    /\ requested' = ~cancellation /\ external' = cancellation
    /\ UNCHANGED <<coordinatorBlack, backlight, blackout, pc>>

(* Save the initial level and set the native backlight, then
   await the AppKit overlay. Native topology is checked at both stages. *)
ZeroBacklight ==
    /\ pc = "backend"
    /\ backlight' = IF requested /\ external THEN "zero" ELSE "visible"
    /\ pc' = IF requested /\ external THEN "window" ELSE "returned"
    /\ UNCHANGED <<requested, external, coordinatorBlack, blackout>>

ShowBlackout ==
    /\ pc = "window"
    /\ blackout' = (requested /\ external) /\ pc' = "commit"
    /\ UNCHANGED <<requested, external, coordinatorBlack, backlight>>

(* The checked restoration below summarizes backend compensation and the
   coordinator policy loop. No claim is made about the display mid-flight. *)
CommitSuppression ==
    /\ pc = "commit"
    /\ coordinatorBlack' = TRUE /\ pc' = "reconcile"
    /\ UNCHANGED <<requested, external, backlight, blackout>>

Reconcile ==
    /\ pc = "reconcile"
    /\ LET restore == ~requested \/ ~external
       IN /\ coordinatorBlack' = IF restore THEN FALSE ELSE coordinatorBlack
          /\ backlight' = IF restore THEN "visible" ELSE backlight
          /\ blackout' = IF restore THEN FALSE ELSE blackout
    /\ pc' = "returned"
    /\ UNCHANGED <<requested, external>>

Next == RequestSuppression \/ (\E cancellation \in BOOLEAN: CancelOrUnplug(cancellation))
        \/ ZeroBacklight \/ ShowBlackout \/ CommitSuppression \/ Reconcile
Spec == Init /\ [][Next]_vars

ObsoleteSuppressionLeavesPanelVisible ==
    pc = "returned" /\ (~requested \/ ~external) =>
        backlight = "visible" /\ ~blackout /\ ~coordinatorBlack
=============================================================================
