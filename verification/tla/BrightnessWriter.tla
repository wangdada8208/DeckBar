-------------------------- MODULE BrightnessWriter --------------------------
(* c9273d5. W = Sources/DeckBarCore/Store/LatestValueWriter.swift,
   A = Sources/DeckBarMacOS/UI/DeckBarAppModel.swift:783-810,
   C = Sources/DeckBarCore/Store/DeckBarCoordinator.swift:65-70.
   One existing display and one brightness control. Levels stand for distinct
   normalized targets, with 0 also a valid initial level. No topology changes. *)
EXTENDS Naturals

(* pending/inFlight/worker correspond to W:4-5, 15-23; optimistic to A:786-788,
   805; applied to the last successful logical write (C:69-70). desired and
   lastSucceeded are observations of the last accepted submit and write result. *)
VARIABLES pending, inFlight, worker, optimistic, applied, desired, lastSucceeded
vars == <<pending, inFlight, worker, optimistic, applied, desired, lastSucceeded>>
None == 3
Levels == 0..2

Init ==
    /\ pending = None /\ inFlight = None /\ worker = FALSE
    /\ optimistic = None /\ applied = 0 /\ desired = 0 /\ lastSucceeded = TRUE

(* A:783-789 and W:15-17. No suspension before the worker is booked. *)
Submit(value) ==
    /\ value # optimistic
    /\ pending' = value
    /\ optimistic' = value /\ desired' = value /\ worker' = TRUE
    /\ UNCHANGED <<inFlight, applied, lastSucceeded>>

(* W:18-19 and 22-23. These execute in the same MainActor slice as the
   preceding iteration's return, except on the initial scheduled task. *)
Take(value) ==
    /\ inFlight' = value
    /\ pending' = None
    /\ worker' = (value # None)
    /\ optimistic' = IF value = None THEN None ELSE optimistic

Start ==
    /\ worker /\ inFlight = None
    /\ Take(pending)
    /\ UNCHANGED <<applied, desired, lastSucceeded>>

(* W:19-23; A:791-810. The write awaits and can fail. The first model step
   permitted after it resumes includes the next removeValue or didDrain. *)
Finish(success) ==
    /\ inFlight # None
    /\ LET next == IF success /\ pending = inFlight THEN None ELSE pending IN Take(next)
    /\ applied' = IF success THEN inFlight ELSE applied
    /\ lastSucceeded' = success
    /\ UNCHANGED desired

Next == (\E value \in Levels: Submit(value)) \/ Start \/ (\E success \in BOOLEAN: Finish(success))
Spec == Init /\ [][Next]_vars

SuccessfulDrainKeepsLatest == ~worker /\ lastSucceeded => applied = desired
EveryDrainKeepsLatest == ~worker => applied = desired
=============================================================================
