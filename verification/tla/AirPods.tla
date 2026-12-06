------------------------------ MODULE AirPods ------------------------------
(* E = MacOS/Peripherals/AirPods/AirPodsHighStereoEngine.swift;
   H = AirPodsAudioHardware.swift; K = AirPodsInputKeeper.swift (same directory);
   P = Core/Peripherals/AirPodsHighStereo.swift under Sources/DeckBar{MacOS,Core}.
   One continuously connected headset with present input, authorized instant mic,
   default idle policy, successful speaker volume calls, and no external HFP
   initiator. Initial state is the first enabled refresh with an allowed,
   idle A2DP headset (E:99-121,191-195). End at first sleep or shutdown.
   Thresholds use equivalence classes, with monotone age per HFP session. *)
EXTENDS Naturals

(* hal holds H:49-61, 73-99 property values plus the btfo request H:77-84.
   session and keeper are E:25-32,44,47. lifecycle abstracts enabled/sleeping
   at E:61-121. idle is the E:163/P:147-151 threshold. idleWindow is E:191-195
   retry gate. retry tracks two independent flags at E:45-46. scheduled
   is E:54,253-257 (positive default idle period).
   published is E:170,251,379-382 plus the HAL sample used for that publication.
   Published.requested and .restoration observe the format/volume writes. *)
VARIABLES hal, session, keeper, lifecycle, idle, idleWindow, retry, scheduled, published, cleanupPending
vars == <<hal, session, keeper, lifecycle, idle, idleWindow, retry, scheduled, published, cleanupPending>>
NoSession == [savedVolume |-> <<0, 0>>, entered |-> FALSE, keeperAttempted |-> FALSE, age |-> 0]
NoRestoration == <<<<0, 0>>, <<0, 0>>>>
Volumes == {<<2, 1>>, <<4, 3>>}
Report(state, requested, restoration) ==
    [state |-> state, allowed |-> hal.allowed, playing |-> hal.playing,
     profile |-> hal.profile, requested |-> requested, restoration |-> restoration]

Init ==
    /\ hal = [allowed |-> TRUE, playing |-> FALSE, profile |-> "a2dp",
              btfo |-> FALSE, volume |-> <<2, 1>>]
    /\ session = NoSession /\ keeper = FALSE /\ lifecycle = "awake"
    /\ idle = FALSE /\ idleWindow = FALSE /\ retry = [failed |-> FALSE, used |-> FALSE] /\ scheduled = TRUE
    /\ cleanupPending = FALSE
    /\ published = Report("preparing", FALSE, NoRestoration)

(* HAL/listener and idle conditions can change before the next queue turn.
   E:335-368 and 385-387; E:192-195 clock boundary. A planned HAL transition
   following the btfo write may land at a low rate or at >= 47,950 Hz. *)
Input(allowed, playing, volume, isIdle, window) ==
    /\ lifecycle = "awake"
    /\ hal' = [hal EXCEPT !.allowed = allowed, !.playing = playing, !.volume = volume]
    /\ idle' = isIdle /\ idleWindow' = window
    /\ UNCHANGED <<session, keeper, lifecycle, retry, scheduled, published, cleanupPending>>

ProfileArrives(profile) ==
    /\ lifecycle = "awake" /\ hal.btfo /\ hal.profile = "a2dp"
    /\ hal' = [hal EXCEPT !.profile = profile]
    /\ UNCHANGED <<session, keeper, lifecycle, idle, idleWindow, retry, scheduled, published, cleanupPending>>

Blocked == ~hal.allowed
IdlePause == idle /\ ~hal.playing

(* E:288-325 and K:28-34. disableOK = the disable call is accepted and
   the profile becomes a2dp within the wait. Failure represents a rejected
   AudioObjectSetPropertyData call with no profile change. E drops its own
   session and IOProc reference in both branches. A release with no
   session leaves pending cleanup intact. disableOK includes the immediate
   retry. Further refreshes retry a tracked failure. *)
Release(disableOK, late) ==
    /\ session.age # 3 \/ late
    /\ session' = NoSession
    /\ keeper' = FALSE
    /\ cleanupPending' = IF session = NoSession THEN cleanupPending ELSE ~disableOK
    /\ IF session = NoSession THEN UNCHANGED hal ELSE
        LET restore == IF late /\ session.entered /\ hal.profile # "a2dp"
                       THEN hal.volume ELSE session.savedVolume
        IN hal' = [hal EXCEPT !.btfo = IF disableOK THEN FALSE ELSE @,
                              !.profile = IF disableOK THEN "a2dp" ELSE @,
                              !.volume = restore]

(* E:69-75, 92-97, 129-133, 370-376. Sleep publishes a paused snapshot;
   shutdown tears down without publishing an off snapshot. *)
Suspend(destination, disableOK, late) ==
    /\ lifecycle = "awake"
    /\ lifecycle' = destination
    /\ Release(disableOK, late)
    /\ scheduled' = FALSE /\ idleWindow' = FALSE
    /\ published' = IF destination = "sleep" THEN Report("pausedForSleep", FALSE, NoRestoration) ELSE published
    /\ UNCHANGED <<idle, retry>>

(* P:144-151 and E:178-187. HID refresh resets recovery and schedules
   another read in two seconds. Idle release also schedules a recheck. *)
ReleaseRefresh(disableOK, late) ==
    /\ lifecycle = "awake"
    /\ Blocked \/ IdlePause
    /\ Release(disableOK, late)
    /\ scheduled' = TRUE /\ idleWindow' = FALSE
    /\ retry' = IF Blocked THEN [failed |-> FALSE, used |-> FALSE] ELSE retry
    /\ published' = Report(IF Blocked THEN "blockedByBluetoothHID" ELSE "pausedForIdle", FALSE, NoRestoration)
    /\ UNCHANGED <<lifecycle, idle>>

(* P:152-163 and E:188-205,246-249,260-273. The current HAL guard
   and the earlier discovery sample agree in this slice. Writes can fail. *)
EngageRefresh(success) ==
    /\ lifecycle = "awake" /\ ~Blocked /\ ~IdlePause
    /\ session = NoSession /\ hal.profile = "a2dp"
    /\ LET writes == ~hal.playing /\ idleWindow /\ ~retry.failed /\ ~cleanupPending
           engaged == writes /\ success
           state == IF hal.playing THEN "waitingForPlayback"
                    ELSE IF retry.failed \/ (writes /\ ~success) THEN "transitionFailed"
                    ELSE "preparing"
       IN /\ session' = IF engaged THEN [savedVolume |-> hal.volume, entered |-> FALSE,
                                         keeperAttempted |-> FALSE, age |-> 0] ELSE NoSession
          /\ hal' = [hal EXCEPT !.btfo = IF engaged THEN TRUE ELSE @]
          /\ published' = Report(state, writes, NoRestoration)
          /\ retry' = [retry EXCEPT !.failed = IF hal.playing THEN FALSE ELSE @ \/ (writes /\ ~success)]
    /\ keeper' = FALSE /\ scheduled' = TRUE
    /\ idleWindow' = IF hal.playing THEN FALSE ELSE idleWindow
    /\ UNCHANGED <<lifecycle, idle, cleanupPending>>

(* P:156-159 and E:159-161,209-249; an orphaned hardware HFP profile (e.g.
   failed release) has no software session, and cannot start the keeper. *)
WaitWithoutSession ==
    /\ lifecycle = "awake" /\ ~Blocked /\ ~IdlePause
    /\ session = NoSession /\ hal.profile # "a2dp"
    /\ published' = Report(IF hal.profile = "high" THEN "waitingForMic" ELSE "lowStereo", FALSE, NoRestoration)
    /\ keeper' = FALSE /\ idleWindow' = FALSE /\ scheduled' = TRUE
    /\ UNCHANGED <<hal, session, lifecycle, idle, retry, cleanupPending>>

(* E:209-239, 276-285. Ages 0, 1, 2 and 3 group <0.06, 0.06 through
   the early window, the settled window and >=0.95 seconds. The first
   HFP refresh enters at age 0. At exactly 0.4 either guard can fire.
   Successful scalar-pair writes are a bounded assumption. *)
ObserveSession(age, startOK, inputBusy) ==
    /\ lifecycle = "awake" /\ ~Blocked /\ ~IdlePause
    /\ session # NoSession
    /\ age \in IF session.entered THEN session.age..3 ELSE {0}
    /\ \/ hal.profile = "a2dp"
       \/ hal.profile = "high"
       \/ ~(age >= 2 /\ ~hal.playing /\ ~inputBusy /\ ~retry.used)
    /\ LET handsFree == hal.profile # "a2dp"
           early == age <= 1
           restore == handsFree /\ early /\ hal.volume # session.savedVolume
           attempt == hal.profile = "high" /\ age >= 1 /\ ~session.keeperAttempted /\ ~keeper
           output == IF restore THEN session.savedVolume ELSE hal.volume
       IN /\ hal' = [hal EXCEPT !.volume = output]
          /\ session' = [session EXCEPT !.entered = handsFree \/ @,
                                        !.keeperAttempted = @ \/ attempt,
                                        !.age = age]
          /\ keeper' = (hal.profile = "high" /\ (keeper \/ (attempt /\ startOK)))
          /\ published' = Report(CASE hal.profile = "a2dp" -> "preparing"
                                     [] hal.profile = "high" -> "highStereo"
                                     [] OTHER -> "lowStereo", FALSE,
                                    IF restore THEN <<session.savedVolume, output>> ELSE NoRestoration)
    /\ scheduled' = TRUE /\ idleWindow' = FALSE
    /\ UNCHANGED <<lifecycle, idle, retry, cleanupPending>>

(* E:228-244. The low-rate retry is once per uninterrupted recovery epoch.
   An a2dp transition timeout is latched until the source resets the latch. *)
Recover(disableOK, late) ==
    /\ lifecycle = "awake" /\ ~Blocked /\ ~IdlePause
    /\ session # NoSession
    /\ \/ hal.profile = "a2dp"
       \/ hal.profile = "low" /\ session.entered /\ ~hal.playing /\ ~retry.used
    /\ Release(disableOK, late)
    /\ retry' = IF hal.profile = "a2dp" THEN [retry EXCEPT !.failed = TRUE]
              ELSE [retry EXCEPT !.used = TRUE]
    /\ published' = Report(IF hal.profile = "a2dp" THEN "transitionFailed" ELSE "lowStereo", FALSE, NoRestoration)
    /\ scheduled' = TRUE /\ idleWindow' = FALSE
    /\ UNCHANGED <<lifecycle, idle>>

RetryRelease ==
    /\ lifecycle = "awake" /\ cleanupPending
    /\ cleanupPending' = FALSE
    /\ hal' = [hal EXCEPT !.btfo = FALSE, !.profile = "a2dp"]
    /\ UNCHANGED <<session, keeper, lifecycle, idle, idleWindow, retry, scheduled, published>>

Next ==
    \/ RetryRelease
    \/ \E allowed, playing, isIdle, window \in BOOLEAN, volume \in Volumes:
          Input(allowed, playing, volume, isIdle, window)
    \/ \E profile \in {"low", "high"}: ProfileArrives(profile)
    \/ \E destination \in {"sleep", "off"}, ok, late \in BOOLEAN: Suspend(destination, ok, late)
    \/ \E ok, late \in BOOLEAN: ReleaseRefresh(ok, late) \/ Recover(ok, late)
    \/ \E ok \in BOOLEAN: EngageRefresh(ok)
    \/ WaitWithoutSession
    \/ \E age \in 0..3, ok, busy \in BOOLEAN: ObserveSession(age, ok, busy)

Spec == Init /\ [][Next]_vars

NoHighStereoForBlockedSample == published.state = "highStereo" => published.allowed /\ published.profile = "high"
NoFormatWriteDuringPlayback == published.requested => ~published.playing
SuspensionClearsLocalResources == lifecycle # "awake" => session = NoSession /\ ~keeper
IdleClearsLocalResources == published.state = "pausedForIdle" => session = NoSession /\ ~keeper
EarlyRefreshRestoresBothChannels == published.restoration # NoRestoration
    => published.restoration[1] = published.restoration[2]
HIDBlockStopsScheduling == published.state = "blockedByBluetoothHID" => ~scheduled
SuspensionClearsHALFormat == lifecycle # "awake" => ~hal.btfo
SuspensionClearsOrTracksHALFormat == lifecycle # "awake" => ~hal.btfo \/ cleanupPending
=============================================================================
