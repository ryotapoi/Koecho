----------------------------- MODULE InputPanel -----------------------------
EXTENDS Naturals, Sequences

(* Agreed input-panel behavior. The production entry points are named at the
   transitions. User input and external replies interleave at asynchronous
   boundaries. Collection, auto replacement, trimming and the decision to run
   the auto script form one step. Delayed clipboard restoration is checked in
   Pasteboard.tla.
*)

CONSTANT Fault, MaxRounds, MaxAttempts, MaxInputActions
VARIABLE p

Apps == {"a", "b"}
Scripts == {"off", "A", "B"}
VoiceKinds == {"voice-preview", "voice-short", "voice"}
Words == {"typed", "edit", "ime", "manual", "autoA", "autoB"} \cup VoiceKinds
Word(round, kind) == [round |-> round, kind |-> kind]
VoiceWords(body) == SelectSeq(body, LAMBDA word: word.kind \in VoiceKinds)
WithoutVoice(body) == SelectSeq(body, LAMBDA word: word.kind \notin VoiceKinds)
HasWord(body, kind) == \E i \in 1..Len(body): body[i].kind = kind
ScriptWord(script) == IF script = "A" THEN "autoA" ELSE "autoB"
NoDestination == [round |-> 0, app |-> "none"]
Destination(round, app) == [round |-> round, app |-> app]

Panel(round, phase, body, front) ==
  [round |-> round, phase |-> phase, body |-> body, openedAt |-> front,
   attempt |-> 0, inputActions |-> 0, recognitionChanged |-> FALSE, speech |-> "none", marked |-> FALSE, prompt |-> FALSE,
   error |-> "none", preview |-> "none",
   destination |-> IF round = 0 THEN NoDestination ELSE Destination(round, front)]

Confirmation ==
  [expectedScript |-> "off", usedScript |-> "off", choseScript |-> FALSE,
   expectedSettings |-> <<TRUE, FALSE>>, lockedBody |-> <<>>,
   stopped |-> FALSE, expectedIME |-> FALSE, expectedPreview |-> FALSE,
   deletedSpeech |-> FALSE, speechAtCollection |-> "none", beforeScript |-> <<>>, collected |-> FALSE,
   escaped |-> FALSE, escapedWithPrompt |-> FALSE, sends |-> 0, history |-> 0, postedTo |-> "none",
   closedTarget |-> "none", autoOutcome |-> "none", queuedAtCompletion |-> FALSE, retryingPaste |-> FALSE, finish |-> "none", openDue |-> 0]

NoPaste == [owner |-> 0, target |-> "none", before |-> <<>>, after |-> <<>>,
            requests |-> <<>>, checked |-> FALSE, wasChecked |-> FALSE, sent |-> FALSE]
NoJob == [owner |-> 0, kind |-> "none"]

Init ==
  p = [panel |-> Panel(0, "closed", <<>>, "a"), confirmation |-> Confirmation,
       paste |-> NoPaste, job |-> NoJob, staleJobs |-> {}, staleSpeech |-> {},
       script |-> "off", voice |-> TRUE, language |-> FALSE, front |-> "a",
       switchWaiting |-> FALSE]

Phase == p.panel.phase
Confirming == Phase \in {"stopping", "auto"}
Ready == Phase \in {"editing", "closed"} /\ p.paste.owner = 0
NewRoom == p.panel.round < MaxRounds
NewBody(round) == {<<>>, <<Word(round, "typed")>>}
CanSampleInput == p.panel.inputActions < MaxInputActions

Open(s, body) ==
  [s EXCEPT !.panel = Panel(s.panel.round + 1, "editing", body, s.front),
            !.confirmation = Confirmation, !.switchWaiting = FALSE]

\* KoechoApp.handleSingleTap/handleDoubleTap/togglePanel; InputPanelController.showPanel
\* and PanelLifecycleManager.show/clearState. A confirm on the visible panel
\* cannot start another attempt while the previous one is in progress.
OpenWithHotkey ==
  /\ Phase = "closed"
  /\ NewRoom
  /\ \E body \in NewBody(p.panel.round + 1): p' = Open(p, body)

\* KoechoApp.togglePanel; retain one opening request until ClipboardPaster.paste returns.
HotkeyDuringPaste ==
  /\ Phase = "pasting"
  /\ NewRoom
  /\ IF Fault \in {"early-open", "stale-paste-restore", "stale-paste-target"}
       THEN \E body \in NewBody(p.panel.round + 1): p' = Open(p, body)
       ELSE /\ Len(p.paste.requests) < 2
            /\ (Len(p.paste.requests) = 0 \/ Fault = "queue-each-hotkey")
            /\ p' = [p EXCEPT !.paste.requests = Append(@, p.panel.round + 1)]

\* macOS may change foreground after any await. The approved send protection
\* is abstracted as revocation of the grant; the real OS mechanism is open.
FocusChanges(app) ==
  [p EXCEPT !.front = app,
            !.paste.checked = (Fault = "send-to-new-foreground" /\ @)]

ChangeForeground ==
  \E app \in Apps \ {p.front}: p' = FocusChanges(app)

\* InputPanelController.handleTextChanged; manual replacement shares this gate.
Edit ==
  /\ Phase = "editing" \/ (Confirming /\ Fault = "edit-while-confirming")
  /\ CanSampleInput
  /\ ~HasWord(p.panel.body, "edit")
  /\ p' = [p EXCEPT !.panel.inputActions = @ + 1, !.panel.body = Append(@, Word(p.panel.round, "edit")), !.panel.error = "none"]

\* VoiceInputTextView.setMarkedText; InputPanelController.finalizeVoiceInput.
MarkJapanese ==
  /\ Phase = "editing"
  /\ CanSampleInput
  /\ ~p.panel.marked
  /\ ~HasWord(p.panel.body, "ime")
  /\ p' = [p EXCEPT !.panel.inputActions = @ + 1, !.panel.marked = TRUE]

\* SpeechAnalyzerEngine.startResultTask; voiceInput(didUpdateVolatile:).
Speak ==
  /\ Phase = "editing"
  /\ CanSampleInput
  /\ p.voice
  /\ p.panel.speech = "none"
  /\ \E preview \in {"none", "shown"}:
       p' = [p EXCEPT !.panel.inputActions = @ + 1, !.panel.speech = "pending",
                      !.panel.preview = preview]

\* VoiceInputCoordinator.voiceInput(didFinalize:). The token "voice" represents
\* the whole final result, including an extension beyond the preview.
\* Keep the recognition outcome independent of the editor write.
ApplyFinal(body, round, preview) ==
  LET final == Word(round, IF Fault = "truncate-final" /\ preview = "committed"
                           THEN "voice-short" ELSE "voice")
  IN CASE preview # "committed" \/ Fault = "append-final-after-preview" ->
            Append(body, final)
       [] Fault = "keep-committed-preview" -> body
       [] Fault = "move-final-from-preview" -> <<final>> \o WithoutVoice(body)
       [] OTHER -> [i \in 1..Len(body) |->
                      IF body[i].kind = "voice-preview" THEN final ELSE body[i]]

ReceiveFinal(s) ==
  [s EXCEPT !.panel.speech = IF Phase = "editing" THEN "delivered" ELSE "late",
     !.panel.body = IF Phase \in {"editing", "manual", "stopping"}
                        /\ (s.panel.preview # "deleted" \/ Fault = "restore-deleted-speech")
                        /\ (Fault # "lose-speech" \/ Phase # "stopping"
                            \/ s.confirmation.expectedScript = "off")
                     THEN ApplyFinal(@, s.panel.round, s.panel.preview) ELSE @,
     !.panel.preview = IF @ = "shown" THEN "none" ELSE @]

DeliverSpeech ==
  /\ Phase \in {"editing", "stopping"}
  /\ p.panel.speech = "pending"
  /\ p' = ReceiveFinal(p)

\* VoiceInputTextView editing can remove either preview or finalized text.
DeleteSpeech ==
  /\ Phase = "editing"
  /\ (p.panel.preview = "shown" \/ Len(VoiceWords(p.panel.body)) > 0)
  /\ p' = [p EXCEPT !.panel.preview = "deleted", !.panel.body = WithoutVoice(@)]

\* An outstanding result is delivered, including at completion, or discarded
\* by the recognizer before it returns (error or timeout).
StopResult(s, noResult) ==
  IF s.panel.speech # "pending" THEN {s}
  ELSE {ReceiveFinal(s), [s EXCEPT !.panel.speech = noResult]}

\* InputPanelController.selectLanguage/toggleVoiceInput; VoiceInputCoordinator.switchEngine.
ChangeRecognition ==
  /\ (Phase = "editing" \/ (Confirming /\ Fault = "recognition-while-confirming"))
  /\ CanSampleInput
  /\ ~p.panel.recognitionChanged
  /\ \/ p' = [p EXCEPT !.voice = ~@, !.panel.inputActions = @ + 1, !.switchWaiting = p.voice,
                      !.panel.recognitionChanged = TRUE]
     \/ p' = [p EXCEPT !.language = ~@, !.panel.inputActions = @ + 1, !.switchWaiting = p.voice,
                      !.panel.recognitionChanged = TRUE]

\* VoiceInputCoordinator.switchEngine/disableEngine waits for the first stop.
FinishSwitch ==
  /\ p.switchWaiting
  /\ p' \in StopResult([p EXCEPT !.switchWaiting = FALSE], "switch-unavailable")

\* VoiceInputCoordinator.stopEngine and SpeechAnalyzerEngine.stop. A second
\* call while the first stop is running returns immediately without its result.
FinishConfirmStop ==
  /\ Phase = "stopping"
  /\ ~p.confirmation.stopped
  /\ LET stopped == [p EXCEPT !.confirmation.stopped = TRUE]
     IN p' \in (IF p.switchWaiting \/ Fault = "stop-leaves-result-pending"
                  THEN {stopped} ELSE StopResult(stopped, "unavailable"))

\* ScriptExecutionService.cycleAutoRunScript, InputPanelToolbar and configurePanelCallbacks.
SelectScript ==
  /\ Phase = "editing" \/ (Confirming /\ Fault = "select-while-confirming")
  /\ CanSampleInput
  /\ \E script \in Scripts \ {p.script}: p' = [p EXCEPT !.panel.inputActions = @ + 1, !.script = script]

\* PromptInputView and ScriptExecutionService.execute.
ShowPrompt ==
  /\ Phase = "editing"
  /\ CanSampleInput
  /\ ~p.panel.prompt
  /\ p' = [p EXCEPT !.panel.inputActions = @ + 1, !.panel.prompt = TRUE]

\* ScriptExecutionService.execute/startExecution. Completion may outlive cancellation.
ManualOutput(body, job) == Append(body, Word(job.owner, "manual"))

StartManual ==
  /\ Phase = "editing" \/ (Phase = "stopping" /\ Fault = "manual-during-confirm")
  /\ CanSampleInput
  /\ p.job = NoJob
  /\ p' = [p EXCEPT !.panel.inputActions = @ + 1, !.panel.phase = IF Phase = "editing" THEN "manual" ELSE Phase,
                    !.job = [owner |-> p.panel.round, kind |-> "manual"]]

\* ScriptExecutionService.execute, VoiceInputCoordinator.finishSuspension and ScriptRunner.run.
FinishManual ==
  /\ Phase = "manual"
  /\ p.job.owner = p.panel.round
  /\ \E outcome \in {"success", "failure", "timeout"}:
       p' = [p EXCEPT !.panel.phase = "editing", !.panel.prompt = FALSE,
                      !.panel.error = IF outcome = "success" THEN "none" ELSE outcome,
                      !.panel.body = IF outcome = "success" THEN ManualOutput(@, p.job) ELSE @,
                      !.job = NoJob]

\* ScriptExecutionService execution identity and applyAutoRunScript confirmation identity.
LateScript ==
  \E job \in p.staleJobs:
    p' = CASE Fault = "late-script-writes" /\ p.panel.round # job.owner ->
           [p EXCEPT !.staleJobs = @ \ {job},
                     !.panel.body = ManualOutput(@, job)]
      [] Fault = "late-script-retagged" /\ p.panel.round # job.owner ->
           [p EXCEPT !.staleJobs = @ \ {job},
                     !.panel.body = Append(@, Word(p.panel.round, "manual"))]
      [] Fault = "late-script-cleans-new-job" /\ p.job.owner = p.panel.round
           /\ p.panel.round # job.owner ->
           [p EXCEPT !.staleJobs = @ \ {job}, !.job = NoJob,
                     !.panel.phase = "editing"]
      [] OTHER -> [p EXCEPT !.staleJobs = @ \ {job}]

\* VoiceInputCoordinator.cancelEngine/resetState and SpeechAnalyzerEngine.startResultTask.
LateSpeech ==
  \E owner \in p.staleSpeech:
    LET consumed == [p EXCEPT !.staleSpeech = @ \ {owner}]
    IN p' =
      CASE Fault = "late-speech-writes" /\ Phase = "editing" /\ p.panel.round # owner ->
             [consumed EXCEPT !.panel.body = Append(@, Word(owner, "voice"))]
        [] Fault = "late-speech-retagged"
             /\ ((MaxRounds = 1 /\ Phase = "closed") \/ p.panel.round # owner) ->
             [consumed EXCEPT !.panel.body = Append(@, Word(p.panel.round, "voice"))]
        [] OTHER -> consumed

\* VoiceInputCoordinator.suspendInput/finalizeRemainingVolatile.
CommitPreview(s) ==
  IF s.panel.preview = "shown"
  THEN [s EXCEPT !.panel.body = Append(@, Word(s.panel.round, "voice-preview")),
                 !.panel.preview = "committed"]
  ELSE s

\* InputPanelController.confirm/finalizeVoiceInput; commit existing IME.
Confirm ==
  /\ Phase = "editing"
  /\ p.panel.attempt < MaxAttempts
  /\ LET marked == IF p.panel.marked /\ Fault # "lose-ime"
                    THEN <<Word(p.panel.round, "ime")>> ELSE <<>>
         started == [p EXCEPT !.panel.phase = "stopping", !.panel.attempt = @ + 1,
                       !.panel.error = "none", !.panel.body = @ \o marked,
                       !.panel.marked = FALSE,
                       !.confirmation = [Confirmation EXCEPT !.expectedScript = p.script,
                           !.expectedSettings = <<p.voice, p.language>>,
                           !.lockedBody = WithoutVoice(p.panel.body) \o marked,
                           !.expectedIME = p.panel.marked,
                           !.expectedPreview = p.panel.preview \in {"shown", "committed"},
                           !.retryingPaste = p.confirmation.finish = "restore",
                           !.deletedSpeech = p.panel.preview = "deleted"]]
     IN p' = IF p.script = "off" THEN started ELSE CommitPreview(started)

\* InputPanelController.cancel/dismissAsEmptyConfirm and configurePanelCallbacks.
Escape ==
  /\ Phase \in {"editing", "stopping", "manual", "auto"}
     \/ (Fault = "cancel-after-close" /\ Phase = "pasting")
  /\ IF p.panel.prompt /\ (Phase = "editing" \/ (Fault = "esc-only-prompt" /\ Phase = "stopping"))
       THEN p' = [p EXCEPT !.panel.prompt = FALSE,
                           !.confirmation.escaped = Confirming]
       ELSE p' = [p EXCEPT
                    !.panel.phase = "closed", !.panel.body = <<>>, !.panel.prompt = FALSE,
                    !.switchWaiting = FALSE,
                    !.staleSpeech = IF p.panel.speech = "pending" THEN @ \cup {p.panel.round} ELSE @,
                    !.staleJobs = IF p.job = NoJob THEN @ ELSE @ \cup {p.job},
                    !.job = NoJob, !.paste = NoPaste,
                    !.confirmation.escaped = (Confirming \/ Phase = "pasting"),
                    !.confirmation.escapedWithPrompt = Confirming /\ p.panel.prompt]

\* InputPanelController.pasteAndRecord. The chosen app is bound on close.
CloseForPaste(s, after) ==
  [s EXCEPT !.panel.phase = "pasting", !.panel.body = <<>>, !.panel.prompt = FALSE,
            !.confirmation.closedTarget = s.front,
            !.panel.destination = Destination(s.panel.round, s.front),
            !.paste = [owner |-> s.panel.round,
                       target |-> IF Fault = "use-opening-app" THEN s.panel.openedAt ELSE s.front,
                       before |-> s.confirmation.beforeScript, after |-> after,
                       requests |-> <<>>, checked |-> FALSE, wasChecked |-> FALSE, sent |-> FALSE]]

\* VoiceInputCoordinator.stopEngine; auto replacement and trim have no intervening wait.
\* InputPanelController.finalizeVoiceInput/applyAutoRunScript and
\* ReplacementService.applyRules. The body records ordered provenance at
\* that boundary, abstracting the text transformations.
Collect ==
  /\ Phase = "stopping"
  /\ p.confirmation.stopped
  /\ (~p.switchWaiting \/ Fault = "skip-switch-stop")
  /\ \E selected \in (IF Fault = "resample-script" THEN Scripts ELSE {p.confirmation.expectedScript}):
      LET editor == IF Fault = "discard-stop-preview" THEN p ELSE CommitPreview(p)
          captured == editor.panel.body
          snapshot == [editor EXCEPT !.confirmation.beforeScript = captured,
                        !.confirmation.collected = TRUE,
                        !.confirmation.speechAtCollection = p.panel.speech,
                        !.confirmation.usedScript = selected,
                        !.confirmation.choseScript = captured # <<>>]
      IN p' =
        CASE captured = <<>> -> [snapshot EXCEPT !.panel.phase = "closed",
                                    !.panel.prompt = FALSE]
          [] selected = "off" -> CloseForPaste(snapshot, captured)
          [] OTHER -> [snapshot EXCEPT !.panel.phase = "auto", !.panel.body = captured,
                        !.job = [owner |-> p.panel.round, kind |-> "auto"]]

\* InputPanelController.applyAutoRunScript; ScriptExecutionService.runAutoScript.
FinishAuto ==
  /\ Phase = "auto"
  /\ p.job.owner = p.panel.round
  /\ \E outcome \in {"success", "failure", "timeout", "empty"}:
      LET finished == [p EXCEPT !.job = NoJob,
                               !.confirmation.autoOutcome = outcome]
          output == Append(p.confirmation.beforeScript, Word(p.job.owner, ScriptWord(p.confirmation.usedScript)))
      IN p' =
        CASE outcome = "success" -> CloseForPaste(finished, output)
          [] Fault = "stuck-after-result" -> finished
          [] Fault = "paste-after-script-error" ->
               CloseForPaste(finished, output)
          [] OTHER -> [finished EXCEPT !.panel.phase = "editing",
                       !.panel.error = outcome, !.panel.body = p.confirmation.beforeScript,
                       !.confirmation = [Confirmation EXCEPT !.autoOutcome = outcome]]

\* ClipboardPaster.paste activates the app, then waits before calling
\* CGEventClient.simulatePaste. Check is the proposed protection boundary.
ActivatePasteTarget ==
  /\ p.paste.owner # 0
  /\ ~p.paste.sent
  /\ p.front # p.paste.target
  /\ p' = FocusChanges(p.paste.target)

CheckForeground ==
  /\ p.paste.owner # 0
  /\ ~p.paste.sent
  /\ p.front = p.paste.target
  /\ p' = [p EXCEPT !.paste.checked = TRUE, !.paste.wasChecked = TRUE]

\* CGEventClient.simulatePaste posts to the system; it has no recipient argument.
\* Removing the one-shot guard repeats the same dispatch path.
SendPaste ==
  /\ p.paste.owner # 0
  /\ p.paste.checked
  /\ (~p.paste.sent \/ Fault = "double-send")
  /\ p' = [p EXCEPT !.paste.sent = TRUE, !.confirmation.sends = @ + 1,
                    !.confirmation.postedTo = p.front]

\* InputPanelController.pasteAndRecord records a sent paste; its error handlers
\* restore the pre-script body. The rejected interleaving reopens too soon.
FinishPaste ==
  /\ p.paste.owner # 0
  /\ LET released == [p EXCEPT !.paste = NoPaste]
     IN IF p.paste.sent
        THEN p' = [released EXCEPT !.confirmation.history = @ + 1,
                     !.confirmation.finish = "sent",
                     !.confirmation.openDue =
                       IF Len(p.paste.requests) > 0 /\ Fault # "forget-open-request"
                       THEN Head(p.paste.requests) ELSE 0,
                     !.panel.phase = IF Phase = "pasting" THEN "closed" ELSE Phase]
        ELSE \E outcome \in {"failure", "timeout", "terminated"}:
          LET destination == Destination(p.paste.owner, p.paste.target)
          IN p' = IF Fault = "stale-paste-target" /\ p.panel.round # p.paste.owner
             THEN [released EXCEPT !.panel.destination.app = destination.app]
             ELSE [released EXCEPT !.panel.phase = "editing", !.panel.error = outcome,
                     !.panel.body = CASE Fault = "restore-processed-body" -> p.paste.after
                                    [] Fault = "empty-on-target-exit" /\ outcome = "terminated" -> <<>>
                                    [] OTHER -> p.paste.before,
                     !.panel.destination = destination,
                     !.confirmation = [Confirmation EXCEPT !.finish = "restore",
                         !.queuedAtCompletion = (Len(p.paste.requests) > 0),
                         !.openDue = IF Fault = "open-after-failure" /\ Len(p.paste.requests) > 0
                                     THEN Head(p.paste.requests) ELSE 0]]

\* KoechoApp.togglePanel/InputPanelController.showPanel. Once the previous
\* paste succeeds, the approved deferred open requires no further hotkey.
OpenDeferred ==
  /\ Phase = "closed"
  /\ p.confirmation.openDue # 0
  /\ NewRoom
  /\ \E body \in NewBody(p.panel.round + 1): p' = Open(p, body)

\* Fault: release the deferred opening before dispatching showPanel.
DropDeferred ==
  /\ Fault = "drop-deferred-open"
  /\ p.confirmation.openDue # 0
  /\ p' = [p EXCEPT !.confirmation.openDue = 0]

Next ==
  \/ OpenWithHotkey \/ HotkeyDuringPaste \/ ChangeForeground \/ Edit \/ MarkJapanese
  \/ Speak \/ DeliverSpeech \/ DeleteSpeech \/ ChangeRecognition \/ FinishSwitch \/ FinishConfirmStop
  \/ SelectScript \/ ShowPrompt \/ StartManual \/ FinishManual \/ LateScript \/ LateSpeech
  \/ Confirm \/ Escape \/ Collect \/ FinishAuto \/ ActivatePasteTarget
  \/ CheckForeground \/ SendPaste \/ FinishPaste \/ OpenDeferred \/ DropDeferred

Spec == Init /\ [][Next]_p
        /\ WF_p(FinishSwitch) /\ WF_p(FinishConfirmStop) /\ WF_p(Collect)
        /\ WF_p(FinishManual) /\ WF_p(FinishAuto) /\ WF_p(FinishPaste)
        /\ WF_p(OpenDeferred)

\* Check the editor, recipient and lifecycle transitions independently of
\* how the fault is injected.
TypeOK ==
  /\ p.panel.round \in 0..MaxRounds
  /\ p.panel.attempt \in 0..MaxAttempts
  /\ p.panel.inputActions \in 0..MaxInputActions
  /\ \A i \in 1..Len(p.panel.body): p.panel.body[i].kind \in Words
  /\ p.panel.phase \in {"closed", "editing", "manual", "stopping", "auto", "pasting"}
  /\ p.script \in Scripts
  /\ p.front \in Apps

\* ① Collect only resolved recognition. Keep each utterance once, use the
\* complete final result in place of any committed preview, and honor deletion.
\* Commit marked Japanese text. Otherwise input is lost, duplicated or revived.
SpeechPreserved ==
  /\ Len(VoiceWords(p.panel.body)) <= 1
  /\ p.confirmation.collected =>
    LET c == p.confirmation
        voice == VoiceWords(c.beforeScript)
    IN /\ c.speechAtCollection # "pending"
       /\ Len(voice) <= 1
       /\ c.expectedIME => HasWord(c.beforeScript, "ime")
       /\ c.deletedSpeech => voice = <<>>
       /\ (~c.deletedSpeech /\ c.speechAtCollection \in {"delivered", "late"})
             => voice = <<Word(p.panel.round, "voice")>>
       /\ (~c.deletedSpeech /\ c.expectedPreview
              /\ c.speechAtCollection \in {"unavailable", "switch-unavailable"})
             => voice = <<Word(p.panel.round, "voice-preview")>>

\* ① Replacing a committed preview also preserves its position and every
\* other word. Check the transition independently of the collected snapshot.
FinalReplacesPreview ==
  (p.panel.preview = "committed" /\ p.panel.speech = "pending" /\
   p'.panel.speech \in {"delivered", "late"} /\ Phase \in {"editing", "manual", "stopping"}) =>
    LET previous == p.panel.body
        next == p'.panel.body
    IN /\ Len(next) = Len(previous)
       /\ \A i \in 1..Len(previous):
             IF previous[i].kind = "voice-preview"
             THEN next[i] = Word(p.panel.round, "voice")
             ELSE next[i] = previous[i]
PreviewReplacedInPlace == [][FinalReplacesPreview]_p

\* ② Each actual word and the remembered retry destination belong to this
\* round. A new confirm still binds a fresh destination at close.
PreviousRoundIsolated ==
  /\ \A i \in 1..Len(p.panel.body): p.panel.body[i].round = p.panel.round
  /\ p.panel.destination \in {NoDestination} \cup
       {Destination(p.panel.round, app) : app \in Apps}

\* NoOpenDuringPaste excludes this antecedent in the nominal model.
\* The isolated stale-paste-target fault opens a new round early and checks
\* the actual destination change without checking that other rule.
OldPasteKeepsDestination ==
  (p.paste.owner # 0 /\ p.paste.owner # p.panel.round /\ p'.paste = NoPaste) =>
    UNCHANGED p.panel.destination
PreviousRoundTargetUnchanged == [][OldPasteKeepsDestination]_p

\* ③ All completed work, including errors and timeouts, returns to editing
\* or a closed panel. Otherwise the user may be stuck in a busy state.
ReturnsToInput == ~Ready ~> Ready

\* A Send only to the application chosen on close, preventing disclosure
\* to another app. Application selection itself is out of scope.
PasteTargetAtClose ==
  p.confirmation.postedTo # "none" =>
    p.confirmation.postedTo = p.confirmation.closedTarget

\* C Esc cancels the round while the panel is open, including with a
\* script prompt visible. Once closed, it cannot abort or restart the
\* send. A canceled round must never post or record its text.
CancellationHonored ==
  p.confirmation.escaped =>
    (Phase = "closed" /\ p.paste = NoPaste /\ p.confirmation.closedTarget = "none" /\
     p.confirmation.sends = 0 /\ p.confirmation.history = 0)

\* D No manual script after confirm; otherwise competing work edits the same body.
ManualExcluded == Confirming => p.job.kind # "manual"
\* E Paste failure, including a terminated target, restores the pre-auto
\* body with an error. A new confirm reruns the selected script. Returning
\* processed output instead can lose or double-process the original body.
RetryRecovery ==
  (p.paste.owner # 0 /\ p'.paste.owner = 0 /\ p'.confirmation.finish = "restore") =>
    (p'.panel.body = p.paste.before /\ p'.panel.phase = "editing" /\
     p'.panel.round = p.paste.owner /\ p'.panel.error # "none" /\ p'.confirmation.openDue = 0)
RetryRestoresBeforeScript == [][RetryRecovery]_p

\* F At most one send per accepted confirm, even on repeated input.
OneSend == p.confirmation.sends <= 1
\* G Observe writes and cleanup by an obsolete completion directly. Consuming
\* its callback must not change the editor, current script, confirm or paste.
OldScriptHasNoEffect ==
  (p.staleJobs \ p'.staleJobs # {}) =>
     UNCHANGED <<p.panel, p.job, p.confirmation, p.paste>>
ScriptOwnedByRound == [][OldScriptHasNoEffect]_p

\* The discarded callback may arrive after cancellation in the same closed
\* round, or after a new round opens. Do not rely on a word's provenance tag.
OldSpeechHasNoEffect ==
  (p.staleSpeech \ p'.staleSpeech # {}) => UNCHANGED p.panel.body
SpeechOwnedByRound == [][OldSpeechHasNoEffect]_p
\* H Snapshot the selected script (including off) on confirm.
ScriptFixedAtConfirm ==
  p.confirmation.choseScript =>
    p.confirmation.usedScript = p.confirmation.expectedScript

\* I Script error, timeout or empty output leaves an editable body and sends nothing.
AutoFailure ==
  (Phase = "auto" /\ p'.confirmation.autoOutcome \in {"failure", "timeout", "empty"}) =>
    (p'.panel.phase = "editing" /\ p'.panel.body = p.confirmation.beforeScript /\
     p'.paste = NoPaste /\ p'.panel.error = p'.confirmation.autoOutcome)
AutoFailureSafe == [][AutoFailure]_p

\* D Lock text/replace, voice/language and auto-script selection during
\* confirm. Concurrent edits would change the text being sent.
EditingLocked ==
  Confirming => WithoutVoice(p.panel.body) = p.confirmation.lockedBody

RecognitionLocked == Confirming =>
  <<p.voice, p.language>> = p.confirmation.expectedSettings

ScriptSelectionLocked == Confirming => p.script = p.confirmation.expectedScript

\* Queue one opening request while the panel is hidden for paste. Open
\* once after success; discard the request on failure (E). An early open
\* exposes the new round to prior cleanup; a lost request blocks reopening.
NoOpenDuringPaste == p.paste.owner # 0 =>
  (Phase = "pasting" /\ p.panel.round = p.paste.owner)

SinglePendingOpen == Len(p.paste.requests) <= 1

SuccessfulPasteQueuesOpen ==
  (Len(p.paste.requests) > 0 /\ p'.paste.owner = 0 /\ p'.confirmation.finish = "sent") =>
    p'.confirmation.openDue = p.panel.round + 1
DeferredOpenRecorded == [][SuccessfulPasteQueuesOpen]_p

PendingOpenCompletes ==
  \A round \in 1..MaxRounds:
    (p.confirmation.openDue = round) ~> (p.panel.round = round)

\* TLC checks the negations separately to produce concrete reachability witnesses.
LateSpeechDuringStop == Phase = "stopping" /\ p.panel.speech = "late"
SwitchOverlapsConfirm == Phase = "stopping" /\ p.switchWaiting
CancelWithPrompt == p.confirmation.escapedWithPrompt
AutoRunning == Phase = "auto"
AutoTimeout == Phase = "editing" /\ p.confirmation.autoOutcome = "timeout"
OldScriptCanReturn == p.job # NoJob /\
  (\E job \in p.staleJobs: p.panel.round > job.owner)
SpeechCanReturnAfterCancel == Phase = "closed" /\ p.panel.round \in p.staleSpeech
OldSpeechCanReturn == \E owner \in p.staleSpeech: p.panel.round > owner
QueuedDuringPaste == Phase = "pasting" /\ Len(p.paste.requests) > 0
DeferredAfterSend == Phase = "closed" /\ p.confirmation.openDue # 0
TerminatedRecovery == Phase = "editing" /\ p.panel.error = "terminated"
RetrySameRound == Phase = "auto" /\ p.panel.attempt = 2 /\ p.confirmation.retryingPaste
ChangedTargetSent == p.confirmation.postedTo \in Apps \ {p.panel.openedAt}
DeletedSpeechConfirmed == p.confirmation.collected /\ p.panel.preview = "deleted"
PasteFailureWithRequest == Phase = "editing" /\
  p.confirmation.finish = "restore" /\ p.confirmation.queuedAtCompletion
SpeechAndImeWithAuto == Phase = "auto" /\ p.panel.speech = "late" /\
  HasWord(p.confirmation.beforeScript, "voice") /\ HasWord(p.confirmation.beforeScript, "ime")
DeletedPreviewThenFinal == p.confirmation.collected /\ p.confirmation.deletedSpeech /\
  p.panel.speech = "late" /\ Len(VoiceWords(p.confirmation.beforeScript)) = 0
PreviewThenFinal == p.confirmation.collected /\ p.panel.preview = "committed" /\
  p.confirmation.speechAtCollection = "late" /\ Len(p.confirmation.beforeScript) > 1 /\
  VoiceWords(p.confirmation.beforeScript) = <<Word(p.panel.round, "voice")>>
ConfirmStopReturnsFirst == Phase = "stopping" /\ p.confirmation.stopped /\ p.switchWaiting /\
  p.panel.speech = "pending"
SwitchStopLosesResult == p.confirmation.collected /\ p.panel.speech = "switch-unavailable"
FocusChangesAfterCheck == Phase = "pasting" /\ ~p.paste.sent /\
  p.paste.wasChecked /\ ~p.paste.checked /\ p.front # p.paste.target
PreviewKeptWithoutFinal == p.confirmation.collected /\ p.confirmation.expectedPreview /\
  p.panel.speech = "unavailable" /\
  VoiceWords(p.confirmation.beforeScript) = <<Word(p.panel.round, "voice-preview")>>
SpeechUnavailable == p.confirmation.collected /\ p.panel.speech = "unavailable"
=============================================================================
