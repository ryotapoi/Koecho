------------------------------ MODULE Pasteboard ------------------------------
EXTENDS Naturals

CONSTANT Fault, MaxPastes, MaxCopies
VARIABLE s

Original == <<"user", 0>>

Init ==
  s = [clip |-> Original, saved |-> Original, owner |-> 0, restoreDue |-> 0,
       sending |-> FALSE, pastes |-> 0, copies |-> 0, reusedSave |-> FALSE, checked |-> FALSE]

\* ClipboardPaster.paste: preserve the original across consecutive owned writes.
Prepare ==
  /\ ~s.sending
  /\ s.pastes < MaxPastes
  /\ LET id == s.pastes + 1
         stillOwned == s.owner # 0 /\ s.clip = <<"koecho", s.owner>>
     IN s' = [s EXCEPT !.pastes = id, !.saved = IF stillOwned THEN @ ELSE s.clip,
                       !.owner = id, !.clip = <<"koecho", id>>, !.sending = TRUE,
                       !.restoreDue = 0, !.reusedSave = stillOwned, !.checked = FALSE]

\* NSPasteboard writers can copy during the send delay or during the delayed restoration.
ExternalCopy ==
  /\ s.copies < MaxCopies
  /\ s' = [s EXCEPT !.copies = @ + 1, !.clip = <<"user", s.copies + 1>>]

\* ClipboardPaster.paste schedules restoration on success. The controller
\* requests the same ownership-checked restoration on failure.
SendEnds ==
  /\ s.sending
  /\ s' = [s EXCEPT !.sending = FALSE, !.restoreDue = s.owner]

\* ClipboardPaster.restoreClipboard: ownership describes a write, not its string.
CheckOwnershipEarly ==
  /\ Fault = "restore-from-stale-check"
  /\ s.restoreDue # 0
  /\ s.clip = <<"koecho", s.owner>>
  /\ s' = [s EXCEPT !.checked = TRUE]

Restore ==
  /\ s.restoreDue # 0
  /\ s' = [s EXCEPT !.restoreDue = 0, !.owner = 0, !.checked = FALSE,
                    !.clip = IF Fault = "overwrite-new-copy" \/ s.checked \/ s.clip = <<"koecho", s.owner>>
                              THEN s.saved ELSE @]

Next == Prepare \/ ExternalCopy \/ SendEnds \/ CheckOwnershipEarly \/ Restore
Spec == Init /\ [][Next]_s /\ WF_s(SendEnds) /\ WF_s(Restore)

TypeOK ==
  /\ s.pastes \in 0..MaxPastes
  /\ s.copies \in 0..MaxCopies
  /\ s.owner \in 0..MaxPastes
  /\ s.restoreDue \in {0, s.owner}

\* J A later user copy survives restoration, even when the string is the
\* same. Writes are compared by identity. The required conditional write
\* is abstract; splitting its check and write is checked as a fault.
\* A copy before posting may become the content pasted, per the agreement.
RestoreKeepsNewCopy ==
  (s.restoreDue # 0 /\ s'.restoreDue = 0 /\ s'.pastes = s.pastes /\ s.clip[1] = "user") =>
    s'.clip = s.clip
NewCopyPreserved == [][RestoreKeepsNewCopy]_s

CopyWhileWaitingToSend == s.sending /\ s.clip[1] = "user"
CopyWhileRestoreDue == s.restoreDue # 0 /\ s.clip[1] = "user"
ConsecutiveOwnedWrites == s.pastes = 2 /\ s.reusedSave
OriginalRestored == s.pastes = 2 /\ s.copies = 0 /\ s.owner = 0 /\ s.clip = Original
=============================================================================
