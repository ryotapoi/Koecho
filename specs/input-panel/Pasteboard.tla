------------------------------ MODULE Pasteboard ------------------------------
EXTENDS Naturals

CONSTANT Fault, MaxPastes, MaxCopies
VARIABLE s

Original == <<"user", 0>>
Empty == <<"empty", 0>>
NoWrite == <<"none", 0>>
RestorePhases == {"checked", "cleared"}
PasteWrites == {<<"koecho", i>> : i \in 1..MaxPastes}
CopyWrites == {<<"user", i>> : i \in 1..MaxCopies}

Init ==
  s = [clip |-> Original, saved |-> Empty, recorded |-> NoWrite,
       posted |-> NoWrite, clearedCopy |-> "none", phase |-> "idle",
       pastes |-> 0, copies |-> 0, reusedSave |-> FALSE]

\* ClipboardPaster.paste saves or reuses the snapshot, then writes the text.
\* The preparation through a successful setString is abstracted as one step.
\* Only a successful send leaves the controller available during restore delay.
WritePaste ==
  /\ (s.phase = "idle" \/ (s.phase = "waiting" /\ s.posted # NoWrite))
  /\ s.pastes < MaxPastes
  /\ LET id == s.pastes + 1
         stillOwned == s.recorded # NoWrite /\ s.clip = s.recorded
     IN s' = [s EXCEPT !.pastes = id, !.saved = IF stillOwned THEN @ ELSE s.clip,
                       !.clip = <<"koecho", id>>, !.recorded = NoWrite,
                       !.posted = NoWrite, !.clearedCopy = "none",
                       !.phase = "recording", !.reusedSave = stillOwned]

\* The read after setString records whichever write is current at that point.
RecordChangeCount ==
  /\ s.phase = "recording"
  /\ s' = [s EXCEPT !.recorded = s.clip, !.phase = "sending"]

\* Another process can write even during synchronous main-actor code.
ExternalCopy ==
  /\ s.copies < MaxCopies
  /\ s' = [s EXCEPT !.copies = @ + 1, !.clip = <<"user", s.copies + 1>>]

\* simulatePaste posts the keys. Model the leading content available then,
\* without modeling key delivery or when the recipient reads the pasteboard.
PostPaste ==
  /\ s.phase = "sending"
  /\ s' = [s EXCEPT !.posted = s.clip, !.phase = "waiting"]

\* On failure the controller invokes the same restore without posting.
SendFailed ==
  /\ s.phase = "sending"
  /\ s' = [s EXCEPT !.phase = "waiting"]

\* The write token abstracts changeCount independently of the text.
CheckRestore ==
  /\ s.phase = "waiting"
  /\ IF s.clip = s.recorded \/ Fault = "overwrite-new-copy"
        THEN s' = [s EXCEPT !.phase = "checked"]
        ELSE s' = [s EXCEPT !.phase = "idle", !.recorded = NoWrite, !.saved = Empty]

\* NSPasteboard has no public conditional replacement by changeCount.
\* restorePasteboard clears and then writes without yielding the main actor.
ClearForRestore ==
  /\ s.phase = "checked"
  /\ s' = [s EXCEPT !.phase = "cleared", !.clip = Empty,
                    !.clearedCopy = CASE s.clip \notin CopyWrites -> "none"
                                      [] s.clip = s.recorded -> "recorded"
                                      [] OTHER -> "after-check"]

\* An empty snapshot needs no write. The model tracks the leading content:
\* after a copy following the clear, a write may fail or append items.
FinishRestore ==
  /\ s.phase = "cleared"
  /\ \E written \in BOOLEAN:
       s' = [s EXCEPT !.phase = "idle", !.recorded = NoWrite, !.saved = Empty,
                       !.clip = IF written /\ s.clip = Empty THEN s.saved ELSE @]

SendEnds == PostPaste \/ SendFailed
Next == WritePaste \/ RecordChangeCount \/ ExternalCopy \/ SendEnds
        \/ CheckRestore \/ ClearForRestore \/ FinishRestore
Spec == Init /\ [][Next]_s /\ WF_s(RecordChangeCount) /\ WF_s(SendEnds)
             /\ WF_s(CheckRestore) /\ WF_s(ClearForRestore) /\ WF_s(FinishRestore)

TypeOK ==
  /\ s.pastes \in 0..MaxPastes
  /\ s.copies \in 0..MaxCopies
  /\ s.phase \in {"idle", "recording", "sending", "waiting"} \cup RestorePhases
  /\ s.recorded \in {NoWrite} \cup PasteWrites \cup CopyWrites
  /\ ((s.phase \in {"idle", "recording"}) <=> (s.recorded = NoWrite))
  /\ s.posted \in {NoWrite} \cup PasteWrites \cup CopyWrites
  /\ s.clearedCopy \in {"none", "recorded", "after-check"}

\* J Skip restoration if the count read at the restore check differs from
\* the recorded count. An external copy may already be the recorded write.
ChecksChangedClipboard ==
  (s.phase = "waiting" /\ s.clip # s.recorded /\ s'.pastes = s.pastes) =>
    /\ s'.phase \notin RestorePhases
    /\ (s'.copies = s.copies => s'.clip = s.clip)
RestoreSkipsChangedClipboard == [][ChecksChangedClipboard]_s

CopyWhileWaitingToSend == s.phase = "sending" /\ s.clip \in CopyWrites
CopyWhileRestoreDue == s.phase = "waiting" /\ s.clip \in CopyWrites /\ s.clip # s.recorded
ExternalCopyAvailableForPaste ==
  /\ s.phase = "waiting" /\ s.posted \in CopyWrites /\ s.posted # s.recorded
RecordedCopyAvailableForPaste ==
  /\ s.phase = "waiting" /\ s.posted \in CopyWrites /\ s.posted = s.recorded
OriginalRestoredAfterOneCopy ==
  s.pastes = 1 /\ s.copies = 1 /\ s.phase = "idle" /\ s.clip = Original
CopyLostAfterRecording == OriginalRestoredAfterOneCopy /\ s.clearedCopy = "recorded"
CopyLostAfterCheck == OriginalRestoredAfterOneCopy /\ s.clearedCopy = "after-check"
ConsecutiveOwnedWrites == s.pastes = 2 /\ s.copies = 0 /\ s.reusedSave
OriginalRestored ==
  /\ ConsecutiveOwnedWrites
  /\ s.posted = <<"koecho", 2>>
  /\ s.phase = "idle" /\ s.clip = Original
=============================================================================
