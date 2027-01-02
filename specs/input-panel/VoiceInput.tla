------------------------------ MODULE VoiceInput ------------------------------
EXTENDS Naturals, Sequences, FiniteSets

CONSTANTS Fault, MaxRounds, MaxWords, MaxOps, Haas
VARIABLE s

Words == 1..MaxWords
NoWord == 0
Silent == [field |-> "none", round |-> 0, excused |-> FALSE, deleted |-> FALSE,
           crossed |-> FALSE, withdrawn |-> FALSE, heard |-> FALSE, body |-> 0, prompt |-> 0]

Init == s =
  [round |-> 0, phase |-> "closed", voice |-> TRUE, prompt |-> FALSE, marked |-> FALSE,
   script |-> FALSE, opening |-> FALSE, error |-> "none", voiceError |-> FALSE, ops |-> 0,
   preview |-> "listening", restart |-> "idle", stop |-> "none", destination |-> "none",
   stopped |-> {}, shown |-> NoWord, shownPrompt |-> NoWord,
   kept |-> "none", keptWord |-> NoWord,
   engine |-> "idle", mic |-> FALSE, queue |-> <<>>, seen |-> FALSE, job |-> "none",
   leaked |-> FALSE, old |-> FALSE,
   words |-> [w \in Words |-> Silent]]

Said(t) == {w \in Words : t.words[w].field # "none"}
Queued(t) == {t.queue[i] : i \in 1..Len(t.queue)}
Only(w) == IF w = NoWord THEN {} ELSE {w}
Editing(t) == t.phase = "editing"
Stopping(t) == t.phase \in {"stopping", "manual-stopping"}
Target(t) == IF t.prompt THEN "prompt" ELSE "body"

Put(t, set, field) ==
  [t EXCEPT !.words = [w \in Words |->
     IF w \in set /\ t.words[w][field] < 2
     THEN [t.words[w] EXCEPT ![field] = @ + 1, !.excused = FALSE] ELSE t.words[w]]]
Excuse(t, set) ==
  [t EXCEPT !.words = [w \in Words |->
     IF w \in set THEN [t.words[w] EXCEPT !.excused = TRUE] ELSE t.words[w]]]
Unplaced(t) == {w \in Queued(t) \ {t.shown, t.shownPrompt} : t.words[w].body + t.words[w].prompt = 0}
CutOff(t) == IF Fault = "count-cut-off" THEN t ELSE Excuse(t, Unplaced(t))
DiscardPreEditAudio(t) ==
  IF Haas /\ t.engine = "listening" /\ Fault # "haas-replays-pre-edit-audio"
  THEN [CutOff(t) EXCEPT !.queue = <<>>, !.seen = FALSE]
  ELSE t
RetireJob(t) == [t EXCEPT !.old = @ \/ t.job # "none", !.job = "none"]

-------------------------------------------------------------------------------
StartEngine(t) ==
  IF Editing(t) /\ t.voice /\ t.engine \in {"idle", "failed", "no-model", "retryable"}
  THEN [t EXCEPT !.engine = "preparing"] ELSE t

StopEngine(t) ==
  IF t.engine \in {"listening", "rebuilding", "deaf"}
  THEN IF Fault = "stop-discards-results"
       THEN [t EXCEPT !.engine = "stopping", !.queue = <<>>, !.seen = FALSE]
       ELSE [t EXCEPT !.engine = "stopping"]
  ELSE [t EXCEPT !.engine = "idle", !.mic = FALSE]

CancelEngine(t) ==
  [t EXCEPT !.engine = "idle", !.mic = IF Fault = "cancel-keeps-mic" THEN @ ELSE FALSE,
            !.queue = IF Fault = "late-results" THEN @ ELSE <<>>, !.seen = FALSE]

ReplaceEngine(t) ==
  [RetireJob(t) EXCEPT !.leaked = @ \/ t.engine \in {"preparing", "listening", "rebuilding", "deaf"},
            !.engine = "idle", !.mic = FALSE, !.queue = IF Fault = "late-results" THEN @ ELSE <<>>,
            !.seen = FALSE]

HasSession(t) == t.engine \in {"listening", "rebuilding", "deaf", "stopping"}

-------------------------------------------------------------------------------
ClearVoiceError(t) ==
  [t EXCEPT !.voiceError = FALSE, !.error = IF @ = "voice" THEN "none" ELSE @]
ClearEditingError(t) ==
  [t EXCEPT !.error = IF @ \in {"operation", "editing"}
                      THEN IF t.voiceError THEN "voice" ELSE "none" ELSE @]

Forget(t) == [t EXCEPT !.destination = "none", !.kept = "none", !.keptWord = NoWord]

KeepShown(t, kind) ==
  IF t.shown = NoWord THEN t
  ELSE [Put(t, {t.shown}, "body") EXCEPT !.shown = NoWord, !.kept = kind, !.keptWord = t.shown]
KeepShownPrompt(t) ==
  [Put(t, Only(t.shownPrompt), "prompt") EXCEPT !.shownPrompt = NoWord]

CancelJob(t) == [t EXCEPT !.job = IF @ = "live" THEN "cancelled" ELSE @]
AbandonRestart(t) ==
  [t EXCEPT !.restart = "idle", !.preview = IF @ = "restarted" THEN "listening" ELSE @]
Capture(t) ==
  IF Fault = "capture-keeps-restart" THEN [t EXCEPT !.preview = "captured"]
  ELSE CancelJob([t EXCEPT !.preview = "captured", !.restart = "idle"])

CaptureCuttingOff(t) == Capture(CutOff(t))

RequestRestart(t) ==
  IF Editing(t) /\ t.voice /\ t.stop = "none"
     /\ t.restart = "idle" /\ t.preview # "restarted"
  THEN [DiscardPreEditAudio(t) EXCEPT !.restart = "requested",
                 !.preview = IF Fault = "request-releases-capture" THEN "listening" ELSE @] ELSE t

ResetVoice(t) ==
  RetireJob(Forget(ClearVoiceError(
    [t EXCEPT !.preview = "listening", !.restart = "idle", !.stop = "none",
              !.stopped = {}])))
Regenerate(t) ==
  ReplaceEngine(Forget(ClearVoiceError(
    [t EXCEPT !.preview = "listening", !.restart = "idle", !.stop = "none"])))

EndComposition(t) == [t EXCEPT !.marked = FALSE]

CommitCompositionForSpeech(t) ==
  IF Fault = "speech-skips-composition-commit" THEN t ELSE EndComposition(t)

FinishSwitch(t) ==
  LET kept == IF Fault = "switch-drops-shown" THEN [t EXCEPT !.shown = NoWord] ELSE KeepShown(t, "local")
      all == IF Fault = "switch-forgets-shown-prompt" THEN kept ELSE KeepShownPrompt(kept)
  IN IF ~Editing(t) THEN [t EXCEPT !.stop = "none"]
     ELSE IF t.voice THEN IF Fault = "switch-skips-start" THEN Regenerate(all) ELSE StartEngine(Regenerate(all))
     ELSE Forget([all EXCEPT !.stop = "none"])

BeginStop(t, kind) ==
  LET stopping == IF Fault = "switch-leaves-engine" /\ kind = "switch" THEN [t EXCEPT !.stop = kind]
                  ELSE StopEngine(CancelJob(AbandonRestart([t EXCEPT !.stop = kind])))
  IN IF kind = "switch" /\ stopping.engine # "stopping" THEN FinishSwitch(stopping) ELSE stopping

StopForPanel(t) ==
  LET ready == CancelJob(AbandonRestart(t))
  IN IF t.stop = "none" THEN BeginStop(ready, "panel")
     ELSE ready

ClearPrompt(t) ==
  [t EXCEPT !.shownPrompt = NoWord, !.prompt = FALSE,
            !.words = [w \in Words |->
               IF t.words[w].prompt > 0 \/ t.shownPrompt = w
               THEN [t.words[w] EXCEPT !.prompt = 0, !.excused = TRUE] ELSE t.words[w]]]

ResumeAfterScript(t) == StartEngine(Regenerate(ResetVoice(t)))

-------------------------------------------------------------------------------
ResultDestination(t) == IF t.destination = "none" THEN Target(t) ELSE t.destination

OnPreview(t, w) ==
  LET place == ResultDestination(t)
      seen == [t EXCEPT !.preview = "listening", !.destination = place,
                 !.words[w].excused = FALSE]
      blocked == {"captured", "passed"} \ (IF Fault = "show-captured-preview" THEN {"captured"} ELSE {})
  IN IF ~(Editing(t) \/ (t.phase = "stopping" /\ ~t.script)) \/ t.preview \in blocked
     THEN t
     ELSE CASE place = "prompt" -> [seen EXCEPT !.shownPrompt = w]
            [] place = "body" -> [CommitCompositionForSpeech(seen) EXCEPT !.shown = w]
            [] OTHER -> [t EXCEPT !.preview = "listening", !.destination = place]

Accepted(t) == [t EXCEPT !.preview = "listening"]

OnFinal(t, w, text) ==
  LET place == ResultDestination(t)
      taken == [t EXCEPT !.destination = "none"]
      new == IF text THEN {w} ELSE {}
      forgotten == [taken EXCEPT !.kept = "none", !.keptWord = NoWord]
      body == IF place = "body" /\ text THEN CommitCompositionForSpeech(Accepted(forgotten))
              ELSE Accepted(forgotten)
      retained == [Accepted(taken) EXCEPT
                     !.shown = IF t.script \/ Fault = "confirm-appends-final" THEN @ ELSE NoWord]
      withoutKept == [retained EXCEPT !.words =
                        IF t.kept = "retained" /\ Fault # "script-confirm-appends-final"
                           /\ ~(Fault = "manual-appends-final" /\ t.phase = "manual-stopping")
                           /\ (text \/ Fault # "script-empty-final-keeps-shown")
                        THEN [@ EXCEPT ![t.keptWord].body = 0] ELSE @]
  IN IF t.preview = "captured" /\ Fault # "accept-captured-session"
     THEN IF Fault = "captured-final-releases" THEN Accepted(t)
          ELSE IF Fault = "empty-final-drops-captured" /\ ~text THEN [t EXCEPT !.words[w].body = 0]
          ELSE t
     ELSE CASE Fault = "manual-discards-speech" /\ t.phase = "manual-stopping" -> taken
            [] Editing(t) /\ place = "prompt" ->
                 Put([forgotten EXCEPT !.shownPrompt = NoWord], new, "prompt")
            [] Editing(t) /\ place = "body" ->
                 Put(IF Fault = "final-keeps-shown" \/ (Fault = "empty-final-keeps-shown" /\ ~text)
                     THEN body ELSE [body EXCEPT !.shown = NoWord], new, "body")
            [] Stopping(t) /\ place = "prompt" /\ t.script ->
                 [taken EXCEPT !.stopped = @ \cup new,
                    !.shownPrompt = IF \/ Fault = "auto-final-keeps-shown" /\ t.phase = "stopping"
                                       \/ Fault = "manual-final-keeps-shown" /\ t.phase = "manual-stopping"
                                    THEN @ ELSE NoWord]
            [] Stopping(t) /\ place = "body" ->
                 IF t.kept = "local" THEN Forget(retained) ELSE Forget(Put(withoutKept, new, "body"))
            [] Stopping(t) /\ place = "prompt" -> Excuse(taken, {w})
            [] Editing(t) \/ Stopping(t) -> taken
            [] OTHER -> t

EndSession(t) == Forget(KeepShownPrompt(KeepShown(t, "local")))

OnAdvance(t) ==
  IF t.preview = "captured" THEN t ELSE IF Fault = "advance-forgets-shown" THEN Forget(t) ELSE EndSession(t)

OnActivated(t) ==
  LET restarting == t.job # "none" /\ t.restart = "running"
      kept == IF ~restarting THEN t ELSE IF Fault = "restart-forgets-shown" THEN Forget(t) ELSE EndSession(t)
      renewed == [kept EXCEPT !.preview =
                    IF @ = "captured" /\ Fault # "activation-keeps-capture" THEN "passed" ELSE @]
  IN IF restarting THEN [renewed EXCEPT !.restart = "activated"] ELSE renewed

OnFailed(t) ==
  LET kept == IF ~Editing(t) \/ Fault = "failure-keeps-destination" THEN t ELSE EndSession(t)
      stopped == IF Fault = "retry-by-itself" THEN [kept EXCEPT !.restart = "requested"]
                 ELSE AbandonRestart(kept)
  IN IF Fault = "hide-failure" THEN stopped
     ELSE [stopped EXCEPT !.voiceError = TRUE, !.error = IF @ = "operation" THEN @ ELSE "voice"]

-------------------------------------------------------------------------------
Speak(w) ==
  /\ s.engine = "listening" /\ ~(Haas /\ s.restart = "requested") /\ w = Cardinality(Said(s)) + 1 /\ Len(s.queue) < 2
  /\ s' = [s EXCEPT !.queue = Append(@, w),
             !.words[w] = [Silent EXCEPT !.field = Target(s), !.round = s.round,
                             !.excused = s.preview = "captured"]]

HearVoice ==
  /\ s.engine = "listening" /\ s.preview = "restarted"
  /\ s' = [s EXCEPT !.preview = IF Fault = "voice-keeps-restarted" THEN @ ELSE "listening",
             !.words = [w \in Words |-> IF w \in Unplaced(s) THEN [s.words[w] EXCEPT !.heard = TRUE] ELSE s.words[w]]]

Reachable(skip) ==
  /\ s.engine \in {"listening", "stopping"} /\ Len(s.queue) > (IF skip THEN 1 ELSE 0)
  /\ skip => s.seen
Arrived(skip) ==
  IF skip THEN OnAdvance([Excuse(s, {Head(s.queue)} \cap Unplaced(s)) EXCEPT !.queue = Tail(@), !.seen = FALSE])
  ELSE s

DeliverPreview(skip) ==
  /\ Reachable(skip) /\ (skip \/ ~s.seen)
  /\ LET t == Arrived(skip) IN s' = [OnPreview(t, Head(t.queue)) EXCEPT !.seen = TRUE]

DeliverFinal(skip, text) ==
  /\ Reachable(skip)
  /\ LET t == Arrived(skip)
         w == Head(t.queue)
         popped == [t EXCEPT !.queue = Tail(@), !.seen = FALSE]
         withdrawn == [Excuse(popped, {w}) EXCEPT !.words[w].withdrawn =
                         (s.words[w].body + s.words[w].prompt = 0 \/ (s.kept = "retained" /\ s.keptWord = w))
                         /\ (Editing(s) \/ (Stopping(s) /\ (s.script \/ s.shownPrompt # w)))]
     IN s' = OnFinal(IF text \/ s.preview = "captured" THEN popped ELSE withdrawn, w, text)

Released(t, engine) ==
  [(IF Fault = "stop-finishes-early" /\ engine = "idle" THEN t
    ELSE Excuse(t, Unplaced(t))) EXCEPT !.engine = engine,
     !.mic = IF Fault = "failure-keeps-mic" /\ engine # "idle" THEN @ ELSE FALSE,
     !.queue = <<>>, !.seen = FALSE, !.job = "none"]

Fail(engine) ==
  /\ ~s.opening
  /\ \/ s.engine = "listening" /\ engine = "failed"
     \/ s.engine = "preparing" /\ engine \in {"failed", "no-model"}
     \/ s.engine = "preparing" /\ s.job # "none" /\ engine = "retryable"
     \/ s.engine = "rebuilding" /\ engine = "retryable"
  /\ s' = OnFailed(Released(s, engine))

Listen ==
  /\ ~s.opening
  /\ s.engine = "preparing" \/ (s.engine = "rebuilding" /\ s.job = "live")
  /\ s' = OnActivated([s EXCEPT !.engine = "listening", !.mic = TRUE])

StartRestart ==
  /\ s.job = "none"
  /\ s.restart = "requested" \/ (s.restart = "idle"
       /\ \/ Fault = "retry-while-failed" /\ s.engine = "failed"
          \/ Fault = "retry-while-retryable" /\ s.engine = "retryable")
  /\ s' = CASE Haas /\ s.engine = "listening" ->
                 OnActivated([s EXCEPT !.job = "live", !.restart = "running"])
            [] s.engine \in {"listening", "deaf", "retryable"} ->
                 [CutOff(s) EXCEPT !.engine = "rebuilding", !.queue = <<>>, !.seen = FALSE,
                           !.job = "live", !.restart = "running"]
            [] s.engine = "failed" \/ (Fault = "edit-retries-download" /\ s.engine = "no-model") ->
                 [s EXCEPT !.engine = "preparing", !.job = "live", !.restart = "running"]
            [] OTHER -> [s EXCEPT !.restart = "idle"]

EndCancelledRestart ==
  /\ s.job = "cancelled" /\ s.engine # "preparing"
  /\ s' = [s EXCEPT !.job = "none", !.engine = IF @ = "rebuilding" THEN "deaf" ELSE @,
                    !.preview = IF Fault = "old-restart-releases" /\ s.engine = "listening"
                                THEN "restarted" ELSE @]

EndOldRestart ==
  /\ s.old
  /\ s' = [s EXCEPT !.old = FALSE,
             !.preview = IF Fault = "old-round-releases" /\ s.engine = "listening" THEN "restarted" ELSE @]

FinishRestart ==
  /\ s.job = "live" /\ s.restart = "activated"
  /\ s' = ClearVoiceError([s EXCEPT !.job = "none", !.restart = "idle",
             !.preview = IF Fault = "restart-keeps-preview-hidden" THEN "passed"
                         ELSE IF Fault = "restart-captures-again" THEN "captured" ELSE "restarted"])

FinishEngineStop ==
  /\ s.engine = "stopping" /\ (Fault = "stop-waits-forever" => s.queue = <<>>)
  /\ LET t == Released(s, "idle")
         done == [t EXCEPT !.mic = IF Fault = "stop-keeps-mic" THEN s.mic ELSE @,
                           !.words = IF Fault = "timeout-drops-kept" /\ t.kept = "retained"
                                     THEN [@ EXCEPT ![t.keptWord].body = 0] ELSE @]
     IN s' = IF s.stop = "switch" THEN FinishSwitch(done) ELSE done

-------------------------------------------------------------------------------
Act(t) == /\ s.ops < MaxOps /\ s' = [t EXCEPT !.ops = @ + 1]

Open ==
  /\ s.phase = "closed" /\ s.round < MaxRounds
  /\ LET fresh == [s EXCEPT !.round = @ + 1, !.phase = "editing", !.opening = s.voice, !.error = "none",
                     !.shown = NoWord, !.shownPrompt = NoWord]
     IN s' = IF s.voice THEN Regenerate(ResetVoice(fresh)) ELSE ResetVoice(fresh)

StartAfterLayout == s.opening /\ s' = StartEngine([s EXCEPT !.opening = FALSE])

EditBody(kind) ==
  /\ Editing(s) /\ ~s.prompt /\ s.marked = (kind = "marked")
  /\ LET shown == s.shown # NoWord
         kept == IF Fault = "edit-drops-shown" THEN [s EXCEPT !.shown = NoWord]
                 ELSE KeepShown(s, "local")
         taken == IF shown THEN CaptureCuttingOff(kept) ELSE s
         cleared == IF kind = "cursor" THEN taken ELSE ClearEditingError(taken)
         edited == [cleared EXCEPT !.marked = kind \in {"compose", "marked"}]
         skipped == edited.voiceError /\ ((Fault = "key-skips-retry" /\ kind = "key")
                                          \/ (Fault = "cursor-skips-retry" /\ kind = "cursor"))
     IN Act(IF (kind # "tool" \/ shown \/ edited.voiceError) /\ ~skipped
            THEN RequestRestart(edited) ELSE edited)

DeleteWord(w) ==
  /\ Editing(s) /\ ~s.marked /\ ~s.words[w].deleted
  /\ LET erased(t, field) == [t EXCEPT !.words[w].deleted = TRUE, !.words[w][field] = 0]
     IN \/ /\ ~s.prompt /\ (s.shown = w \/ s.words[w].body > 0)
           /\ LET taken == IF s.shown # NoWord THEN CaptureCuttingOff(KeepShown(s, "local")) ELSE s
              IN Act(RequestRestart(ClearEditingError(erased(taken, "body"))))
        \/ /\ s.prompt /\ (s.shownPrompt = w \/ s.words[w].prompt > 0)
           /\ LET taken == IF s.shownPrompt # NoWord THEN RequestRestart(CaptureCuttingOff(KeepShownPrompt(s)))
                           ELSE s
                  edited == ClearEditingError(erased(taken, "prompt"))
              IN Act(IF s.voiceError THEN RequestRestart(edited) ELSE edited)

EditPrompt ==
  /\ Editing(s) /\ s.prompt
  /\ LET taken == IF s.shownPrompt = NoWord THEN s
                  ELSE IF Fault = "prompt-edit-keeps-session" THEN KeepShownPrompt(s)
                  ELSE RequestRestart(CaptureCuttingOff(KeepShownPrompt(s)))
         edited == ClearEditingError(taken)
     IN Act(IF s.voiceError /\ Fault # "prompt-skips-retry" THEN RequestRestart(edited) ELSE edited)

FinishComposition(changed) ==
  /\ Editing(s) /\ s.marked
  /\ LET done == EndComposition(s)
     IN Act(IF changed /\ Fault # "composition-skips-retry" THEN RequestRestart(ClearEditingError(done)) ELSE done)

Undecided(t) == Unplaced(t) \ (IF t.seen /\ t.destination # "none" THEN {Head(t.queue)} ELSE {})
CrossField(t) == IF Fault = "count-crossed" THEN t ELSE
  [t EXCEPT !.words = [w \in Words |->
     IF w \in Undecided(t)
     THEN [t.words[w] EXCEPT !.crossed = TRUE] ELSE t.words[w]]]

ShowPrompt ==
  /\ Editing(s) /\ ~s.prompt
  /\ Act([ClearEditingError(EndComposition(CrossField(s))) EXCEPT !.prompt = TRUE])

ClosePrompt ==
  /\ Editing(s) /\ s.prompt
  /\ LET marked == CrossField(s)
         restarts == s.stop = "none" /\ HasSession(s)
         leaving == Excuse(marked, {w \in Queued(s) :
           (restarts /\ marked.words[w].crossed) \/ s.words[w].field = "prompt"})
         cut == IF restarts /\ Unplaced(s) # Undecided(s) THEN
                  Excuse(leaving, IF Fault = "count-cut-off" THEN {} ELSE Unplaced(s) \ Undecided(s)) ELSE leaving
         closed == [ClearPrompt(cut) EXCEPT !.destination = IF @ = "prompt" THEN "closed" ELSE @]
     IN Act(IF restarts THEN RequestRestart(Capture(KeepShown(closed, "local"))) ELSE closed)

ChangeRecognition(change) ==
  /\ Editing(s) /\ (change = "language" => s.voice)
  /\ LET t == IF change = "toggle" THEN [s EXCEPT !.voice = ~@] ELSE s
         ready == IF t.voice THEN t ELSE ClearVoiceError(t)
     IN Act(IF s.stop = "none" THEN BeginStop(ready, "switch")
            ELSE IF Fault = "switch-skips-previous-stop" /\ t.voice THEN FinishSwitch(ready)
            ELSE ready)

NoTarget == Editing(s) /\ Act([s EXCEPT !.error = "editing"])

StartManual ==
  /\ Editing(s)
  /\ LET done == [EndComposition(s) EXCEPT !.phase = "manual-stopping", !.script = TRUE, !.error = "none"]
     IN Act(StopForPanel(IF Fault = "manual-drops-shown" THEN [done EXCEPT !.shown = NoWord]
                         ELSE KeepShown(done, "retained")))

Confirm(script) ==
  /\ Editing(s)
  /\ LET done == [EndComposition(s) EXCEPT !.phase = "stopping", !.script = script, !.error = "none"]
     IN Act(StopForPanel(IF Fault = "confirm-drops-shown" THEN [done EXCEPT !.shown = NoWord]
                         ELSE IF script THEN KeepShown(done, "retained") ELSE done))

KeepStoppedPrompt(t) == KeepShownPrompt([Put(t, t.stopped, "prompt") EXCEPT !.stopped = {}])

FinishPanelStop ==
  /\ Stopping(s)
  /\ \/ s.engine # "stopping"
     \/ Fault = "confirm-skips-stop" /\ s.phase = "stopping"
     \/ Fault = "manual-skips-stop" /\ s.phase = "manual-stopping"
  /\ LET t == [s EXCEPT !.stop = "none"]
         kept == KeepShown(t, "local")
     IN s' = CASE s.phase = "manual-stopping" ->
                    KeepStoppedPrompt([IF Fault = "manual-forgets-stopped" THEN [t EXCEPT !.stopped = {}] ELSE t
                                       EXCEPT !.phase = "manual"])
               [] s.script -> [kept EXCEPT !.phase = "auto"]
               [] OTHER -> ResetVoice(ClearPrompt([kept EXCEPT !.phase = "pasting"]))

FinishManual(ok) ==
  /\ s.phase = "manual"
  /\ LET back == [(IF ok \/ Fault = "manual-failure-closes-prompt" THEN ClearPrompt(s) ELSE s) EXCEPT
                    !.phase = "editing", !.error = IF ok THEN @ ELSE "operation"]
         without(field) == [back EXCEPT !.words = [w \in Words |-> [back.words[w] EXCEPT ![field] = 0]]]
     IN s' = ResumeAfterScript(
               CASE Fault = "manual-failure-drops-body" /\ ~ok -> without("body")
                 [] Fault = "manual-failure-drops-prompt" /\ ~ok -> [without("prompt") EXCEPT !.prompt = FALSE]
                 [] OTHER -> back)

FinishAuto(ok) ==
  /\ s.phase = "auto"
  /\ LET restored == [KeepStoppedPrompt(s) EXCEPT !.phase = "editing", !.error = "operation"]
     IN s' = IF ok THEN ResetVoice(ClearPrompt([Excuse(s, s.stopped) EXCEPT !.phase = "pasting"]))
             ELSE ResumeAfterScript(restored)

FinishPaste(ok) ==
  /\ s.phase = "pasting"
  /\ s' = IF ok THEN [Excuse(s, Said(s)) EXCEPT !.phase = "closed",
                        !.words = [w \in Words |-> [s.words[w] EXCEPT !.body = 0, !.excused = TRUE]]]
          ELSE LET back == [s EXCEPT !.phase = "editing", !.error = "operation", !.opening = s.voice]
               IN IF s.voice THEN Regenerate(ResetVoice(back)) ELSE back

Escape ==
  /\ s.phase \notin {"closed", "pasting"} /\ ~(Editing(s) /\ s.prompt)
  /\ LET gone == [w \in Words |-> [s.words[w] EXCEPT !.body = 0, !.prompt = 0, !.excused = TRUE]]
     IN Act(ResetVoice(CancelEngine([s EXCEPT !.phase = "closed", !.words = gone, !.prompt = FALSE,
              !.marked = FALSE, !.shown = NoWord, !.shownPrompt = NoWord, !.error = "none"])))

-------------------------------------------------------------------------------
PanelStep ==
  \/ Open
  \/ StartAfterLayout
  \/ \E kind \in {"key", "cursor", "tool", "compose", "marked"} : EditBody(kind)
  \/ \E w \in Words : DeleteWord(w)
  \/ EditPrompt
  \/ \E changed \in BOOLEAN : FinishComposition(changed)
  \/ ShowPrompt
  \/ ClosePrompt
  \/ \E change \in {"toggle", "language"} : ChangeRecognition(change)
  \/ NoTarget
  \/ StartManual
  \/ \E script \in BOOLEAN : Confirm(script)
  \/ FinishPanelStop
  \/ \E ok \in BOOLEAN : FinishManual(ok)
  \/ \E ok \in BOOLEAN : FinishAuto(ok)
  \/ \E ok \in BOOLEAN : FinishPaste(ok)
  \/ Escape

RecognizerStep ==
  \/ \E w \in Words : Speak(w)
  \/ HearVoice
  \/ \E skip \in BOOLEAN : DeliverPreview(skip)
  \/ \E skip \in BOOLEAN, text \in BOOLEAN : DeliverFinal(skip, text)
  \/ \E engine \in {"failed", "no-model", "retryable"} : Fail(engine)
  \/ Listen
  \/ StartRestart
  \/ EndCancelledRestart
  \/ EndOldRestart
  \/ FinishRestart
  \/ FinishEngineStop

HaasRejectsPreEditAudio ==
  [][Haas /\ s.engine = "listening" /\ s'.restart = "requested" /\ s.restart # "requested"
     => s'.queue = <<>>]_s

HaasEditWithQueuedAudio ==
  Haas /\ s.engine = "listening" /\ s.queue # <<>> /\ EditBody("key") /\ s'.queue = <<>>

Next == PanelStep \/ RecognizerStep

Spec == Init /\ [][Next]_s
FairSpec == Spec /\ WF_s(StartAfterLayout) /\ WF_s(Listen \/ \E engine \in {"failed", "retryable"} : Fail(engine))
  /\ WF_s(StartRestart) /\ WF_s(EndCancelledRestart) /\ WF_s(EndOldRestart) /\ WF_s(FinishRestart)
  /\ WF_s(FinishEngineStop) /\ WF_s(FinishPanelStop)

-------------------------------------------------------------------------------
TypeOK ==
  /\ s.round \in 0..MaxRounds /\ s.ops \in 0..MaxOps
  /\ s.phase \in {"closed", "editing", "manual-stopping", "manual", "stopping", "auto", "pasting"}
  /\ {s.voice, s.prompt, s.marked, s.script, s.opening, s.voiceError, s.mic, s.seen, s.leaked, s.old} \subseteq BOOLEAN
  /\ s.error \in {"none", "voice", "operation", "editing"}
  /\ s.preview \in {"listening", "captured", "passed", "restarted"}
  /\ s.restart \in {"idle", "requested", "running", "activated"}
  /\ s.stop \in {"none", "switch", "panel"}
  /\ s.destination \in {"none", "body", "prompt", "closed"}
  /\ s.kept \in {"none", "local", "retained"}
  /\ {s.shown, s.shownPrompt, s.keptWord} \subseteq Words \cup {NoWord}
  /\ s.stopped \cup Queued(s) \subseteq Words
  /\ s.engine \in {"idle", "preparing", "listening", "rebuilding", "deaf", "stopping",
                  "failed", "no-model", "retryable"}
  /\ s.job \in {"none", "live", "cancelled"}
  /\ Len(s.queue) <= 2 /\ Cardinality(Queued(s)) = Len(s.queue)
  /\ \A w \in Words : s.words[w] \in
       [field : {"none", "body", "prompt"}, round : 0..MaxRounds, excused : BOOLEAN, deleted : BOOLEAN,
        crossed : BOOLEAN, withdrawn : BOOLEAN, heard : BOOLEAN, body : 0..2, prompt : 0..2]

Copies(w) == s.words[w].body + s.words[w].prompt
             + (IF s.shown = w THEN 1 ELSE 0) + (IF s.shownPrompt = w THEN 1 ELSE 0)

Listening ==
  \/ s.opening \/ s.engine = "preparing"
  \/ s.engine = "listening" /\ (s.preview = "captured" => s.restart = "requested")
  \/ s.engine \in {"rebuilding", "deaf"} /\ (s.job = "live" \/ s.restart = "requested")
VoiceStateVisible ==
  Editing(s) /\ s.voice /\ s.stop = "none" => Listening \/ s.error = "voice"
     \/ (s.voiceError /\ s.error \in {"operation", "editing"})

SpokenOnce == \A w \in Words : Copies(w) <= 1
SpokenField == \A w \in Words : s.words[w].crossed \/
  /\ (s.words[w].body > 0 \/ s.shown = w => s.words[w].field = "body")
  /\ (s.words[w].prompt > 0 \/ s.shownPrompt = w => s.words[w].field = "prompt")
DeletedStaysOut == \A w \in Words : s.words[w].deleted => Copies(w) = 0
RoundIsolated == \A w \in Words : Copies(w) > 0 => s.words[w].round = s.round

MicReleased ==
  /\ ~s.leaked
  /\ s.mic => s.engine \in {"listening", "rebuilding", "deaf", "stopping"}
  /\ s.phase \in {"closed", "pasting", "manual", "auto"} \/ (~s.voice /\ s.stop = "none")
     => ~s.mic /\ s.engine \in {"idle", "failed", "no-model", "retryable"}

DiscardedStaysOut == \A w \in Words : s.words[w].withdrawn => Copies(w) = 0
PreviewReturns ==
  Editing(s) /\ s.engine = "listening" /\ s.restart = "idle" /\ s.job = "none" => s.preview # "passed"

EditRetries == [][
  /\ \/ \E kind \in {"key", "cursor", "tool", "compose", "marked"} : EditBody(kind)
     \/ \E w \in Words : DeleteWord(w)
     \/ EditPrompt
     \/ FinishComposition(TRUE)
  /\ s.voice /\ s.stop = "none" /\ s.voiceError /\ s.restart = "idle"
  => s'.restart = "requested"]_s
EditCutsOffHeardSpeech == [][
  /\ \/ \E kind \in {"key", "cursor", "compose", "marked"} : EditBody(kind)
     \/ ~s.prompt /\ \E w \in Words : DeleteWord(w)
     \/ FinishComposition(TRUE)
  /\ s.voice /\ s.stop = "none" /\ s.engine = "listening" /\ \E w \in Unplaced(s) : s.words[w].heard
  => s'.restart = "requested"]_s
RetryNeedsUser == [][
  /\ s.restart # "requested" /\ s'.restart = "requested" => s'.ops > s.ops
  /\ Editing(s) /\ s.voiceError /\ s.engine # "preparing" /\ s'.engine = "preparing" /\ s.phase = s'.phase
     => s.restart = "requested" \/ s'.ops > s.ops \/ s.stop = "switch"
  /\ s.engine = "retryable" /\ s'.engine = "rebuilding" => s.restart = "requested"]_s
DownloadNeedsFreshStart == [][
  Editing(s) /\ s.engine = "no-model" /\ s'.engine = "preparing" /\ s.phase = s'.phase
    => s.stop = "switch" \/ \E change \in {"toggle", "language"} : ChangeRecognition(change)]_s
FailedManualKeepsPrompt == [][
  s.phase = "manual" /\ Editing(s') /\ s'.error = "operation"
    => s'.prompt = s.prompt /\ \A w \in Words : s'.words[w].prompt >= s.words[w].prompt]_s

Final == \E skip \in BOOLEAN : DeliverFinal(skip, TRUE)
Preview == \E skip \in BOOLEAN : DeliverPreview(skip)
SpeechArrivesDuringConfirm == s.phase = "stopping" /\ Final
ConfirmWaitsForSwitch == s.phase = "stopping" /\ s.stop = "switch" /\ Final
SpeechArrivesDuringSwitch == Editing(s) /\ s.stop = "switch" /\ Final
NextSpeechArrivesDuringConfirm == s.phase = "stopping" /\ ~s.script /\ s.shown # NoWord /\ DeliverFinal(TRUE, TRUE)
NextSpeechArrivesDuringSwitch == Editing(s) /\ s.stop = "switch" /\ s.shown # NoWord /\ DeliverFinal(TRUE, TRUE)
SwitchKeepsShownWithoutFinal == Editing(s) /\ s.stop = "switch" /\ s.shown # NoWord /\ FinishEngineStop
StopTimesOut == Queued(s) \ {s.shown, s.shownPrompt} # {} /\ FinishEngineStop
SpeechArrivesDuringManual ==
  s.phase = "manual-stopping" /\ s.queue # <<>> /\ s.words[Head(s.queue)].field = "body"
  /\ DeliverFinal(FALSE, TRUE)
PromptSpeechArrivesDuringManual ==
  s.phase = "manual-stopping" /\ s.shownPrompt = NoWord /\ DeliverFinal(FALSE, TRUE)
  /\ \E w \in s'.stopped : s.words[w].field = "prompt" /\ ~s.words[w].crossed
NextSpeechArrivesDuringManual ==
  s.phase = "manual-stopping" /\ s.kept = "retained" /\ s.queue # <<>> /\ s.keptWord = Head(s.queue)
  /\ DeliverFinal(TRUE, TRUE)
ManualFailureKeepsPromptSpeech == FinishManual(FALSE) /\ s'.prompt /\ \E w \in Words : s'.words[w].prompt = 1
CapturedSpeechStillArriving == s.preview = "captured" /\ s.kept = "local" /\ Final
DeletedSpeechStillArriving == s.queue # <<>> /\ s.words[Head(s.queue)].deleted /\ DeliverFinal(FALSE, TRUE)
BodyPreviewDuringComposition ==
  /\ s.marked /\ s.preview \notin {"captured", "passed"}
  /\ \E skip \in BOOLEAN : DeliverPreview(skip) /\ ResultDestination(Arrived(skip)) = "body"
BodyFinalDuringComposition ==
  /\ s.marked /\ s.preview # "captured"
  /\ \E skip \in BOOLEAN : DeliverFinal(skip, TRUE) /\ ResultDestination(Arrived(skip)) = "body"
EmptyFinalDuringComposition ==
  /\ s.marked /\ s.preview # "captured"
  /\ \E skip \in BOOLEAN : DeliverFinal(skip, FALSE) /\ ResultDestination(Arrived(skip)) = "body"
SpeechCommitsComposition == [][
  /\ BodyPreviewDuringComposition => ~s'.marked /\ s'.shown # NoWord
  /\ BodyFinalDuringComposition => ~s'.marked /\ (\E w \in Words : s'.words[w].body > s.words[w].body)
  /\ s.marked /\ (Preview \/ Final \/ EmptyFinalDuringComposition)
     /\ ~(BodyPreviewDuringComposition \/ BodyFinalDuringComposition) => s'.marked]_s
HeardSpeechBeforeAnotherEdit ==
  s.engine = "listening" /\ s.restart = "idle" /\ (\E w \in Unplaced(s) : s.words[w].heard) /\ EditBody("key")
SpeechShownAfterRestart == s.preview = "restarted" /\ Preview
CancelledRestartOverlapsRequest == s.job = "cancelled" /\ s.restart = "requested"
RetrySucceeds == Editing(s) /\ s.voiceError /\ FinishRestart
FailureHiddenByOperation == Editing(s) /\ s.voiceError /\ s.error = "operation"
ModelUnavailable == Editing(s) /\ s.engine = "no-model" /\ s.error = "voice"
SpeechInBothFields == \E v, w \in Words :
  /\ s.words[v].body = 1 /\ s.words[w].prompt = 1
  /\ ~s.words[v].crossed /\ ~s.words[w].crossed
AutoFailureKeepsPromptSpeech == s.stopped # {} /\ FinishAuto(FALSE)
CancelledWhileSpeaking == s.mic /\ s.queue # <<>> /\ Escape
CancelledWhileStopping == s.mic /\ s.engine = "stopping" /\ Escape
SpeechInSecondRound == s.round = 2 /\ s.words[1].round = 1 /\ s.queue # <<>> /\ Final
OldRestartEndsInSecondRound == s.round = 2 /\ s.engine = "listening" /\ EndOldRestart
FieldChangedBeforePreview == \E w \in Words : s.words[w].crossed /\ Copies(w) = 1

StopEnds == s.stop # "none" ~> s.stop = "none"
MicEventuallyReleased == ~(Editing(s) /\ s.voice) ~> (~s.mic \/ (Editing(s) /\ s.voice))

SpeechKept == \A w \in Said(s) :
  \/ s.words[w].excused \/ s.words[w].deleted \/ Copies(w) > 0
  \/ w \in Queued(s) \cup s.stopped
===============================================================================
