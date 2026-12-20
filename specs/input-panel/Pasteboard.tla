------------------------------ MODULE Pasteboard ------------------------------
EXTENDS Naturals

CONSTANT Fault, MaxPastes, MaxCopies
VARIABLE s

Original == <<"user", 0>>
Empty == <<"empty", 0>>
NoWrite == <<"none", 0>>
RestorePhases == {"checked", "cleared"}
ClearWrite(id) == <<"paste-clear", id>>
PasteWrites == {<<"koecho", i>> : i \in 1..MaxPastes}
CopyWrites == {<<"user", i>> : i \in 1..MaxCopies}

\* A paste clear has empty content. Its following text write keeps the same count.
CurrentChange == IF s.clip \in PasteWrites THEN ClearWrite(s.clip[2]) ELSE s.clip

Init ==
  s = [clip |-> Original, saved |-> Empty, recorded |-> NoWrite,
       posted |-> NoWrite, copyRace |-> "none", phase |-> "idle",
       pastes |-> 0, copies |-> 0, reusedSave |-> FALSE]

\* Only a successful send leaves the controller available during restore delay.
PreparePaste ==
  /\ (s.phase = "idle" \/ (s.phase = "waiting" /\ s.posted # NoWrite))
  /\ s.pastes < MaxPastes
  /\ LET stillOwned == s.recorded # NoWrite /\ CurrentChange = s.recorded
     IN s' = [s EXCEPT !.pastes = @ + 1, !.saved = IF stillOwned THEN @ ELSE s.clip,
                       !.recorded = NoWrite, !.posted = NoWrite, !.copyRace = "none",
                       !.phase = "prepared", !.reusedSave = stillOwned]

ClearForPaste ==
  /\ s.phase = "prepared"
  /\ s' = [s EXCEPT !.clip = ClearWrite(s.pastes), !.recorded = ClearWrite(s.pastes),
                    !.phase = "writing",
                    !.copyRace = IF s.clip \in CopyWrites /\ s.clip # s.saved THEN "after-save" ELSE @]

\* A write after an external copy can append to it or fail.
WritePaste ==
  /\ s.phase = "writing"
  /\ \E written \in BOOLEAN:
       s' = [s EXCEPT !.phase = IF written THEN "sending" ELSE "waiting",
                       !.clip = IF written /\ s.clip = s.recorded THEN <<"koecho", s.pastes>> ELSE @,
                       !.copyRace = IF s.clip \in CopyWrites THEN "after-paste-clear" ELSE @]

\* Another process can write even during synchronous main-actor code.
ExternalCopy ==
  /\ s.copies < MaxCopies
  /\ s' = [s EXCEPT !.copies = @ + 1, !.clip = <<"user", s.copies + 1>>]

\* Model the leading content available when the keys are posted,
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
  /\ IF CurrentChange = s.recorded \/ Fault = "overwrite-new-copy"
        THEN s' = [s EXCEPT !.phase = "checked"]
        ELSE s' = [s EXCEPT !.phase = "idle", !.recorded = NoWrite, !.saved = Empty]

\* NSPasteboard has no public conditional replacement by changeCount.
\* Restoration clears and then writes without yielding the main actor.
ClearForRestore ==
  /\ s.phase = "checked"
  /\ s' = [s EXCEPT !.phase = "cleared", !.clip = Empty,
                    !.copyRace = IF s.clip \in CopyWrites THEN "after-check" ELSE @]

\* An empty snapshot needs no write. The model tracks the leading content:
\* after a copy following the clear, a write may fail or append items.
FinishRestore ==
  /\ s.phase = "cleared"
  /\ \E written \in BOOLEAN:
       s' = [s EXCEPT !.phase = "idle", !.recorded = NoWrite, !.saved = Empty,
                       !.clip = IF written /\ s.clip = Empty THEN s.saved ELSE @]

SendEnds == PostPaste \/ SendFailed
Next == PreparePaste \/ ClearForPaste \/ WritePaste \/ ExternalCopy \/ SendEnds
        \/ CheckRestore \/ ClearForRestore \/ FinishRestore
Spec == Init /\ [][Next]_s /\ WF_s(ClearForPaste) /\ WF_s(WritePaste) /\ WF_s(SendEnds)
             /\ WF_s(CheckRestore) /\ WF_s(ClearForRestore) /\ WF_s(FinishRestore)

TypeOK ==
  /\ s.pastes \in 0..MaxPastes
  /\ s.copies \in 0..MaxCopies
  /\ s.phase \in {"idle", "prepared", "writing", "sending", "waiting"} \cup RestorePhases
  /\ s.recorded = IF s.phase \in {"idle", "prepared"} THEN NoWrite ELSE ClearWrite(s.pastes)
  /\ s.posted \in {NoWrite} \cup PasteWrites \cup CopyWrites
  /\ s.copyRace \in {"none", "after-save", "after-paste-clear", "after-check"}

\* J Skip restoration if the count read at the restore check differs from
\* the count returned by the paste clear.
ChecksChangedClipboard ==
  (s.phase = "waiting" /\ CurrentChange # s.recorded /\ s'.pastes = s.pastes) =>
    /\ s'.phase \notin RestorePhases
    /\ (s'.copies = s.copies => s'.clip = s.clip)
RestoreSkipsChangedClipboard == [][ChecksChangedClipboard]_s

CopyWhileWaitingToSend == s.phase = "sending" /\ s.clip \in CopyWrites
CopyWhileRestoreDue == s.phase = "waiting" /\ s.clip \in CopyWrites /\ CurrentChange # s.recorded
ExternalCopyAvailableForPaste ==
  s.phase = "waiting" /\ s.posted \in CopyWrites
CopyAfterPasteClearSurvivesRestore ==
  /\ s.pastes = 1 /\ s.copies = 1 /\ s.phase = "idle" /\ s.copyRace = "after-paste-clear"
  /\ s.posted \in CopyWrites /\ s.clip = s.posted
OriginalRestoredAfterOneCopy ==
  s.pastes = 1 /\ s.copies = 1 /\ s.phase = "idle" /\ s.clip = Original
CopyLostAfterSave == OriginalRestoredAfterOneCopy /\ s.copyRace = "after-save"
CopyLostAfterCheck == OriginalRestoredAfterOneCopy /\ s.copyRace = "after-check"
ConsecutiveOwnedWrites == s.pastes = 2 /\ s.copies = 0 /\ s.reusedSave
OriginalRestored ==
  /\ ConsecutiveOwnedWrites
  /\ s.posted = <<"koecho", 2>>
  /\ s.phase = "idle" /\ s.clip = Original
=============================================================================
