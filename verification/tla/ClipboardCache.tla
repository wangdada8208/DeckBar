--------------------------- MODULE ClipboardCache --------------------------
(* c9273d5. M = Sources/DeckBarMacOS/Clipboard/MacClipboardMonitor.swift;
   S = Sources/DeckBarCore/Clipboard/ClipboardHistoryStore.swift.
   Start immediately after a successful image ingestion with an unpinned
   monitored file and its quota task queued. Other older pinned thumbnails
   consume enough space for quota to remove this one candidate (M:11-13,
   278-306). The model considers two pin changes and two outstanding JSON
   snapshots from M:58-63,243-253. Use successful file operations only. *)
EXTENDS Naturals

(* pin is the S:102 mutation, exists represents the monitored thumbnail path.
   quotaPin is the frozen M:280 snapshot. quotaPending is the M:282 detached
   job. submitted bounds the number of M:243 calls after ingestion. writes
   holds captured entriesSnapshot pins, and savedPin is the last atomic JSON
   write. The ingestion's JSON write has already completed in this slice. *)
VARIABLES pin, exists, quotaPin, quotaPending, submitted, writes, savedPin
vars == <<pin, exists, quotaPin, quotaPending, submitted, writes, savedPin>>

Init ==
    /\ pin = FALSE /\ exists = TRUE /\ quotaPin = FALSE /\ quotaPending = TRUE
    /\ submitted = 0 /\ writes = {} /\ savedPin = FALSE

(* M:58-63 and 243-250; the actor changes the pin then snapshots the store,
   with no suspension between those operations. *)
ToggleAndQueuePersistence ==
    /\ submitted < 2
    /\ submitted' = submitted + 1
    /\ pin' = ~pin
    /\ writes' = writes \cup {[generation |-> submitted', pin |-> pin']}
    /\ UNCHANGED <<exists, quotaPin, quotaPending, savedPin>>

(* M:246-252. Atomic write protects each JSON file from a partial write.
   Two independent detached jobs can reach their writes in either order. *)
Persist(snapshot) ==
    /\ writes' = writes \ {snapshot}
    /\ savedPin' = snapshot.pin
    /\ UNCHANGED <<pin, exists, quotaPin, quotaPending, submitted>>

(* M:280,296-306. Enumeration uses the captured pin list, and removeItem
   has no synchronization with the MainActor store. *)
Trim ==
    /\ quotaPending
    /\ exists' = IF quotaPin THEN exists ELSE FALSE
    /\ quotaPending' = FALSE
    /\ UNCHANGED <<pin, quotaPin, submitted, writes, savedPin>>

Next == ToggleAndQueuePersistence \/ (\E snapshot \in writes: Persist(snapshot)) \/ Trim
Spec == Init /\ [][Next]_vars

PinnedFileSurvivesTrim == pin => exists
ReferencedImageHasThumbnail == exists
LatestPinSurvivesPersistence == writes = {} => savedPin = pin
=============================================================================
