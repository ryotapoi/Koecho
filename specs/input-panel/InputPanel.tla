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
FrontApps == Apps \cup {"koecho"}
Scripts == {"off", "A", "B"}
UserVoiceKinds == {"voice-local", "voice-edited"}
CurrentVoiceKinds == {"voice-preview", "voice-short", "voice"}
VoiceKinds == UserVoiceKinds \cup CurrentVoiceKinds
Words == {"typed", "edit", "ime", "manual", "autoA", "autoB"} \cup VoiceKinds
Word(round, kind) == [round |-> round, kind |-> kind]
VoiceWords(body) == SelectSeq(body, LAMBDA word: word.kind \in VoiceKinds)
CurrentVoiceWords(body) == SelectSeq(body, LAMBDA word: word.kind \in CurrentVoiceKinds)
WithoutVoice(body) == SelectSeq(body, LAMBDA word: word.kind \notin VoiceKinds)
HasWord(body, kind) == \E i \in 1..Len(body): body[i].kind = kind
WithoutKind(body, kind) == SelectSeq(body, LAMBDA word: word.kind # kind)
UneditedPreviews == {"shown", "committed"}
UserKeptPreviews == {"local", "edited"}
PreviewKind(preview) == CASE preview = "local" -> "voice-local"
                          [] preview = "edited" -> "voice-edited"
                          [] OTHER -> "voice-preview"
ScriptWord(script) == IF script = "A" THEN "autoA" ELSE "autoB"
NoDestination == [round |-> 0, app |-> "none"]
Destination(round, app) == [round |-> round, app |-> app]

Panel(round, phase, body, front, initialPin) ==
  [round |-> round, phase |-> phase, body |-> body, openedAt |-> front,
   attempt |-> 0, inputActions |-> 0, recognitionChanged |-> FALSE, speech |-> "none", marked |-> FALSE, prompt |-> FALSE,
   error |-> "none", preview |-> "none",
   pinnedTarget |-> initialPin,
   lastExternal |-> IF round = 0 \/ front = "koecho" THEN NoDestination ELSE Destination(round, front)]

Confirmation ==
  [expectedScript |-> "off", usedScript |-> "off", choseScript |-> FALSE,
   expectedSettings |-> <<TRUE, FALSE>>, lockedBody |-> <<>>,
   stopped |-> FALSE, expectedIME |-> FALSE, expectedPreview |-> FALSE,
   deletedSpeech |-> FALSE, speechAtCollection |-> "none", beforeScript |-> <<>>, collected |-> FALSE,
   escaped |-> FALSE, escapedWithPrompt |-> FALSE, sends |-> 0, history |-> 0, postedTo |-> "none",
   acceptedTarget |-> "none", autoOutcome |-> "none", queuedAtCompletion |-> FALSE, retryingPaste |-> FALSE, finish |-> "none", openDue |-> 0]

NoPaste == [owner |-> 0, target |-> "none", before |-> <<>>, after |-> <<>>,
            requests |-> <<>>, activatedTo |-> "none", sent |-> FALSE]
NoJob == [owner |-> 0, kind |-> "none"]

Init ==
  \E front \in {"a", "koecho"}:
    p = [panel |-> Panel(0, "closed", <<>>, front, "none"), confirmation |-> Confirmation,
         paste |-> NoPaste, job |-> NoJob, staleJobs |-> {}, staleSpeech |-> {},
         script |-> "off", voice |-> TRUE, language |-> FALSE, front |-> front,
         externalBeforeKoecho |-> "none", switchWaiting |-> FALSE]

Phase == p.panel.phase
Confirming == Phase \in {"stopping", "auto"}
SwitchStoppingWhileEditing == Phase = "editing" /\ p.switchWaiting
StoppingForSpeech == Phase = "stopping" \/ SwitchStoppingWhileEditing
Ready == Phase \in {"editing", "closed"} /\ p.paste.owner = 0
NewRoom == p.panel.round < MaxRounds
NewBody(round) == {<<>>, <<Word(round, "typed")>>}
CanSampleInput == p.panel.inputActions < MaxInputActions

\* ForegroundApplications.beginPanelRound samples the setting on each new round.
Open(s, body, pinAtStart) ==
  LET initialPin == CASE ~pinAtStart -> "none"
                      [] s.front \in Apps -> s.front
                      [] s.externalBeforeKoecho \in Apps -> s.externalBeforeKoecho
                      [] OTHER -> "awaiting"
  IN [s EXCEPT !.panel = Panel(s.panel.round + 1, "editing", body, s.front, initialPin),
               !.confirmation = Confirmation, !.switchWaiting = FALSE]

OpenNewRound ==
  \E body \in NewBody(p.panel.round + 1), pinAtStart \in BOOLEAN:
    p' = Open(p, body, pinAtStart)

\* KoechoApp.handleSingleTap/handleDoubleTap/togglePanel; InputPanelController.showPanel
\* and PanelLifecycleManager.show/clearState. A confirm on the visible panel
\* cannot start another attempt while the previous one is in progress.
OpenWithHotkey ==
  /\ Phase = "closed"
  /\ NewRoom
  /\ OpenNewRound

\* KoechoApp.togglePanel; retain one opening request until ClipboardPaster.paste returns.
HotkeyDuringPaste ==
  /\ Phase = "pasting"
  /\ NewRoom
  /\ IF Fault \in {"early-open", "stale-paste-restore", "stale-paste-target"}
       THEN OpenNewRound
       ELSE /\ Len(p.paste.requests) < 2
            /\ (Len(p.paste.requests) = 0 \/ Fault = "queue-each-hotkey")
            /\ p' = [p EXCEPT !.paste.requests = Append(@, p.panel.round + 1)]

\* ForegroundApplications.observe preserves the previous external app for a
\* future start in Koecho. Within a round it tracks and captures activations.
FocusChanges(app) ==
  [p EXCEPT !.front = app,
            !.externalBeforeKoecho = IF app = "koecho" THEN p.front ELSE "none",
            !.panel.lastExternal =
               IF Phase # "closed" /\ app \in Apps THEN Destination(p.panel.round, app) ELSE @,
            !.panel.pinnedTarget =
               IF Phase # "closed" /\ app \in Apps /\ @ = "awaiting" /\ Fault # "ignore-first-pin-activation"
               THEN app ELSE @]

ChangeForeground ==
  \E app \in FrontApps \ {p.front}: p' = FocusChanges(app)

TrackingTarget(s) ==
  IF s.front \in Apps THEN s.front ELSE s.panel.lastExternal.app

CurrentTarget(s) ==
  IF s.panel.pinnedTarget \in Apps THEN s.panel.pinnedTarget ELSE TrackingTarget(s)

\* InputPanelController.togglePasteTargetPin captures the displayed app or releases the pin.
ToggleTargetPin ==
  /\ Phase = "editing"
  /\ p.panel.pinnedTarget # "none" \/ p.panel.lastExternal.app \in Apps
  /\ p.panel.pinnedTarget # "awaiting" \/ Fault # "block-empty-unpin"
  /\ p' = [p EXCEPT !.panel.pinnedTarget =
          IF @ = "none" THEN p.panel.lastExternal.app ELSE "none"]

\* VoiceInputTextView.shouldChangeText commits the preview before an edit
\* outside its range. An edit of the preview itself is ProtectPreview below.
Edit ==
  /\ Phase = "editing" \/ (Confirming /\ Fault = "edit-while-confirming")
  /\ CanSampleInput
  /\ ~HasWord(p.panel.body, "edit")
  /\ LET takePreview == p.panel.preview = "shown" /\ Fault # "edit-leaves-preview-unowned"
         savedPreview == IF takePreview THEN <<Word(p.panel.round, "voice-local")>> ELSE <<>>
     IN p' = [p EXCEPT !.panel.inputActions = @ + 1,
                       !.panel.body = @ \o savedPreview \o <<Word(p.panel.round, "edit")>>,
                       !.panel.preview = IF takePreview THEN "local" ELSE @,
                       !.panel.error = "none"]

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

\* Editing or moving the cursor can turn a displayed preview into user text.
\* Distinguish it from a preview committed internally for an automatic script.
\* The pending result then belongs to the recognizer session that was running
\* at the capture, and ReceiveFinal discards it.
ProtectPreview ==
  /\ Phase = "editing"
  /\ CanSampleInput
  /\ p.panel.speech = "pending"
  /\ \E preview \in UserKeptPreviews:
       /\ p.panel.preview = "shown" \/ (p.panel.preview = "local" /\ preview = "edited")
       /\ p' = [p EXCEPT !.panel.inputActions = @ + 1, !.panel.preview = preview,
                         !.panel.body = IF p.panel.preview = "shown"
                           THEN Append(@, Word(p.panel.round, PreviewKind(preview)))
                           ELSE [i \in 1..Len(@) |->
                                  IF @[i].kind = "voice-local" THEN Word(p.panel.round, "voice-edited") ELSE @[i]]]

\* VoiceInputCoordinator.voiceInput(didFinalize:). The token "voice" represents
\* the whole final result, including an extension beyond the preview.
\* Keep the recognition outcome independent of the editor write.
ApplyFinal(body, round, preview) ==
  LET committed == preview = "committed"
      final == Word(round, IF Fault = "truncate-final" /\ committed
                           THEN "voice-short" ELSE "voice")
  IN CASE ~committed \/ Fault = "append-final-after-preview" ->
            Append(body, final)
       [] Fault = "keep-committed-preview" -> body
       [] Fault = "move-final-from-preview" -> <<final>> \o WithoutVoice(body)
       [] OTHER -> [i \in 1..Len(body) |->
                      IF body[i].kind = PreviewKind(preview) THEN final ELSE body[i]]

\* A result from the session that was running when the user captured the
\* preview is discarded in every phase, whenever it arrives.
ReceiveFinal(s) ==
  LET captured == s.panel.preview \in UserKeptPreviews
      final == Word(s.panel.round, "voice")
  IN [s EXCEPT !.panel.speech = IF Phase = "editing" THEN "delivered" ELSE "late",
       !.panel.body = CASE captured ->
                            CASE Fault = "replace-user-text-on-editing-final" /\ Phase = "editing" ->
                                   Append(WithoutVoice(@), final)
                              [] Fault = "append-final-after-capture" -> Append(@, final)
                              [] OTHER -> @
                       [] Phase \in {"editing", "manual", "stopping"}
                          /\ (s.panel.preview # "deleted" \/ Fault = "restore-deleted-speech")
                          /\ (Fault # "lose-speech" \/ Phase # "stopping"
                              \/ s.confirmation.expectedScript = "off")
                          -> ApplyFinal(@, s.panel.round, s.panel.preview)
                       [] OTHER -> @,
       !.panel.preview = IF @ = "shown" THEN "none" ELSE @]

\* A final notification for the same utterance can explicitly withdraw a
\* preview. A stop without a final can still commit the last visible text.
ReceiveEmptyFinal(s) ==
  LET keepPreview == Fault = "keep-empty-final-preview"
                     \/ (SwitchStoppingWhileEditing /\ Fault = "keep-switch-preview-after-empty")
      remove == \/ s.panel.preview \in UneditedPreviews /\ ~keepPreview
                \/ s.panel.preview \in UserKeptPreviews /\ Fault = "discard-empty-final-user-text"
  IN [s EXCEPT !.panel.speech = "empty-final",
               !.panel.body = IF remove THEN WithoutKind(@, PreviewKind(s.panel.preview)) ELSE @,
               !.panel.preview = IF remove /\ @ \in UneditedPreviews THEN "withdrawn" ELSE @]

DeliverSpeech ==
  /\ Phase \in {"editing", "stopping"}
  /\ p.panel.speech = "pending"
  /\ \/ p' = ReceiveFinal(p)
     \/ StoppingForSpeech /\ p' = ReceiveEmptyFinal(p)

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
       \cup (IF StoppingForSpeech THEN {ReceiveEmptyFinal(s)} ELSE {})

\* VoiceInputCoordinator.suspendInput/finalizeRemainingVolatile.
CommitPreview(s) ==
  IF s.panel.preview = "shown"
  THEN [s EXCEPT !.panel.body = Append(@, Word(s.panel.round, "voice-preview")),
                 !.panel.preview = "committed"]
  ELSE s

\* InputPanelController.selectLanguage/toggleVoiceInput; VoiceInputCoordinator.switchEngine.
ChangeRecognition ==
  /\ (Phase = "editing" \/ (Confirming /\ Fault = "recognition-while-confirming"))
  /\ CanSampleInput
  /\ ~p.panel.recognitionChanged
  /\ \/ p' = [p EXCEPT !.voice = ~@, !.panel.inputActions = @ + 1, !.switchWaiting = p.voice,
                      !.panel.recognitionChanged = TRUE]
     \/ p' = [p EXCEPT !.language = ~@, !.panel.inputActions = @ + 1, !.switchWaiting = p.voice,
                      !.panel.recognitionChanged = TRUE]

\* VoiceInputCoordinator.switchEngine/disableEngine awaits the initial stop.
\* If confirmation has taken ownership, its collector keeps the fallback.
FinishSwitch ==
  /\ p.switchWaiting
  /\ \E result \in StopResult([p EXCEPT !.switchWaiting = FALSE], "switch-unavailable"):
       LET keepDisplay == SwitchStoppingWhileEditing /\ result.panel.speech = "switch-unavailable"
       IN p' = CASE ~keepDisplay -> result
                 [] Fault = "drop-switch-preview-without-final" /\ result.panel.preview = "shown" ->
                      [result EXCEPT !.panel.preview = "none"]
                 [] OTHER -> CommitPreview(result)

\* VoiceInputCoordinator.stopEngine waits for the already-running switch
\* stop before returning; otherwise it stops SpeechAnalyzerEngine directly.
FinishConfirmStop ==
  /\ Phase = "stopping"
  /\ ~p.confirmation.stopped
  /\ (~p.switchWaiting \/ Fault = "skip-switch-stop")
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
  /\ LET captured == IF Phase = "editing" /\ Fault # "manual-skips-preview-capture" THEN CommitPreview(p) ELSE p
     IN p' = [captured EXCEPT !.panel.inputActions = @ + 1,
               !.panel.phase = CASE Phase # "editing" -> Phase
                                   [] Fault = "manual-starts-before-stop" -> "manual"
                                   [] OTHER -> "manual-stopping",
               !.panel.speech = IF Phase = "editing" /\ @ = "pending" THEN "manual-discarded" ELSE @,
               !.staleSpeech = IF Phase = "editing" /\ p.panel.speech = "pending" THEN @ \cup {p.panel.round} ELSE @,
               !.panel.error = "none",
               !.job = [owner |-> p.panel.round, kind |-> "manual"]]

\* ScriptExecutionService launches the process only after the speech stop.
FinishManualStop ==
  /\ Phase = "manual-stopping"
  /\ (~p.switchWaiting \/ (Fault = "manual-skips-switch-stop"
                          /\ p.panel.speech = "manual-discarded" /\ p.panel.preview = "committed"))
  /\ p' = [p EXCEPT !.panel.phase = "manual"]

\* ScriptExecutionService.execute, VoiceInputCoordinator.finishSuspension and ScriptRunner.run.
FinishManual ==
  /\ Phase = "manual"
  /\ p.job.owner = p.panel.round
  /\ \E outcome \in {"success", "failure", "timeout"}:
       p' = [p EXCEPT !.panel.phase = "editing", !.panel.prompt = FALSE,
                      !.panel.error = IF outcome = "success" THEN "none" ELSE outcome,
                      !.panel.body = CASE outcome = "success" -> ManualOutput(@, p.job)
                                      [] Fault = "manual-drops-input-on-failure" -> WithoutKind(@, "voice-preview")
                                      [] OTHER -> @,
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
        [] Fault = "manual-accepts-old-speech" /\ Phase = "editing" /\ p.panel.round = owner
             /\ p.panel.speech = "manual-discarded" ->
             [consumed EXCEPT !.panel.body = Append(@, Word(owner, "voice"))]
        [] Fault = "late-speech-retagged"
             /\ ((MaxRounds = 1 /\ Phase = "closed") \/ p.panel.round # owner) ->
             [consumed EXCEPT !.panel.body = Append(@, Word(p.panel.round, "voice"))]
        [] OTHER -> consumed

\* InputPanelController.confirm; no destination leaves the editor intact.
NoTarget ==
  /\ Phase = "editing"
  /\ CurrentTarget(p) = "none"
  /\ p' = [p EXCEPT !.panel.error = "no-target",
                    !.panel.body = IF Fault = "drop-edit-on-no-target"
                                   THEN WithoutKind(@, "edit") ELSE @]

\* InputPanelController.confirm/completeConfirmation; snapshot before committing IME.
Confirm ==
  /\ Phase = "editing"
  /\ CurrentTarget(p) \in Apps
  /\ p.panel.attempt < MaxAttempts
  /\ LET marked == IF p.panel.marked /\ Fault # "lose-ime"
                    THEN <<Word(p.panel.round, "ime")>> ELSE <<>>
         started == [p EXCEPT !.panel.phase = "stopping", !.panel.attempt = @ + 1,
                       !.panel.error = "none", !.panel.body = @ \o marked,
                       !.panel.marked = FALSE,
                       !.confirmation = [Confirmation EXCEPT !.expectedScript = p.script,
                           !.acceptedTarget = IF Fault = "ignore-pinned-target"
                                               THEN TrackingTarget(p) ELSE CurrentTarget(p),
                           !.expectedSettings = <<p.voice, p.language>>,
                           !.lockedBody = WithoutVoice(p.panel.body) \o marked,
                           !.expectedIME = p.panel.marked,
                           !.expectedPreview = p.panel.preview \in (UneditedPreviews \cup UserKeptPreviews),
                           !.retryingPaste = p.confirmation.finish = "restore",
                           !.deletedSpeech = p.panel.preview = "deleted"]]
     IN p' = IF p.script = "off" THEN started ELSE CommitPreview(started)

\* InputPanelController.cancel/dismissAsEmptyConfirm and configurePanelCallbacks.
Escape ==
  /\ Phase \in {"editing", "stopping", "manual-stopping", "manual", "auto"}
     \/ (Fault = "cancel-after-close" /\ Phase = "pasting")
  /\ IF p.panel.prompt /\ (Phase = "editing" \/ (Fault = "esc-only-prompt" /\ Phase = "stopping"))
       THEN p' = [p EXCEPT !.panel.prompt = FALSE,
                           !.confirmation.escaped = Confirming]
       ELSE p' = [p EXCEPT
                    !.panel.phase = "closed", !.panel.body = <<>>, !.panel.prompt = FALSE,
                    !.panel.lastExternal = NoDestination, !.switchWaiting = FALSE,
                    !.staleSpeech = IF p.panel.speech = "pending" THEN @ \cup {p.panel.round} ELSE @,
                    !.staleJobs = IF p.job = NoJob \/ Phase = "manual-stopping" THEN @ ELSE @ \cup {p.job},
                    !.job = NoJob, !.paste = NoPaste,
                    !.confirmation.escaped = (Confirming \/ Phase = "pasting"),
                    !.confirmation.acceptedTarget = IF Phase = "pasting" THEN @ ELSE "none",
                    !.confirmation.escapedWithPrompt = Confirming /\ p.panel.prompt]

\* InputPanelController.pasteAndRecord uses the retained app when closing.
CloseForPaste(s, after) ==
  LET target == CASE Fault = "resample-target" -> CurrentTarget(s)
                  [] Fault = "use-opening-app" /\ s.panel.openedAt \in Apps -> s.panel.openedAt
                  [] OTHER -> s.confirmation.acceptedTarget
  IN [s EXCEPT !.panel.phase = "pasting", !.panel.body = <<>>, !.panel.prompt = FALSE,
               !.paste = [owner |-> s.panel.round, target |-> target,
                          before |-> s.confirmation.beforeScript, after |-> after,
                          requests |-> <<>>, activatedTo |-> "none", sent |-> FALSE]]

\* VoiceInputCoordinator.stopEngine; auto replacement and trim have no intervening wait.
\* InputPanelController.finalizeVoiceInput/applyAutoRunScript and
\* ReplacementService.applyRules. The body records ordered provenance at
\* that boundary, abstracting the text transformations.
Collect ==
  /\ Phase = "stopping"
  /\ p.confirmation.stopped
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
                                    !.panel.prompt = FALSE, !.panel.lastExternal = NoDestination,
                                    !.confirmation.acceptedTarget = "none"]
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

\* ClipboardPaster.paste requests activation and waits before sending.
\* The system can refuse the request and leave the foreground unchanged.
ActivatePasteTarget ==
  /\ p.paste.owner # 0
  /\ p.paste.activatedTo = "none"
  /\ LET target == IF Fault = "activate-new-foreground" /\ p.front \in Apps
                   THEN p.front ELSE p.paste.target
     IN \/ p' = [FocusChanges(target) EXCEPT !.paste.activatedTo = target]
        \/ p' = [p EXCEPT !.paste.activatedTo = target]

\* CGEventClient.simulatePaste posts to the system; it has no recipient argument.
\* ClipboardPaster.paste sends only while the target is frontmost. A foreground
\* change between that check and the event delivery is accepted.
SendPaste ==
  /\ p.paste.owner # 0
  /\ p.paste.activatedTo # "none"
  /\ (p.front = p.paste.target \/ Fault = "send-without-front-check")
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
                     !.confirmation.acceptedTarget = "none", !.confirmation.postedTo = "none",
                     !.panel.lastExternal = IF Phase = "pasting" THEN NoDestination ELSE @,
                     !.confirmation.openDue =
                       IF Len(p.paste.requests) > 0 /\ Fault # "forget-open-request"
                       THEN Head(p.paste.requests) ELSE 0,
                     !.panel.phase = IF Phase = "pasting" THEN "closed" ELSE Phase]
        ELSE \E outcome \in {"failure", "timeout", "terminated"} \cup
                          (IF p.paste.activatedTo # "none" /\ p.front # p.paste.target
                           THEN {"not-frontmost"} ELSE {}):
          LET destination == Destination(p.paste.owner, p.paste.target)
          IN p' = CASE Fault = "stale-paste-target" /\ p.panel.round # p.paste.owner ->
               [released EXCEPT !.panel.lastExternal = Destination(p.panel.round, destination.app)]
             [] Fault = "skip-restore-on-timeout" /\ outcome = "timeout" ->
               [released EXCEPT !.panel.phase = "closed"]
             [] OTHER -> [released EXCEPT !.panel.phase = "editing", !.panel.error = outcome,
                     !.panel.body = CASE Fault = "restore-processed-body" -> p.paste.after
                                    [] Fault = "empty-on-target-exit" /\ outcome = "terminated" -> <<>>
                                    [] OTHER -> p.paste.before,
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
  /\ OpenNewRound

\* Fault: release the deferred opening before dispatching showPanel.
DropDeferred ==
  /\ Fault = "drop-deferred-open"
  /\ p.confirmation.openDue # 0
  /\ p' = [p EXCEPT !.confirmation.openDue = 0]

Next ==
  \/ OpenWithHotkey \/ HotkeyDuringPaste \/ ChangeForeground \/ ToggleTargetPin \/ Edit \/ MarkJapanese
  \/ Speak \/ ProtectPreview \/ DeliverSpeech \/ DeleteSpeech \/ ChangeRecognition \/ FinishSwitch \/ FinishConfirmStop
  \/ SelectScript \/ ShowPrompt \/ StartManual \/ FinishManualStop \/ FinishManual \/ LateScript \/ LateSpeech
  \/ NoTarget \/ Confirm \/ Escape \/ Collect \/ FinishAuto \/ ActivatePasteTarget
  \/ SendPaste \/ FinishPaste \/ OpenDeferred \/ DropDeferred

Spec == Init /\ [][Next]_p
        /\ WF_p(FinishSwitch) /\ WF_p(FinishConfirmStop) /\ WF_p(Collect)
        /\ WF_p(FinishManualStop) /\ WF_p(FinishManual) /\ WF_p(FinishAuto) /\ WF_p(FinishPaste)
        /\ WF_p(OpenDeferred)

\* Check the editor, recipient and lifecycle transitions independently of
\* how the fault is injected.
TypeOK ==
  /\ p.panel.round \in 0..MaxRounds
  /\ p.panel.attempt \in 0..MaxAttempts
  /\ p.panel.inputActions \in 0..MaxInputActions
  /\ \A i \in 1..Len(p.panel.body): p.panel.body[i].kind \in Words
  /\ p.panel.phase \in {"closed", "editing", "manual-stopping", "manual", "stopping", "auto", "pasting"}
  /\ p.script \in Scripts
  /\ p.front \in FrontApps
  /\ p.externalBeforeKoecho \in
       (IF p.front = "koecho" THEN Apps \cup {"none"} ELSE {"none"})
  /\ p.panel.pinnedTarget \in Apps \cup {"none", "awaiting"}
  /\ p.confirmation.acceptedTarget \in Apps \cup {"none"}
  /\ p.confirmation.postedTo \in FrontApps \cup {"none"}
  /\ p.paste.target \in Apps \cup {"none"}
  /\ p.paste.activatedTo \in Apps \cup {"none"}

ConfirmStopWaitsForSwitch == Confirming /\ p.confirmation.stopped => ~p.switchWaiting

ManualStartsAfterStop == [] [
  (Phase # "manual" /\ p'.panel.phase = "manual") =>
    (Phase = "manual-stopping" /\ ~p.switchWaiting)
]_p

ManualCapturesInput == [] [
  (Phase = "editing" /\ p'.panel.phase = "manual-stopping") =>
    IF p.panel.preview = "shown"
    THEN /\ p'.panel.preview = "committed"
         /\ p'.panel.body = Append(p.panel.body, Word(p.panel.round, "voice-preview"))
    ELSE UNCHANGED <<p.panel.body, p.panel.preview>>
]_p

ManualFailureKeepsInput == [] [
  (Phase = "manual" /\ p'.panel.phase = "editing" /\ p'.panel.error \in {"failure", "timeout"}) =>
    UNCHANGED p.panel.body
]_p

\* ① Collect only resolved recognition. Keep each utterance once, use the
\* complete final result in place of an internally committed preview, keep a
\* preview the user captured instead of its final result, and honor deletion.
\* Commit marked Japanese text. Otherwise input is lost, duplicated or revived.
SpeechPreserved ==
  /\ Len(CurrentVoiceWords(p.panel.body)) <= 1
  /\ p.confirmation.collected =>
    LET c == p.confirmation
        voice == VoiceWords(c.beforeScript)
        kept == <<Word(p.panel.round, PreviewKind(p.panel.preview))>>
    IN /\ c.speechAtCollection # "pending"
       /\ Len(CurrentVoiceWords(c.beforeScript)) <= 1
       /\ c.expectedIME => HasWord(c.beforeScript, "ime")
       /\ c.deletedSpeech => voice = <<>>
       /\ (~c.deletedSpeech /\ c.speechAtCollection \in {"delivered", "late"}) =>
            voice = IF p.panel.preview \in UserKeptPreviews THEN kept ELSE <<Word(p.panel.round, "voice")>>
       /\ c.speechAtCollection = "empty-final" =>
            voice = IF p.panel.preview \in UserKeptPreviews THEN kept ELSE <<>>
       /\ (~c.deletedSpeech /\ c.expectedPreview
              /\ c.speechAtCollection \in {"unavailable", "switch-unavailable"})
             => voice = kept

\* ① Replacing a committed preview also preserves its position and every
\* other word. Check the transition independently of the collected snapshot.
FinalReplacesPreview ==
  (p.panel.preview = "committed"
   /\ p.panel.speech = "pending" /\
   p'.panel.speech \in {"delivered", "late"} /\ Phase \in {"editing", "manual", "stopping"}) =>
    LET previous == p.panel.body
        next == p'.panel.body
    IN /\ Len(next) = Len(previous)
       /\ \A i \in 1..Len(previous):
             IF previous[i].kind = PreviewKind(p.panel.preview)
             THEN next[i] = Word(p.panel.round, "voice")
             ELSE next[i] = previous[i]
PreviewReplacedInPlace == [][FinalReplacesPreview]_p

EmptyFinalRespectsEdits == [] [
  (StoppingForSpeech /\ p.panel.speech = "pending" /\ p'.panel.speech = "empty-final") =>
    CASE p.panel.preview = "shown" -> p'.panel.preview = "withdrawn" /\ UNCHANGED p.panel.body
      [] p.panel.preview = "committed" -> p'.panel.preview = "withdrawn" /\ p'.panel.body = WithoutKind(p.panel.body, "voice-preview")
      [] OTHER -> UNCHANGED <<p.panel.body, p.panel.preview>>
]_p

SwitchStopKeepsShownPreview == [] [
  (SwitchStoppingWhileEditing /\ ~p'.switchWaiting /\ p'.panel.speech = "switch-unavailable") =>
    IF p.panel.preview = "shown"
    THEN /\ p'.panel.preview = "committed"
         /\ p'.panel.body = Append(p.panel.body, Word(p.panel.round, "voice-preview"))
    ELSE UNCHANGED <<p.panel.body, p.panel.preview>>
]_p

TypingKeepsShownPreview == [] [
  (Phase = "editing" /\ p.panel.preview = "shown" /\ ~HasWord(p.panel.body, "edit")
   /\ HasWord(p'.panel.body, "edit")) =>
    /\ p'.panel.preview = "local"
    /\ p'.panel.body = p.panel.body \o <<Word(p.panel.round, "voice-local"), Word(p.panel.round, "edit")>>
]_p

CapturedPreviewIgnoresFinal == [] [
  (p.panel.preview \in UserKeptPreviews /\ p.panel.speech = "pending"
   /\ p'.panel.speech \in {"delivered", "late"}) =>
    UNCHANGED p.panel.body
]_p

\* ② Each actual word and the remembered external app belong to this round.
PreviousRoundIsolated ==
  /\ \A i \in 1..Len(p.panel.body): p.panel.body[i].round = p.panel.round
  /\ p.panel.lastExternal \in {NoDestination} \cup
       {Destination(p.panel.round, app) : app \in Apps}

\* NoOpenDuringPaste excludes this antecedent in the nominal model.
\* The isolated stale-paste-target fault opens a new round early and checks
\* the actual destination change without checking that other rule.
OldPasteKeepsDestination ==
  (p.paste.owner # 0 /\ p.paste.owner # p.panel.round /\ p'.paste = NoPaste) =>
    UNCHANGED p.panel.lastExternal
PreviousRoundTargetUnchanged == [][OldPasteKeepsDestination]_p

EmptyPinCanBeCleared ==
  (Phase = "editing" /\ p.panel.pinnedTarget = "awaiting") =>
    ENABLED (ToggleTargetPin /\ p'.panel.pinnedTarget = "none")

PinFollowsFirstActivation == [] [
  (Phase # "closed" /\ p'.front \in Apps /\ p'.front # p.front) =>
    CASE p.panel.pinnedTarget = "awaiting" -> p'.panel.pinnedTarget = p'.front
      [] OTHER -> UNCHANGED p.panel.pinnedTarget
]_p

\* ③ All completed work, including errors and timeouts, returns to editing
\* or a closed panel. Otherwise the user may be stuck in a busy state.
ReturnsToInput == ~Ready ~> Ready

\* A Bind the pinned app or the current tracking target at confirm.
DestinationChosenAtConfirm ==
  [] [(Phase = "editing" /\ p'.panel.phase = "stopping") =>
       p'.confirmation.acceptedTarget = CurrentTarget(p)]_p

NoTargetPreservesBody == [][NoTarget => UNCHANGED p.panel.body]_p

\* Request activation of the accepted target and send only while it is frontmost.
PasteTargetAtConfirm ==
  p.paste.owner # 0 =>
    /\ p.paste.target = p.confirmation.acceptedTarget
    /\ p.paste.activatedTo \in {"none", p.confirmation.acceptedTarget}
    /\ (p.paste.sent => p.paste.activatedTo = p.confirmation.acceptedTarget)
    /\ (p.paste.sent => p.confirmation.postedTo = p.confirmation.acceptedTarget)

\* C Esc cancels the round while the panel is open, including with a
\* script prompt visible. Once closed, it cannot abort or restart the
\* send. A canceled round must never post or record its text.
CancellationHonored ==
  p.confirmation.escaped =>
    (Phase = "closed" /\ p.paste = NoPaste /\ p.confirmation.acceptedTarget = "none" /\
     p.confirmation.sends = 0 /\ p.confirmation.history = 0)

\* D No manual script after confirm; otherwise competing work edits the same body.
ManualExcluded == Confirming => p.job.kind # "manual"
\* E Paste failure, including a terminated target, restores the pre-auto
\* body with an error. A new confirm reruns the selected script. Returning
\* processed output instead can lose or double-process the original body.
UnsentPasteReleased == p.paste.owner # 0 /\ ~p.paste.sent /\ p'.paste.owner = 0
RetryRecovery ==
  UnsentPasteReleased =>
    (p'.confirmation.finish = "restore" /\ p'.panel.body = p.paste.before /\ p'.panel.phase = "editing" /\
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
ManualHasCapturedPreview == p.panel.speech = "manual-discarded" /\ p.panel.preview = "committed"
                             /\ p.panel.body = <<Word(p.panel.round, "typed"), Word(p.panel.round, "voice-preview")>>
ManualPreviewCapturedBeforeStop == Phase = "manual-stopping" /\ ManualHasCapturedPreview
                                    /\ p.panel.round \in p.staleSpeech
ManualIgnoresSpeechWhileStopping == Phase = "manual-stopping" /\ ManualHasCapturedPreview
                                     /\ p.panel.round \notin p.staleSpeech
ManualScriptStartsWithCapturedPreview == Phase = "manual" /\ ManualHasCapturedPreview
ManualFailureRestoresPreview == Phase = "editing" /\ ManualHasCapturedPreview /\ p.panel.error = "failure"
                                 /\ p.panel.round \in p.staleSpeech
ManualTimeoutRestoresPreview == Phase = "editing" /\ ManualHasCapturedPreview /\ p.panel.error = "timeout"
ManualWaitsDuringRecognitionSwitch == ManualPreviewCapturedBeforeStop /\ p.switchWaiting
ManualStartsAfterVoiceOffStop == Phase = "manual" /\ ~p.switchWaiting /\ ~p.voice
                                 /\ p.panel.recognitionChanged /\ ManualHasCapturedPreview
OldScriptCanReturn == p.job # NoJob /\
  (\E job \in p.staleJobs: p.panel.round > job.owner)
SpeechCanReturnAfterCancel == Phase = "closed" /\ p.panel.round \in p.staleSpeech
OldSpeechCanReturn == \E owner \in p.staleSpeech: p.panel.round > owner
QueuedDuringPaste == Phase = "pasting" /\ Len(p.paste.requests) > 0
DeferredAfterSend == Phase = "closed" /\ p.confirmation.openDue # 0
TerminatedRecovery == Phase = "editing" /\ p.panel.error = "terminated"
RetrySameRound == Phase = "auto" /\ p.panel.attempt = 2 /\ p.confirmation.retryingPaste
ChangedTargetSent == p.confirmation.acceptedTarget \in Apps \ {p.panel.openedAt} /\
  p.confirmation.postedTo = p.confirmation.acceptedTarget
PinnedTargetWithDifferentForeground == Phase = "stopping" /\ p.front \in Apps /\
  p.confirmation.acceptedTarget = p.panel.pinnedTarget /\ p.panel.pinnedTarget \in Apps \ {p.front}
NoTargetKeepsEditor == Phase = "editing" /\ p.panel.error = "no-target" /\ p.panel.body # <<>>
PreviousAppPinnedAtConfirm == Phase = "stopping" /\ p.panel.openedAt = "koecho" /\
  p.front = "koecho" /\ p.panel.lastExternal = NoDestination /\
  p.panel.pinnedTarget \in Apps /\ p.confirmation.acceptedTarget = p.panel.pinnedTarget
UnpinnedRoundIgnoresEarlierApps == NoTargetKeepsEditor /\ p.panel.openedAt = "koecho" /\
  p.externalBeforeKoecho \in Apps /\ p.panel.pinnedTarget = "none" /\ p.panel.lastExternal = NoDestination
EmptyPinKeepsEditor == NoTargetKeepsEditor /\ p.panel.pinnedTarget = "awaiting"
EmptyPinCapturedAfterNoTarget == NoTargetKeepsEditor /\ p.panel.openedAt = "koecho" /\
  p.front \in Apps /\ p.panel.pinnedTarget \in Apps \ {p.front} /\
  ENABLED (Confirm /\ p'.confirmation.acceptedTarget = p.panel.pinnedTarget)
KoechoUsesLatestExternal == Phase = "stopping" /\ p.panel.openedAt = "koecho" /\
  p.front = "koecho" /\ p.confirmation.acceptedTarget = p.panel.lastExternal.app /\
  p.confirmation.acceptedTarget \in Apps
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
ConfirmWaitsForSwitchResult == Phase = "stopping" /\ ~p.confirmation.stopped /\ p.switchWaiting /\
  p.panel.speech = "pending"
SwitchStopLosesResult == p.confirmation.collected /\ p.panel.speech = "switch-unavailable"
ConfirmationOwnsPreviewAfterSwitch == Phase = "stopping" /\ p.confirmation.stopped /\ ~p.switchWaiting
                                      /\ p.panel.speech = "switch-unavailable" /\ p.panel.preview = "shown"
SwitchKeepsPreviewWithoutFinal == Phase = "editing" /\ ~p.switchWaiting
                                  /\ p.panel.speech = "switch-unavailable" /\ p.panel.preview = "committed"
                                  /\ p.panel.body = <<Word(p.panel.round, "typed"), Word(p.panel.round, "voice-preview")>>
VoiceOffKeepsPreviewWithoutFinal == SwitchKeepsPreviewWithoutFinal /\ ~p.voice
LanguageSwitchKeepsPreviewWithoutFinal == SwitchKeepsPreviewWithoutFinal /\ p.voice /\ p.language
SwitchEmptyRemovesShownPreview == Phase = "editing" /\ p.panel.speech = "empty-final" /\ p.panel.preview = "withdrawn"
                                  /\ p.panel.recognitionChanged /\ p.panel.body = <<Word(p.panel.round, "typed")>>
SwitchReceivesEmptyWhileWaiting == SwitchEmptyRemovesShownPreview /\ p.switchWaiting
SwitchFinishesWithEmpty == SwitchEmptyRemovesShownPreview /\ ~p.switchWaiting
SwitchFinishesWithFinalText == Phase = "editing" /\ p.panel.recognitionChanged /\ ~p.switchWaiting
                              /\ p.panel.speech = "delivered"
                              /\ p.panel.body = <<Word(p.panel.round, "typed"), Word(p.panel.round, "voice")>>
NotFrontmostRestores == Phase = "editing" /\ p.panel.error = "not-frontmost" /\
  p.confirmation.finish = "restore" /\ p.panel.body # <<>>

\* Keep the activation restriction out of Spec so ordinary checks explore both outcomes.
ActivationWitnessNext(succeeds) ==
  /\ Next
  /\ (p.paste.owner # 0 /\ p.paste.activatedTo = "none" /\ p'.paste.activatedTo # "none" =>
        /\ p.front # p.paste.target
        /\ p'.front = (IF succeeds THEN p.paste.target ELSE p.front))
  /\ (~succeeds /\ p.paste.activatedTo # "none" => UNCHANGED p.front)
  /\ (p.panel.error # "not-frontmost" /\ p'.panel.error = "not-frontmost" =>
        /\ UnsentPasteReleased
        /\ p.paste.activatedTo = p.paste.target
        /\ p.front # p.paste.target)
  /\ RetryRecovery

RefusedActivationSpec == Init /\ [][ActivationWitnessNext(FALSE)]_p
FocusChangeBeforeSendSpec == Init /\ [][ActivationWitnessNext(TRUE)]_p
PreviewKeptWithoutFinal == p.confirmation.collected /\ p.confirmation.expectedPreview /\
  p.panel.speech = "unavailable" /\
  VoiceWords(p.confirmation.beforeScript) = <<Word(p.panel.round, "voice-preview")>>
PreviewKeptWithoutFinalWithScript == PreviewKeptWithoutFinal /\ p.confirmation.expectedScript # "off"
SpeechUnavailable == p.confirmation.collected /\ p.panel.speech = "unavailable"
EmptyFinalCollected == p.confirmation.collected /\ p.confirmation.speechAtCollection = "empty-final"
EmptyFinalClearsPreview == EmptyFinalCollected /\ p.confirmation.expectedPreview /\ p.panel.preview = "withdrawn"
                          /\ VoiceWords(p.confirmation.beforeScript) = <<>>
EmptyFinalClearsPreviewWithoutScript == EmptyFinalClearsPreview /\ p.confirmation.expectedScript = "off"
EmptyFinalClearsPreviewWithScript == EmptyFinalClearsPreview /\ Phase = "auto"
                                   /\ p.job = [owner |-> p.panel.round, kind |-> "auto"]
                                   /\ p.confirmation.beforeScript = <<Word(p.panel.round, "typed")>>
                                   /\ p.panel.body = p.confirmation.beforeScript
EmptyFinalKeepsLocalPreview == EmptyFinalCollected /\ p.panel.preview = "local"
                               /\ VoiceWords(p.confirmation.beforeScript) = <<Word(p.panel.round, "voice-local")>>
                               /\ ~HasWord(p.confirmation.beforeScript, "edit")
EmptyFinalKeepsEditedPreview == EmptyFinalCollected /\ p.panel.preview = "edited"
                                /\ VoiceWords(p.confirmation.beforeScript) = <<Word(p.panel.round, "voice-edited")>>
EmptyFinalKeepsPreviewDeleted == EmptyFinalCollected /\ p.confirmation.deletedSpeech
                                 /\ VoiceWords(p.confirmation.beforeScript) = <<>>
EmptyFinalKeepsTypedAndLocalText == EmptyFinalCollected /\ p.panel.preview = "local"
                                   /\ p.confirmation.beforeScript = <<Word(p.panel.round, "typed"),
                                        Word(p.panel.round, "voice-local"), Word(p.panel.round, "edit")>>

CapturedFinalIgnored(speech, preview) == p.confirmation.collected /\ p.confirmation.speechAtCollection = speech
                                         /\ p.panel.preview = preview
                                         /\ p.confirmation.beforeScript = <<Word(p.panel.round, "typed"),
                                               Word(p.panel.round, PreviewKind(preview))>>
EditingFinalIgnoredAfterLocal == CapturedFinalIgnored("delivered", "local")
EditingFinalIgnoredAfterEdit == CapturedFinalIgnored("delivered", "edited")
LateFinalIgnoredAfterLocal == CapturedFinalIgnored("late", "local")
=============================================================================
