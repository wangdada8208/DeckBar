----------------------------- MODULE MouseScroll ---------------------------
(* c9273d5. M = Sources/DeckBarMacOS/Peripherals/MacMouseScrollController.swift,
   C = Sources/DeckBarCore/Peripherals/MouseScrollEngine.swift.
   One main run loop and one serial timer queue; permission and tap installation
   always succeed. Wheel payloads are nonzero and otherwise opaque. Model an
   emitting timer tick and the subsequent post, with no timer math or tick
   count bound. Direct dispatch does not require the tap to be installed. *)
EXTENDS Naturals

(* reverse/smooth/tap/timer are M:27-37. pendingPost is the nonzero emitX/Y
   kept in locals after unlock (M:198-229); post is an observation of the event
   source marker and tap settings at M:240-241. event/decision observe the
   last handler's input flags and actual branch in M:129-177 / C:68-89. *)
VARIABLES reverse, smooth, tap, timer, pendingPost, post, event, decision
vars == <<reverse, smooth, tap, timer, pendingPost, post, event, decision>>
Input(c, phase, momentum, synthetic) ==
    [continuous |-> c, phase |-> phase, momentum |-> momentum, tagged |-> synthetic]
Trackpad(input) == input.continuous \/ input.phase \/ input.momentum

Init ==
    /\ reverse = FALSE /\ smooth = FALSE /\ tap = FALSE /\ timer = FALSE /\ pendingPost = FALSE
    /\ post = [sent |-> FALSE, tagged |-> FALSE, smooth |-> FALSE]
    /\ event = Input(FALSE, FALSE, FALSE, FALSE) /\ decision = "pass"

(* M:43-70,110-120; C:22-24. Configuration and real event handling are on
   the main run loop. A timer tick sees the new locked settings after this. *)
Configure(r, s) ==
    /\ reverse' = r /\ smooth' = s /\ tap' = (r \/ s)
    /\ timer' = (s /\ timer)
    /\ UNCHANGED <<pendingPost, post, event, decision>>

(* C:76-88; M:149-176. Synthetic inputs have the observed magic; real
   trackpad phases are modeled by whether they are nonzero. *)
Handle(input) ==
    /\ tap
    /\ event' = input
    /\ decision' = IF input.tagged \/ ~(reverse \/ smooth) \/ Trackpad(input) THEN "pass"
                   ELSE IF smooth THEN "enqueue" ELSE "reverse"
    /\ timer' = (timer \/ decision' = "enqueue")
    /\ UNCHANGED <<reverse, smooth, tap, pendingPost, post>>

(* M:203-229. An emitting tick observed while the timer exists; both a
   final fractional flush and a non-final integral emission are admitted.
   Tick's only exported effect in this slice is its nonzero local output. *)
Tick(final) ==
    /\ timer /\ ~pendingPost
    /\ timer' = ~final /\ pendingPost' = TRUE
    /\ UNCHANGED <<reverse, smooth, tap, post, event, decision>>

(* M:229-241. setIntegerValueField and post run after releasing stateLock;
   configuration can reset/cancel between Tick and Post. *)
Post ==
    /\ pendingPost
    /\ post' = [sent |-> TRUE, tagged |-> TRUE, smooth |-> smooth]
    /\ pendingPost' = FALSE
    /\ UNCHANGED <<reverse, smooth, tap, timer, event, decision>>

Next ==
    \/ \E r, s \in BOOLEAN: Configure(r, s)
    \/ \E c, phase, m, synthetic \in BOOLEAN: Handle(Input(c, phase, m, synthetic))
    \/ \E final \in BOOLEAN: Tick(final)
    \/ Post
Spec == Init /\ [][Next]_vars

TrackpadPassesThrough == Trackpad(event) => decision = "pass"
SyntheticBypassesProcessing == event.tagged => decision = "pass"
AllPostsAreTagged == post.sent => post.tagged
BothSwitchesOffTearsDownTap == ~reverse /\ ~smooth => ~tap /\ ~timer
NoSmoothPostAfterDisable == post.sent => post.smooth
=============================================================================
