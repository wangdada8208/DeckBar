---------------------------- MODULE AirPodsVolume ---------------------------
(* c9273d5 AirPodsAudioHardware.setVolume, lines 102-112. The left and
   right scalars are both settable, and the first left write succeeds.
   Start after the first profile guard and prior-left read (103-107),
   with an asymmetric prior and desired pair. Allow A2DP to arrive once,
   between separate HAL calls, preserving scalar values in this scenario. *)

Prior == <<2, 1>>
Desired == <<5, 3>>
(* profile, level are the externally visible HAL properties, pc is the
   statement position, rightFailed observes the 109 right-channel result. *)
VARIABLES profile, level, pc, rightFailed
vars == <<profile, level, pc, rightFailed>>

Init ==
    /\ profile = "hfp" /\ level = Prior /\ pc = "left" /\ rightFailed = FALSE

WriteLeft ==
    /\ pc = "left"
    /\ level' = [level EXCEPT ![1] = Desired[1]] /\ pc' = "recheck"
    /\ UNCHANGED <<profile, rightFailed>>

(* E.g. HFP ends while CoreAudio properties are queried. There is no Swift
   suspension here, but the device's profile is not owned by the queue. *)
ProfileChange ==
    /\ profile = "hfp"
    /\ profile' = "a2dp"
    /\ UNCHANGED <<level, pc, rightFailed>>

ReadProfile ==
    /\ pc = "recheck"
    /\ pc' = IF profile = "hfp" THEN "right" ELSE "returned"
    /\ UNCHANGED <<profile, level, rightFailed>>

WriteRight(success) ==
    /\ pc = "right"
    /\ level' = IF success THEN [level EXCEPT ![2] = Desired[2]] ELSE level
    /\ pc' = IF success THEN "returned" ELSE "restore"
    /\ rightFailed' = ~success
    /\ UNCHANGED profile

(* Line 110. The undo can fail at the HAL boundary, but this slice bounds
   it to success. The mismatch branch above does not reach this call. *)
RestoreLeft ==
    /\ pc = "restore"
    /\ level' = [level EXCEPT ![1] = Prior[1]] /\ pc' = "returned"
    /\ UNCHANGED <<profile, rightFailed>>

Next == WriteLeft \/ ProfileChange \/ ReadProfile \/ (\E success \in BOOLEAN: WriteRight(success)) \/ RestoreLeft
Spec == Init /\ [][Next]_vars

ReturnedPairIsConsistent == pc = "returned" => level \in {Prior, Desired}
RightWriteFailureRestoresLeft == pc = "returned" /\ rightFailed => level = Prior
=============================================================================
