#!/usr/bin/env python3
"""Check the input panel specification, reachability witnesses, and deliberate faults."""

import argparse
from collections import Counter
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parent
VERSION = "1.7.4"
JAR_SHA256 = "936a262061c914694dfd669a543be24573c45d5aa0ff20a8b96b23d01e050e88"
PANEL_TWO_ROUND_TIMEOUT = 1800

INVARIANTS = """
TypeOK SpeechPreserved PreviousRoundIsolated PasteTargetAtConfirm CancellationHonored
ManualExcluded OneSend ScriptFixedAtConfirm
EditingLocked RecognitionLocked ScriptSelectionLocked NoOpenDuringPaste SinglePendingOpen ConfirmStopWaitsForSwitch
EmptyPinCanBeCleared
""".split()
PROPERTIES = """
ReturnsToInput PendingOpenCompletes RetryRestoresBeforeScript AutoFailureSafe DeferredOpenRecorded
ScriptOwnedByRound SpeechOwnedByRound PreviousRoundTargetUnchanged PreviewReplacedInPlace
EmptyFinalRespectsEdits SwitchStopKeepsShownPreview TypingKeepsShownPreview CapturedPreviewIgnoresFinal
ManualCapturesInput ManualStartsAfterStop ManualFailureKeepsInput
DestinationChosenAtConfirm PinFollowsFirstActivation NoTargetPreservesBody
""".split()

# (fault, violated rule). Each run checks only the named rule.
FAULTS = (
    ("lose-speech", "SpeechPreserved"),
    ("skip-switch-stop", "SpeechPreserved"),
    ("skip-switch-stop", "ConfirmStopWaitsForSwitch"),
    ("stop-leaves-result-pending", "SpeechPreserved"),
    ("append-final-after-preview", "SpeechPreserved"),
    ("keep-committed-preview", "SpeechPreserved"),
    ("truncate-final", "SpeechPreserved"),
    ("move-final-from-preview", "PreviewReplacedInPlace"),
    ("discard-stop-preview", "SpeechPreserved"),
    ("lose-ime", "SpeechPreserved"),
    ("restore-deleted-speech", "SpeechPreserved"),
    ("keep-empty-final-preview", "EmptyFinalRespectsEdits"),
    ("discard-empty-final-user-text", "EmptyFinalRespectsEdits"),
    ("drop-switch-preview-without-final", "SwitchStopKeepsShownPreview"),
    ("keep-switch-preview-after-empty", "EmptyFinalRespectsEdits"),
    ("edit-leaves-preview-unowned", "TypingKeepsShownPreview"),
    ("replace-user-text-on-editing-final", "CapturedPreviewIgnoresFinal"),
    ("append-final-after-capture", "CapturedPreviewIgnoresFinal"),
    ("stale-paste-restore", "PreviousRoundIsolated"),
    ("stale-paste-target", "PreviousRoundTargetUnchanged"),
    ("late-script-writes", "PreviousRoundIsolated"),
    ("late-speech-writes", "PreviousRoundIsolated"),
    ("stuck-after-result", "ReturnsToInput"),
    ("use-opening-app", "PasteTargetAtConfirm"),
    ("ignore-pinned-target", "DestinationChosenAtConfirm"),
    ("ignore-first-pin-activation", "PinFollowsFirstActivation"),
    ("block-empty-unpin", "EmptyPinCanBeCleared"),
    ("resample-target", "PasteTargetAtConfirm"),
    ("activate-new-foreground", "PasteTargetAtConfirm"),
    ("send-without-front-check", "PasteTargetAtConfirm"),
    ("drop-edit-on-no-target", "NoTargetPreservesBody"),
    ("esc-only-prompt", "CancellationHonored"),
    ("cancel-after-close", "CancellationHonored"),
    ("manual-during-confirm", "ManualExcluded"),
    ("manual-skips-preview-capture", "ManualCapturesInput"),
    ("manual-starts-before-stop", "ManualStartsAfterStop"),
    ("manual-skips-switch-stop", "ManualStartsAfterStop"),
    ("manual-drops-input-on-failure", "ManualFailureKeepsInput"),
    ("manual-accepts-old-speech", "SpeechOwnedByRound"),
    ("restore-processed-body", "RetryRestoresBeforeScript"),
    ("empty-on-target-exit", "RetryRestoresBeforeScript"),
    ("skip-restore-on-timeout", "RetryRestoresBeforeScript"),
    ("double-send", "OneSend"),
    ("late-script-writes", "ScriptOwnedByRound"),
    ("late-script-retagged", "ScriptOwnedByRound"),
    ("late-script-cleans-new-job", "ScriptOwnedByRound"),
    ("resample-script", "ScriptFixedAtConfirm"),
    ("paste-after-script-error", "AutoFailureSafe"),
    ("edit-while-confirming", "EditingLocked"),
    ("recognition-while-confirming", "RecognitionLocked"),
    ("select-while-confirming", "ScriptSelectionLocked"),
    ("early-open", "NoOpenDuringPaste"),
    ("queue-each-hotkey", "SinglePendingOpen"),
    ("forget-open-request", "DeferredOpenRecorded"),
    ("drop-deferred-open", "PendingOpenCompletes"),
    ("open-after-failure", "RetryRestoresBeforeScript"),
)

# (predicate that must be reached, minimum bounds for the witness).
WITNESSES = (
    ("LateSpeechDuringStop", 1, 1),
    ("SwitchOverlapsConfirm", 1, 1),
    ("CancelWithPrompt", 1, 1),
    ("AutoRunning", 1, 1),
    ("AutoTimeout", 1, 1),
    ("OldScriptCanReturn", 2, 1),
    ("OldSpeechCanReturn", 2, 1),
    ("SpeechCanReturnAfterCancel", 1, 1),
    ("QueuedDuringPaste", 2, 1),
    ("DeferredAfterSend", 2, 1),
    ("PasteFailureWithRequest", 2, 1),
    ("TerminatedRecovery", 1, 1),
    ("RetrySameRound", 1, 2),
    ("ChangedTargetSent", 1, 1),
    ("PinnedTargetWithDifferentForeground", 1, 1),
    ("DeletedSpeechConfirmed", 1, 1),
    ("SpeechUnavailable", 1, 1),
    ("ConfirmWaitsForSwitchResult", 1, 1),
    ("SwitchStopLosesResult", 1, 1),
    ("ConfirmationOwnsPreviewAfterSwitch", 1, 1),
    ("VoiceOffKeepsPreviewWithoutFinal", 1, 1),
    ("LanguageSwitchKeepsPreviewWithoutFinal", 1, 1),
    ("SwitchReceivesEmptyWhileWaiting", 1, 1),
    ("SwitchFinishesWithEmpty", 1, 1),
    ("SwitchFinishesWithFinalText", 1, 1),
    ("ManualPreviewCapturedBeforeStop", 1, 1),
    ("ManualIgnoresSpeechWhileStopping", 1, 1),
    ("ManualScriptStartsWithCapturedPreview", 1, 1),
    ("ManualFailureRestoresPreview", 1, 1),
    ("ManualTimeoutRestoresPreview", 1, 1),
    ("DeletedPreviewThenFinal", 1, 1),
    ("PreviewThenFinal", 1, 1),
    ("PreviewKeptWithoutFinal", 1, 1),
    ("PreviewKeptWithoutFinalWithScript", 1, 1),
    ("EmptyFinalClearsPreviewWithoutScript", 1, 1),
    ("EmptyFinalClearsPreviewWithScript", 1, 1),
    ("EmptyFinalKeepsLocalPreview", 1, 1),
    ("EmptyFinalKeepsEditedPreview", 1, 1),
    ("EmptyFinalKeepsPreviewDeleted", 1, 1),
    ("EmptyFinalKeepsTypedAndLocalText", 1, 1),
    ("EditingFinalIgnoredAfterLocal", 1, 1),
    ("EditingFinalIgnoredAfterEdit", 1, 1),
    ("LateFinalIgnoredAfterLocal", 1, 1),
    ("NoTargetKeepsEditor", 1, 1),
    ("PreviousAppPinnedAtConfirm", 1, 1),
    ("UnpinnedRoundIgnoresEarlierApps", 2, 1),
    ("EmptyPinKeepsEditor", 1, 1),
    ("EmptyPinCapturedAfterNoTarget", 1, 1),
    ("KoechoUsesLatestExternal", 1, 1),
)
CLIPBOARD_WITNESSES = (
    "CopyWhileWaitingToSend", "CopyWhileRestoreDue",
    "ExternalCopyAvailableForPaste", "RecordedCopyAvailableForPaste",
    "CopyLostAfterRecording", "CopyLostAfterCheck", "ConsecutiveOwnedWrites", "OriginalRestored",
)
CLIPBOARD_RULE = "RestoreSkipsChangedClipboard"
VOICE_BOUNDS = (2, 3, 2)
VOICE_RULES = ("TypeOK", "BodyFollowsEdits", "WaitFollowsEvents", "PreviewSuppressed", "PreviewResumes",
               "StaleSpeechHidden", "ResumeNeedsNewSession")
VOICE_RECOVERY_PROPERTY = "RecoveryFollowsEvents"
VOICE_RECOVERY_FAULTS = ("auto-retry-failure", "skip-key-retry", "skip-cursor-retry",
                         "restart-while-voice-off", "skip-voice-start")
VOICE_FAULTS = (
    ("omit-key", "BodyFollowsEdits"),
    ("double-key", "BodyFollowsEdits"),
    ("omit-local", "BodyFollowsEdits"),
    ("double-local", "BodyFollowsEdits"),
    ("omit-final", "BodyFollowsEdits"),
    ("double-final", "BodyFollowsEdits"),
    ("revert-edit", "BodyFollowsEdits"),
    ("restore-deletion", "BodyFollowsEdits"),
    ("drop-repeated-final", "BodyFollowsEdits"),
    ("drop-repeated-preview", "PreviewResumes"),
    ("show-while-waiting", "PreviewSuppressed"),
    ("ignore-started-after-local", "WaitFollowsEvents"),
    ("ignore-nonempty-final", "WaitFollowsEvents"),
    ("ignore-empty-final", "WaitFollowsEvents"),
    ("release-on-start", "WaitFollowsEvents"),
    ("release-on-failure", "WaitFollowsEvents"),
    ("release-on-old-success", "WaitFollowsEvents"),
    ("wait-again-after-final", "WaitFollowsEvents"),
    ("accept-stale-final", "BodyFollowsEdits"),
    ("release-on-stale-final", "WaitFollowsEvents"),
    ("show-stale-preview", "StaleSpeechHidden"),
    ("keep-restart-on-capture", "ResumeNeedsNewSession"),
)
VOICE_WITNESSES = (
    "KeyFinalizesPreview", "CursorFinalizesAtFront", "PendingKeepsWaiting",
    "FailedRestartKeepsWaiting", "RetryRestartsWaiting", "OldCompletionKeepsWaiting",
    "CaptureAbortsRestart", "RestartStartedAfterLocal", "FinalArrivesFirst",
    "EmptyFinalArrivesFirst", "RestartAfterFinalStaysOpen", "AnotherLocalWaits", "RepeatedSpeech",
    "EditSurvivesFinal", "DeletionSurvivesFinal", "StaleFinalDiscarded", "FreshFinalAfterCapture",
    "RepeatedFailureKeepsWaiting", "KeyRetryAcceptsFinal", "CursorRetryAcceptsFinal",
    "VoiceToggleAcceptsFinal",
)
BOUND_NAMES = {
    "InputPanel": ("MaxRounds", "MaxAttempts", "MaxInputActions"),
    "Pasteboard": ("MaxPastes", "MaxCopies"),
    "VoiceLocalFinalization": ("MaxRounds", "MaxEdits", "MaxRestarts"),
}


def verified_jar():
    default = Path.home() / ".local" / "share" / "tlaplus" / VERSION / "tla2tools.jar"
    path = Path(os.environ.get("TLAPLUS_JAR", default)).expanduser().resolve()
    if not path.is_file():
        raise SystemExit(f"Set TLAPLUS_JAR to tla2tools.jar from TLA+ v{VERSION}: {path}")
    if hashlib.sha256(path.read_bytes()).hexdigest() != JAR_SHA256:
        raise SystemExit(f"Expected tla2tools.jar SHA-256 {JAR_SHA256}: {path}")
    return path


def check(work, jar, label, module, bounds, *, fault="none", invariants=(),
          properties=(), witness=None, specification="Spec", expected=None, timeout=180):
    case = work / label
    case.mkdir()
    source = ROOT / f"{module}.tla"
    model = case / source.name
    shutil.copyfile(source, model)
    if witness:
        text = model.read_text(encoding="utf-8").rstrip()
        module_body = text.rsplit("\n", 1)[0]
        model.write_text(f"{module_body}\nUnreachable == ~{witness}\n====\n", encoding="utf-8")
        invariants = ("Unreachable",)
        expected = ("invariant", "Unreachable")

    constants = BOUND_NAMES[module]
    if module == "InputPanel" and len(bounds) == 2:
        bounds = (*bounds, 2)
    config = [f"SPECIFICATION {specification}", "CHECK_DEADLOCK FALSE", "CONSTANTS", f'  Fault = "{fault}"']
    config.extend(f"  {key} = {value}" for key, value in zip(constants, bounds))
    if invariants:
        config.append("INVARIANTS " + " ".join(invariants))
    if properties:
        config.append("PROPERTIES " + " ".join(properties))
    (case / "Check.cfg").write_text("\n".join(config) + "\n", encoding="utf-8")

    command = ["java", "-Djava.rmi.server.hostname=127.0.0.1", "-XX:+UseParallelGC",
               "-Xmx3g", "-cp", str(jar), "tlc2.TLC", "-workers", "2",
               "-fp", "0", "-seed", "1", "-lncheck", "final"]
    start = time.monotonic()
    log_path = case / "tlc.log"
    with tempfile.TemporaryDirectory(prefix="koecho-tlc-states-") as states:
        invocation = [*command, "-metadir", states, "-config", "Check.cfg", module]
        with log_path.open("w", encoding="utf-8") as output:
            try:
                run = subprocess.run(invocation, cwd=case, stdout=output, stderr=subprocess.STDOUT,
                                     timeout=timeout)
            except subprocess.TimeoutExpired:
                raise SystemExit(f"{label}: TLC timed out after {timeout}s\n{log_path.read_text()[-7000:]}")
    log = log_path.read_text(encoding="utf-8")
    duration = time.monotonic() - start
    trace_headers = {"The behavior up to this point is:",
                     "The following behavior constitutes a counter-example:"}
    errors = [message for message in re.findall(r"^Error: (.*)", log, flags=re.MULTILINE)
              if message not in trace_headers]
    warnings = re.findall(r"^Warning: (.*)", log, flags=re.MULTILINE)
    if expected is None:
        ok = run.returncode == 0 and not errors and "No error has been found" in log
        result = "PASS"
    else:
        kind, rule = expected
        pattern = {
            "invariant": rf"^Invariant {rule} is violated\.",
            "action": rf"^Action property {rule} is violated\.",
            "temporal": r"^Temporal propert(y|ies).*violated",
        }[kind]
        # Each counterexample case checks one property. A parse error, crash, or
        # unrelated failure is never a successful mutation or reachability run.
        exit_code = 12 if kind == "invariant" else 13
        ok = run.returncode == exit_code and len(errors) == 1 and re.search(pattern, errors[0])
        result = "REACHED" if witness else f"DETECTED {rule}"
    if not ok or warnings:
        raise SystemExit(f"{label}: unexpected result ({run.returncode})\n{log[-7000:]}")
    counts = re.findall(r"([\d,]+) states generated, ([\d,]+) distinct states found", log)
    summary = f", {counts[-1][1]} distinct states" if counts else ""
    print(f"{label}: {result} (exit {run.returncode}, {duration:.2f}s{summary})", flush=True)


def run_suite(work, jar):
    check(work, jar, "panel-two-rounds", "InputPanel", (2, 1, 2),
          invariants=INVARIANTS, properties=PROPERTIES, timeout=PANEL_TWO_ROUND_TIMEOUT)
    check(work, jar, "panel-retry", "InputPanel", (1, 2, 2),
          invariants=INVARIANTS, properties=PROPERTIES)
    check(work, jar, "panel-combined-input", "InputPanel", (1, 1, 3),
          invariants=INVARIANTS, properties=PROPERTIES, timeout=300)
    check(work, jar, "clipboard", "Pasteboard", (2, 2),
          invariants=("TypeOK",), properties=(CLIPBOARD_RULE,))

    action_rules = {"RetryRestoresBeforeScript", "AutoFailureSafe", "DeferredOpenRecorded",
                    "ScriptOwnedByRound", "SpeechOwnedByRound", "PreviousRoundTargetUnchanged", "PreviewReplacedInPlace",
                    "EmptyFinalRespectsEdits", "SwitchStopKeepsShownPreview",
                    "TypingKeepsShownPreview", "CapturedPreviewIgnoresFinal",
                    "ManualCapturesInput", "ManualStartsAfterStop", "ManualFailureKeepsInput",
                    "DestinationChosenAtConfirm", "PinFollowsFirstActivation", "NoTargetPreservesBody"}
    two_round_faults = {"stale-paste-restore", "stale-paste-target", "late-speech-writes", "late-script-writes",
                        "late-script-retagged", "late-script-cleans-new-job", "early-open", "forget-open-request",
                        "drop-deferred-open", "open-after-failure", "queue-each-hotkey"}
    fault_counts = Counter(fault for fault, _ in FAULTS)
    for fault, rule in FAULTS:
        if rule in INVARIANTS:
            options = dict(invariants=(rule,), expected=("invariant", rule))
        else:
            kind = "action" if rule in action_rules else "temporal"
            options = dict(properties=(rule,), expected=(kind, rule))
        label = f"fault-{fault}-{rule}" if fault_counts[fault] > 1 else f"fault-{fault}"
        bounds = (1, 1, 3) if fault == "manual-skips-switch-stop" else (2 if fault in two_round_faults else 1, 1)
        if fault == "drop-deferred-open":
            options["timeout"] = 900
        check(work, jar, label, "InputPanel", bounds,
              fault=fault, **options)
    for rounds in (1, 2):
        check(work, jar, f"fault-late-speech-retagged-{rounds}-rounds", "InputPanel", (rounds, 1),
              fault="late-speech-retagged", properties=("SpeechOwnedByRound",),
              expected=("action", "SpeechOwnedByRound"))
    check(work, jar, "fault-overwrite-new-copy", "Pasteboard", (1, 1),
          fault="overwrite-new-copy", properties=(CLIPBOARD_RULE,),
          expected=("action", CLIPBOARD_RULE))

    for witness, rounds, attempts in WITNESSES:
        check(work, jar, f"reach-{witness}", "InputPanel", (rounds, attempts), witness=witness)
    for label, specification in (("RefusedActivationRestores", "RefusedActivationSpec"),
                                 ("FocusChangeBeforeSendRestores", "FocusChangeBeforeSendSpec")):
        check(work, jar, f"reach-{label}", "InputPanel", (1, 1),
              witness="NotFrontmostRestores", specification=specification)
    check(work, jar, "reach-SpeechAndImeWithAuto", "InputPanel", (1, 1, 3),
          witness="SpeechAndImeWithAuto")
    check(work, jar, "reach-ManualWaitsDuringRecognitionSwitch", "InputPanel", (1, 1, 3),
          witness="ManualWaitsDuringRecognitionSwitch")
    check(work, jar, "reach-ManualStartsAfterVoiceOffStop", "InputPanel", (1, 1, 3),
          witness="ManualStartsAfterVoiceOffStop")
    for witness in CLIPBOARD_WITNESSES:
        check(work, jar, f"reach-{witness}", "Pasteboard", (2, 2), witness=witness)

    module = "VoiceLocalFinalization"
    check(work, jar, "voice-local-finalization", module, VOICE_BOUNDS, invariants=VOICE_RULES,
          properties=(VOICE_RECOVERY_PROPERTY,))
    for fault, rule in VOICE_FAULTS:
        check(work, jar, f"fault-voice-{fault}", module, VOICE_BOUNDS,
              fault=fault, invariants=(rule,), expected=("invariant", rule))
    for fault in VOICE_RECOVERY_FAULTS:
        check(work, jar, f"fault-voice-{fault}", module, VOICE_BOUNDS,
              fault=fault, properties=(VOICE_RECOVERY_PROPERTY,),
              expected=("action", VOICE_RECOVERY_PROPERTY))
    for witness in VOICE_WITNESSES:
        check(work, jar, f"reach-voice-{witness}", module, VOICE_BOUNDS, witness=witness)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--logs", type=Path, help="keep configurations and TLC output in a new directory")
    args = parser.parse_args()
    jar = verified_jar()
    if args.logs:
        work = args.logs.resolve()
        work.mkdir(parents=True)
        run_suite(work, jar)
    else:
        with tempfile.TemporaryDirectory(prefix="koecho-input-panel-") as directory:
            run_suite(Path(directory), jar)


if __name__ == "__main__":
    main()
