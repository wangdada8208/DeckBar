-------------------------- MODULE DisplayBlackout ---------------------------
(* c9273d5. C = Sources/DeckBarCore/Store/DeckBarCoordinator.swift,
   P = Sources/DeckBarCore/Display/BuiltInPanelPolicy.swift,
   D = Sources/DeckBarMacOS/Display/MacDisplayBackend.swift,
   O = Sources/DeckBarMacOS/Display/SoftwareDimmingOverlayController.swift.
   One internal panel and initially one online external display. One request
   to suppress, then at most one cancellation or unplug refresh while the
   original request is suspended. Assume the refresh sees the unplug, hardware
   writes and window operations succeed and no further refresh intervenes. *)

(* requested/external/coordinatorBlack correspond to C:52,114-116,394-409.
   backlight/blackout are D:211-220 and O:42-54. pc tracks one async
   suppression call across the Coordinator, backend and MainActor. *)
VARIABLES requested, external, coordinatorBlack, backlight, blackout, pc
vars == <<requested, external, coordinatorBlack, backlight, blackout, pc>>

Init ==
    /\ requested = FALSE /\ external = TRUE /\ coordinatorBlack = FALSE
    /\ backlight = "visible" /\ blackout = FALSE /\ pc = "idle"

(* C:114-116,394-404 and P:16-21. The original call awaits the backend
   before publishing the new coordinator suppression state. *)
RequestSuppression ==
    /\ pc = "idle" /\ external
    /\ requested' = TRUE /\ pc' = "backend"
    /\ UNCHANGED <<external, coordinatorBlack, backlight, blackout>>

(* C:49-55,114-116 and P:23-28. A concurrent call sees suppression
   .none and has no restore to dispatch. Listing success is summarized by
   the moment the unplugged display list is assigned to state.displays. *)
CancelOrUnplug(cancellation) ==
    /\ pc \in {"backend", "window", "commit"}
    /\ requested /\ external /\ ~coordinatorBlack
    /\ requested' = ~cancellation /\ external' = cancellation
    /\ UNCHANGED <<coordinatorBlack, backlight, blackout, pc>>

(* D:199-220. Save the initial level and set the native backlight, then
   await the AppKit overlay. No competing brightness writes in this slice. *)
ZeroBacklight ==
    /\ pc = "backend"
    /\ backlight' = "zero" /\ pc' = "window"
    /\ UNCHANGED <<requested, external, coordinatorBlack, blackout>>

ShowBlackout ==
    /\ pc = "window"
    /\ blackout' = TRUE /\ pc' = "commit"
    /\ UNCHANGED <<requested, external, coordinatorBlack, backlight>>

(* D:221-223 and C:403-404 publish without re-evaluating policy. *)
CommitSuppression ==
    /\ pc = "commit"
    /\ coordinatorBlack' = TRUE /\ pc' = "returned"
    /\ UNCHANGED <<requested, external, backlight, blackout>>

Next == RequestSuppression \/ (\E cancellation \in BOOLEAN: CancelOrUnplug(cancellation))
        \/ ZeroBacklight \/ ShowBlackout \/ CommitSuppression
Spec == Init /\ [][Next]_vars

ObsoleteSuppressionLeavesPanelVisible ==
    pc = "returned" /\ (~requested \/ ~external) =>
        backlight = "visible" /\ ~blackout /\ ~coordinatorBlack
=============================================================================
