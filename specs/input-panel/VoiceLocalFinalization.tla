------------------------- MODULE VoiceLocalFinalization -------------------------
EXTENDS Integers, Sequences, FiniteSets

CONSTANTS MaxRounds, MaxEdits, MaxRestarts, Fault

VARIABLES round, body, intents, cursor, preview, delivery, waiting,
          releasedAt, restartWanted, starts, pending, reply, activated, stale, capture

vars == <<round, body, intents, cursor, preview, delivery, waiting,
          releasedAt, restartWanted, starts, pending, reply, activated, stale, capture>>

Words == {"speech", "more"}
NoPreview == ""
NoDelivery == [word |-> NoPreview, allowed |-> FALSE]
NoRestart == -1
InsertKinds == {"key", "local", "final"}
Kinds == InsertKinds \cup {"edit", "delete"}
\* These marks only establish ordering in reachability witnesses.
Replies == {"none", "aborted", "before-local", "after-local",
            "after-final", "failure", "retry-key", "retry-cursor", "old-success",
            "stale-preview", "stale-final", "recovered-key", "recovered-cursor", "voice-on",
            "heard-after-key", "heard-after-cursor", "heard-after-voice-on"}

Intent(kind, text, target, slot) ==
    [kind |-> kind, text |-> text, target |-> target, slot |-> slot]
Token(id, text) == [id |-> id, text |-> text]

TypeOK ==
    /\ round \in 1..MaxRounds
    /\ intents \in Seq([kind: Kinds, text: Words \cup {"key", "edited", ""},
                       target: 0..MaxEdits, slot: 0..MaxEdits])
    /\ Len(intents) <= MaxEdits
    /\ body \in Seq([id: 1..MaxEdits, text: Words \cup {"key", "edited"}])
    /\ Len(body) <= Len(intents)
    /\ cursor \in 0..Len(body)
    /\ preview \in Words \cup {NoPreview}
    /\ delivery \in [word: Words \cup {NoPreview}, allowed: BOOLEAN]
    /\ waiting \in BOOLEAN
    /\ releasedAt \in 0..Len(intents)
    /\ restartWanted \in BOOLEAN
    /\ starts \in 0..MaxRestarts
    /\ pending \in [1..MaxRounds -> NoRestart..MaxEdits]
    /\ reply \in Replies
    /\ activated \in [1..MaxRounds -> BOOLEAN]
    /\ stale \in BOOLEAN
    /\ capture \in {"listening", "failed", "off"}

Init ==
    /\ round = 1
    /\ body = <<>>
    /\ intents = <<>>
    /\ cursor = 0
    /\ preview = NoPreview
    /\ delivery = NoDelivery
    /\ waiting = FALSE
    /\ releasedAt = 0
    /\ restartWanted = FALSE
    /\ starts = 0
    /\ pending = [r \in 1..MaxRounds |-> NoRestart]
    /\ reply = "none"
    /\ activated = [r \in 1..MaxRounds |-> FALSE]
    /\ stale = FALSE
    /\ capture = "listening"

\* Independent expectations: replay which input identities survive the user's
\* edits, then derive their text and ordering from the original intent records.
Indexes == 1..Len(intents)
Last(ids) == IF ids = {} THEN 0 ELSE CHOOSE id \in ids : \A other \in ids : other <= id
Changes(id, kind) == {i \in Indexes : intents[i].target = id /\ intents[i].kind = kind}
LastLocal == Last({i \in Indexes : intents[i].kind = "local"})
LastFinal == Last({i \in Indexes : intents[i].kind = "final"})
ShouldWait == LastLocal > releasedAt /\ LastLocal > LastFinal

Retained == {i \in Indexes : intents[i].kind \in InsertKinds
                             /\ intents[i].text # ""
                             /\ Changes(i, "delete") = {}}
IntendedText(id) ==
    LET edit == Last(Changes(id, "edit"))
    IN IF edit = 0 THEN intents[id].text ELSE intents[edit].text

\* Reconstruct positions from user-supplied insertion slots and removals.
RECURSIVE PositionAfter(_, _)
PositionAfter(id, step) ==
    IF step < id THEN 0
    ELSE IF step = id THEN intents[id].slot + 1
    ELSE LET previous == PositionAfter(id, step - 1)
             event == intents[step]
         IN CASE event.kind \in InsertKinds /\ event.text # "" ->
                     IF previous > event.slot THEN previous + 1 ELSE previous
              [] event.kind = "delete" ->
                     LET removed == PositionAfter(event.target, step - 1)
                     IN IF id = event.target THEN 0
                        ELSE IF previous > removed THEN previous - 1 ELSE previous
              [] OTHER -> previous

ExpectedBody ==
    [position \in 1..Cardinality(Retained) |->
        LET id == CHOOSE i \in Retained : PositionAfter(i, Len(intents)) = position
        IN Token(id, IntendedText(id))]

BodyFollowsEdits == body = ExpectedBody
WaitFollowsEvents == waiting = ShouldWait
PreviewSuppressed == delivery.word # NoPreview /\ ~delivery.allowed => preview = NoPreview
PreviewResumes == delivery.word # NoPreview /\ delivery.allowed => preview = delivery.word
\* Results from the recognizer session that was running at the capture never
\* reach the editor. No newer session exists until a restart activates one.
StaleSpeechHidden == stale => preview = NoPreview
\* Display resumes only after a session newer than the capture exists.
ResumeNeedsNewSession == stale => waiting

RecoveryFollowsEventsStep ==
    /\ (capture = "listening" /\ capture' = "failed" => ~restartWanted')
    /\ (capture = "failed" /\ capture' = "failed" /\ pending[round] = NoRestart
          /\ ~restartWanted /\ round' = round /\ (intents' # intents \/ cursor' # cursor)
          => restartWanted')
    /\ (capture = "off" /\ capture' = "off" => ~restartWanted' /\ starts' <= starts)
    /\ (capture = "off" /\ capture' # "off" /\ round' = round
          => capture' = "listening" /\ body' = body /\ cursor' = cursor /\ ~waiting')

RecoveryFollowsEvents == [][RecoveryFollowsEventsStep]_vars

\* The editor changes the body at each accepted action. Intent records are
\* captured independently of these writes, including in deliberate fault runs.
Insert(seq, item, intent) ==
    LET omit == [key |-> "omit-key", local |-> "omit-local", final |-> "omit-final"]
        twice == [key |-> "double-key", local |-> "double-local", final |-> "double-final"]
    IN IF intent.text = "" \/ Fault = omit[intent.kind]
       \/ (Fault = "drop-repeated-final" /\ intent.kind = "final"
           /\ \E i \in 1..Len(seq) : seq[i].text = intent.text)
       THEN seq
       ELSE LET added == IF Fault = twice[intent.kind] THEN <<item, item>> ELSE <<item>>
                slot == IF intent.slot > Len(seq) THEN Len(seq) ELSE intent.slot
            IN SubSeq(seq, 1, slot) \o added \o SubSeq(seq, slot + 1, Len(seq))

ApplyEdit(seq, intent) ==
    CASE intent.kind = "edit" ->
             [i \in 1..Len(seq) |->
                 IF seq[i].id = intent.target THEN Token(intent.target, intent.text) ELSE seq[i]]
      [] intent.kind = "delete" -> SelectSeq(seq, LAMBDA item: item.id # intent.target)

\* Faults reintroduce an original token when a later recognizer final arrives.
BeforeFinal ==
    CASE Fault = "revert-edit" ->
             [i \in 1..Len(body) |-> Token(body[i].id, intents[body[i].id].text)]
      [] Fault = "restore-deletion" ->
             LET deletion == Last({i \in Indexes : intents[i].kind = "delete"})
             IN IF deletion = 0 THEN body
                ELSE LET id == intents[deletion].target
                     IN Append(body, Token(id, intents[id].text))
      [] OTHER -> body

\* VoiceInputTextView.shouldChangeText and didChangeText, wired to
\* InputPanelController.handleTextChanged and recordLocalFinalization.
\* VoiceInputTextView.setSelectedRanges instead calls handleCursorMoved.
\* The visible preview becomes body before a key/edit or the cursor move.
EditorAction(kind, target, front) ==
    LET local == preview # NoPreview
        afterLocal == IF local
                      THEN Append(intents, Intent("local", preview, 0, cursor))
                      ELSE intents
        updated == IF local
                   THEN Insert(body, Token(Len(afterLocal), preview), afterLocal[Len(afterLocal)])
                   ELSE body
        text == IF kind = "key" THEN "key" ELSE IF kind = "edit" THEN "edited" ELSE ""
        keySlot == IF local THEN cursor + 1 ELSE cursor
        userIntent == Intent(kind, text, target, IF kind = "key" THEN keySlot ELSE 0)
        selected == IF front THEN 0 ELSE Len(updated)
        requests == (capture # "off" \/ Fault = "restart-while-voice-off")
                    /\ (local \/ (pending[round] = NoRestart
                        /\ (IF kind = "cursor" THEN capture = "failed" /\ Fault # "skip-cursor-retry"
                            ELSE capture # "failed" \/ Fault # "skip-key-retry")))
    IN /\ kind # "cursor" \/ local \/ selected # cursor
       /\ intents' = IF kind = "cursor" THEN afterLocal ELSE Append(afterLocal, userIntent)
       /\ Len(intents') <= MaxEdits
       /\ body' = CASE kind = "cursor" -> updated
                      [] kind = "key" -> Insert(updated, Token(Len(intents'), text), userIntent)
                      [] OTHER -> ApplyEdit(updated, userIntent)
       /\ cursor' = CASE kind = "cursor" -> selected
                      [] kind = "key" -> keySlot + 1
                      [] kind = "delete" ->
                           IF \E i \in 1..Len(updated) : i <= keySlot /\ updated[i].id = target
                           THEN keySlot - 1
                           ELSE keySlot
                      [] OTHER -> keySlot
       /\ waiting' = (waiting \/ local)
       /\ restartWanted' = (restartWanted \/ requests)
       /\ preview' = NoPreview
       /\ delivery' = NoDelivery
       /\ reply' = IF local
                   THEN IF pending[round] # NoRestart THEN "aborted" ELSE "none"
                   ELSE IF capture = "failed" /\ requests /\ ~restartWanted
                        THEN IF kind = "cursor" THEN "retry-cursor" ELSE "retry-key"
                   ELSE reply
       /\ stale' = (stale \/ local)
       \* A capture abandons the restart in progress, whose session may already
       \* be the one that showed the captured preview. Its completion is ignored.
       /\ pending' = IF local /\ Fault # "keep-restart-on-capture"
                     THEN [pending EXCEPT ![round] = NoRestart] ELSE pending
       /\ activated' = IF local /\ Fault # "keep-restart-on-capture"
                       THEN [activated EXCEPT ![round] = FALSE] ELSE activated
       /\ UNCHANGED <<round, releasedAt, starts, capture>>

\* VoiceInputCoordinator.voiceInput(didUpdateVolatile:) and
\* VoiceInputTextView.setVolatileText, via SpeechAnalyzerEngine.startResultTask.
ReceivePreview(word) ==
    /\ capture = "listening" /\ ~stale
    /\ delivery' = [word |-> word, allowed |-> ~ShouldWait]
    /\ preview' = IF (waiting /\ Fault # "show-while-waiting")
                         \/ (~waiting /\ Fault = "drop-repeated-preview"
                             /\ \E i \in 1..Len(body) : body[i].text = word)
                   THEN NoPreview ELSE word
    /\ UNCHANGED <<round, body, intents, cursor, waiting, releasedAt,
                    restartWanted, starts, pending, reply, activated, stale, capture>>

\* VoiceInputCoordinator.voiceInput(didFinalize:), insertFinalizedText and
\* VoiceInputTextView.insertFinalizedText. An empty result still clears the wait.
ReceiveFinal(word) ==
    LET intent == Intent("final", word, 0, cursor)
    IN /\ capture = "listening" /\ ~stale
       /\ Len(intents) < MaxEdits
       /\ intents' = Append(intents, intent)
       /\ body' = Insert(IF word = "" THEN body ELSE BeforeFinal, Token(Len(intents'), word), intent)
       /\ waiting' = IF (Fault = "ignore-nonempty-final" /\ word # "")
                         \/ (Fault = "ignore-empty-final" /\ word = "")
                      THEN waiting ELSE FALSE
       /\ cursor' = IF word = "" THEN cursor ELSE cursor + 1
       /\ preview' = NoPreview
       /\ delivery' = NoDelivery
       /\ reply' = CASE word = "" -> "none"
                     [] reply = "recovered-key" -> "heard-after-key"
                     [] reply = "recovered-cursor" -> "heard-after-cursor"
                     [] reply = "voice-on" -> "heard-after-voice-on"
                     [] OTHER -> "none"
       /\ UNCHANGED <<round, releasedAt, restartWanted, starts, pending, activated, stale, capture>>

\* A result tagged with the recognizer session that was running when the
\* preview became body. It is discarded without touching the editor or the
\* wait. The session can still emit until a restart activates a newer one.
\* Faults accept it as an editor write or as a wait release.
ReceiveStale(word, final) ==
    /\ capture = "listening" /\ stale
    /\ reply' = IF final THEN "stale-final" ELSE "stale-preview"
    /\ body' = IF final /\ word # "" /\ Fault = "accept-stale-final"
               THEN Insert(body, Token(Len(intents) + 1, word), Intent("final", word, 0, cursor))
               ELSE body
    /\ waiting' = IF final /\ Fault = "release-on-stale-final" THEN FALSE ELSE waiting
    /\ preview' = IF ~final /\ Fault = "show-stale-preview" THEN word ELSE preview
    /\ UNCHANGED <<round, intents, cursor, delivery, releasedAt, restartWanted,
                    starts, pending, activated, stale, capture>>

\* VoiceInputCoordinator.restartTranscriberIfNeeded requests a restart.
\* SpeechAnalyzerEngine.restartTranscriber can suspend after the request.
StartRestart ==
    /\ capture # "off"
    /\ restartWanted
    /\ pending[round] = NoRestart
    /\ starts < MaxRestarts
    /\ pending' = [pending EXCEPT ![round] = Len(intents)]
    /\ starts' = starts + 1
    /\ restartWanted' = FALSE
    /\ reply' = IF capture = "failed" THEN reply ELSE "none"
    /\ waiting' = IF Fault = "release-on-start" THEN FALSE ELSE waiting
    /\ delivery' = NoDelivery
    /\ UNCHANGED <<round, body, intents, cursor, preview, releasedAt, activated, stale, capture>>

\* SpeechAnalyzerEngine.restartTranscriber activates the new session before it
\* returns. Results from that session can arrive before the completion.
ActivateRestart(r) ==
    /\ pending[r] # NoRestart
    /\ ~activated[r]
    /\ activated' = [activated EXCEPT ![r] = TRUE]
    /\ capture' = IF r = round THEN "listening" ELSE capture
    /\ stale' = IF r = round THEN FALSE ELSE stale
    /\ UNCHANGED <<round, body, intents, cursor, preview, delivery, waiting,
                    releasedAt, restartWanted, starts, pending, reply>>

\* The completion returns to VoiceInputCoordinator.restartTranscriberIfNeeded
\* after await. The request's round (lifecycleID in Swift) still owns it.
FinishRestart(r, success) ==
    LET current == r = round
        startedBeforeLocal == pending[r] < LastLocal
        overtakenByFinal == LastLocal > 0 /\ LastFinal > LastLocal /\ pending[r] < LastFinal
        release == CASE ~current -> success /\ Fault = "release-on-old-success"
                     [] ~success -> Fault = "release-on-failure"
                     \* Reached only when a capture keeps the earlier restart (fault).
                     [] startedBeforeLocal -> TRUE
                     [] OTHER -> Fault # "ignore-started-after-local"
    IN /\ pending[r] # NoRestart
       /\ success = activated[r]
       /\ pending' = [pending EXCEPT ![r] = NoRestart]
       /\ activated' = [activated EXCEPT ![r] = FALSE]
       /\ waiting' = CASE current /\ success /\ overtakenByFinal /\ Fault = "wait-again-after-final" -> TRUE
                        [] release -> FALSE
                        [] OTHER -> waiting
       /\ releasedAt' = IF current /\ success THEN Len(intents) ELSE releasedAt
       /\ reply' = CASE ~current -> IF success THEN "old-success" ELSE "none"
                     [] ~success -> "failure"
                     [] reply = "retry-key" -> "recovered-key"
                     [] reply = "retry-cursor" -> "recovered-cursor"
                     [] overtakenByFinal -> "after-final"
                     [] startedBeforeLocal -> "before-local"
                     [] OTHER -> "after-local"
       /\ delivery' = NoDelivery
       /\ capture' = IF current /\ ~success THEN "failed" ELSE capture
       /\ restartWanted' = IF current /\ ~success THEN Fault = "auto-retry-failure" ELSE restartWanted
       /\ UNCHANGED <<round, body, intents, cursor, preview, starts, stale>>

\* InputPanelController.toggleVoiceInput and VoiceInputCoordinator's switch.
\* Model the stop and fresh start only in the failure recovery scenario.
VoiceOff ==
    /\ capture = "failed"
    /\ LastLocal > 0 /\ preview = NoPreview
    /\ capture' = "off"
    /\ restartWanted' = FALSE
    /\ pending' = [pending EXCEPT ![round] = NoRestart]
    /\ reply' = "none"
    /\ UNCHANGED <<round, body, intents, cursor, preview, delivery, waiting,
                    releasedAt, starts, activated, stale>>

VoiceOn ==
    /\ capture = "off"
    /\ capture' = IF Fault = "skip-voice-start" THEN "failed" ELSE "listening"
    /\ waiting' = FALSE
    /\ releasedAt' = Len(intents)
    /\ stale' = FALSE
    /\ reply' = "voice-on"
    /\ UNCHANGED <<round, body, intents, cursor, preview, delivery, restartWanted,
                    starts, pending, activated>>

\* InputPanelController.showPanel and VoiceInputCoordinator.prepareForShow /
\* resetState establish a fresh round. An older completion is still deliverable.
OpenNextRound ==
    /\ round < MaxRounds
    /\ round' = round + 1
    /\ body' = <<>>
    /\ intents' = <<>>
    /\ cursor' = 0
    /\ preview' = NoPreview
    /\ delivery' = NoDelivery
    /\ waiting' = FALSE
    /\ releasedAt' = 0
    /\ restartWanted' = FALSE
    /\ starts' = 0
    /\ reply' = "none"
    /\ stale' = FALSE
    /\ capture' = "listening"
    /\ UNCHANGED <<pending, activated>>

Next ==
    \/ EditorAction("key", 0, FALSE)
    \/ \E front \in BOOLEAN : EditorAction("cursor", 0, front)
    \/ \E kind \in {"edit", "delete"}, id \in Retained :
           EditorAction(kind, id, FALSE)
    \/ \E word \in Words : ReceivePreview(word)
    \/ \E word \in Words \cup {""} : ReceiveFinal(word)
    \/ \E word \in Words \cup {""}, final \in BOOLEAN : ReceiveStale(word, final)
    \/ StartRestart
    \/ \E r \in 1..round : ActivateRestart(r)
    \/ \E r \in 1..round, success \in BOOLEAN : FinishRestart(r, success)
    \/ VoiceOff
    \/ VoiceOn
    \/ OpenNextRound

\* There is no fairness on recognizer results, including restart completion.
Spec == Init /\ [][Next]_vars

\* Reachable traces exercise each branch without assuming that an answer arrives.
KeyFinalizesPreview ==
    Len(intents) >= 2 /\ intents[Len(intents)].kind = "key"
    /\ intents[Len(intents) - 1].kind = "local" /\ waiting
CursorFinalizesAtFront ==
    LastLocal = Len(intents) /\ waiting /\ cursor = 0 /\ intents[LastLocal].slot > 0
PendingKeepsWaiting ==
    waiting /\ pending[round] # NoRestart /\ delivery.word # NoPreview /\ preview = NoPreview
FailedRestartKeepsWaiting ==
    waiting /\ capture = "failed" /\ ~restartWanted /\ preview = NoPreview
RetryRestartsWaiting ==
    waiting /\ starts = 2 /\ reply \in {"retry-key", "retry-cursor"} /\ pending[round] # NoRestart
RepeatedFailureKeepsWaiting == FailedRestartKeepsWaiting /\ starts = 2
RecoveryAcceptsFinal(path) ==
    LastLocal > 0 /\ LastLocal < LastFinal /\ LastFinal = Len(intents)
    /\ intents[LastFinal].text # "" /\ reply = path /\ ~waiting
KeyRetryAcceptsFinal == RecoveryAcceptsFinal("heard-after-key")
CursorRetryAcceptsFinal == RecoveryAcceptsFinal("heard-after-cursor")
VoiceToggleAcceptsFinal == RecoveryAcceptsFinal("heard-after-voice-on")
OldCompletionKeepsWaiting ==
    round > 1 /\ waiting /\ reply = "old-success" /\ delivery.word # NoPreview /\ preview = NoPreview
CaptureAbortsRestart ==
    reply = "aborted" /\ waiting /\ stale /\ pending[round] = NoRestart /\ starts = 1
RestartStartedAfterLocal ==
    LastFinal < LastLocal /\ reply = "after-local" /\ preview # NoPreview /\ ~waiting
FinalArrivesFirst ==
    releasedAt < LastLocal /\ LastLocal < LastFinal /\ pending[round] # NoRestart
    /\ pending[round] < LastFinal
    /\ intents[LastFinal].text # "" /\ preview # NoPreview /\ ~waiting
EmptyFinalArrivesFirst ==
    releasedAt < LastLocal /\ LastLocal < LastFinal /\ pending[round] # NoRestart
    /\ pending[round] < LastFinal
    /\ intents[LastFinal].text = "" /\ preview # NoPreview /\ ~waiting
RestartAfterFinalStaysOpen ==
    LastLocal > 0 /\ LastFinal > LastLocal /\ reply = "after-final" /\ preview # NoPreview /\ ~waiting
AnotherLocalWaits ==
    /\ LastFinal = 0
    /\ \E i \in 1..releasedAt : intents[i].kind = "local"
    /\ LastLocal > releasedAt
    /\ waiting /\ delivery.word # NoPreview /\ ~delivery.allowed /\ preview = NoPreview
RepeatedSpeech ==
    \E i, j \in 1..Len(body) :
        body[i].id < body[j].id /\ body[i].text = body[j].text
        /\ intents[body[i].id].kind = "local" /\ intents[body[j].id].kind = "final"
        /\ preview = body[i].text
EditSurvivesFinal ==
    \E id \in Retained, change \in Indexes :
        change \in Changes(id, "edit") /\ LastFinal > change
        /\ intents[LastFinal].text # ""
        /\ \E i \in 1..Len(body) : body[i] = Token(id, "edited")
StaleFinalDiscarded ==
    reply = "stale-final" /\ stale /\ waiting /\ LastLocal = Len(intents) /\ LastLocal > 0
FreshFinalAfterCapture ==
    LastLocal > 0 /\ LastFinal > LastLocal /\ intents[LastFinal].text # "" /\ ~stale
    /\ pending[round] # NoRestart
DeletionSurvivesFinal ==
    \E change \in Indexes :
        intents[change].kind = "delete" /\ LastFinal > change
        /\ intents[LastFinal].text # ""
        /\ \A i \in 1..Len(body) : body[i].id # intents[change].target
=============================================================================
