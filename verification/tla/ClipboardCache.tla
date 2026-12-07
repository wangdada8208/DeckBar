--------------------------- MODULE ClipboardCache --------------------------
(* MacClipboardMonitor.reconcileCache runs on MainActor with pin mutations.
   The modeled file is one candidate under the 20 MiB quota. Other pinned
   files account for the remaining space. A successful unlink is modeled
   here; Clipboard.tla checks tracking and retry of failed unlinks.
   Up to two pin snapshots join one serial persistence queue. *)
EXTENDS Naturals

(* pin is the S:110-117 mutation, exists represents the monitored thumbnail path.
   referenced is whether the image still has a live store entry. quotaPending
   is the pending MainActor quota pass. submitted bounds the number of M:250-272 calls after ingestion. writes
   holds captured entriesSnapshot pins, and savedPin is the last atomic JSON
   write. The ingestion's JSON write has already completed in this slice. *)
VARIABLES pin, exists, referenced, quotaPending, submitted, writes, savedPin
vars == <<pin, exists, referenced, quotaPending, submitted, writes, savedPin>>

Init ==
    /\ pin = FALSE /\ exists = TRUE /\ referenced = TRUE /\ quotaPending = TRUE
    /\ submitted = 0 /\ writes = {} /\ savedPin = FALSE

(* M:68-72 and 250-272; the actor changes the pin then snapshots the store,
   with no suspension between those operations. *)
ToggleAndQueuePersistence ==
    /\ submitted < 2 /\ referenced
    /\ submitted' = submitted + 1
    /\ pin' = ~pin
    /\ writes' = writes \cup {[generation |-> submitted', pin |-> pin']}
    /\ UNCHANGED <<exists, referenced, quotaPending, savedPin>>

(* The serial DispatchQueue commits snapshots in submission order. *)
Persist(snapshot) ==
    /\ \A other \in writes: snapshot.generation <= other.generation
    /\ writes' = writes \ {snapshot}
    /\ savedPin' = snapshot.pin
    /\ UNCHANGED <<pin, exists, referenced, quotaPending, submitted>>

(* Candidate choice reads pin and drops store references before unlink,
   without suspending on the actor between these steps. *)
Trim ==
    /\ quotaPending
    /\ exists' = IF pin THEN exists ELSE FALSE
    /\ referenced' = IF pin THEN referenced ELSE FALSE
    /\ quotaPending' = FALSE
    /\ UNCHANGED <<pin, submitted, writes, savedPin>>

Next == ToggleAndQueuePersistence \/ (\E snapshot \in writes: Persist(snapshot)) \/ Trim
Spec == Init /\ [][Next]_vars

PinnedFileSurvivesTrim == pin => exists
ReferencedImageHasThumbnail == referenced => exists
LatestPinSurvivesPersistence == writes = {} => savedPin = pin
=============================================================================
