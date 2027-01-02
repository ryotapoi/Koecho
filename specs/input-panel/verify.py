#!/usr/bin/env python3

import argparse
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
MODULE = "VoiceInput"
BOUND_NAMES = ("MaxRounds", "MaxWords", "MaxOps")
CASE_TIMEOUT = 900

INVARIANTS = """
TypeOK VoiceStateVisible SpokenOnce SpokenField DeletedStaysOut RoundIsolated MicReleased SpeechKept
DiscardedStaysOut PreviewReturns
""".split()
PROPERTIES = """
EditRetries EditCutsOffHeardSpeech RetryNeedsUser DownloadNeedsFreshStart FailedManualKeepsPrompt SpeechCommitsComposition StopEnds MicEventuallyReleased
""".split()
ACTION_RULES = {"EditRetries", "EditCutsOffHeardSpeech", "RetryNeedsUser", "DownloadNeedsFreshStart", "FailedManualKeepsPrompt", "SpeechCommitsComposition"}

SAFETY_BOUNDS = ((1, 3, 5), (1, 2, 6), (2, 2, 5))
PROPERTY_BOUNDS = (1, 2, 3)
SMALL_BOUNDS = (1, 2, 3)

FAULTS = (
    ("hide-failure", "VoiceStateVisible"),
    ("switch-skips-start", "VoiceStateVisible"),
    ("activation-keeps-capture", "VoiceStateVisible"),
    ("restart-captures-again", "VoiceStateVisible"),
    ("capture-keeps-restart", "VoiceStateVisible"),
    ("restart-keeps-preview-hidden", "PreviewReturns"),
    ("key-skips-retry", "EditRetries"),
    ("cursor-skips-retry", "EditRetries"),
    ("prompt-skips-retry", "EditRetries"),
    ("composition-skips-retry", "EditRetries"),
    ("voice-keeps-restarted", "EditCutsOffHeardSpeech"),
    ("retry-by-itself", "RetryNeedsUser"),
    ("retry-while-failed", "RetryNeedsUser"),
    ("retry-while-retryable", "RetryNeedsUser"),
    ("edit-retries-download", "DownloadNeedsFreshStart"),
    ("final-keeps-shown", "SpokenOnce"),
    ("confirm-appends-final", "SpokenOnce"),
    ("script-confirm-appends-final", "SpokenOnce"),
    ("accept-captured-session", "SpokenOnce"),
    ("prompt-edit-keeps-session", "SpokenOnce"),
    ("auto-final-keeps-shown", "SpokenOnce"),
    ("manual-appends-final", "SpokenOnce"),
    ("manual-final-keeps-shown", "SpokenOnce"),
    ("request-releases-capture", "SpokenOnce"),
    ("old-restart-releases", "SpokenOnce"),
    ("old-round-releases", "SpokenOnce", (2, 2, 5)),
    ("show-captured-preview", "SpokenField"),
    ("captured-final-releases", "SpokenField"),
    ("failure-keeps-destination", "SpokenField", (1, 2, 5)),
    ("accept-captured-session", "DeletedStaysOut"),
    ("late-results", "RoundIsolated", (2, 2, 3)),
    ("empty-final-keeps-shown", "DiscardedStaysOut"),
    ("script-empty-final-keeps-shown", "DiscardedStaysOut"),
    ("auto-final-keeps-shown", "DiscardedStaysOut"),
    ("manual-final-keeps-shown", "DiscardedStaysOut"),
    ("stop-keeps-mic", "MicReleased"),
    ("cancel-keeps-mic", "MicReleased"),
    ("failure-keeps-mic", "MicReleased"),
    ("switch-leaves-engine", "MicReleased"),
    ("confirm-skips-stop", "MicReleased"),
    ("manual-skips-stop", "MicReleased"),
    ("stop-waits-forever", "StopEnds"),
    ("stop-waits-forever", "MicEventuallyReleased"),
    ("stop-discards-results", "SpeechKept"),
    ("stop-finishes-early", "SpeechKept"),
    ("timeout-drops-kept", "SpeechKept"),
    ("advance-forgets-shown", "SpeechKept"),
    ("confirm-drops-shown", "SpeechKept"),
    ("switch-drops-shown", "SpeechKept"),
    ("switch-forgets-shown-prompt", "SpeechKept"),
    ("switch-skips-previous-stop", "SpeechKept"),
    ("edit-drops-shown", "SpeechKept"),
    ("empty-final-drops-captured", "SpeechKept"),
    ("restart-forgets-shown", "SpeechKept"),
    ("speech-skips-composition-commit", "SpeechCommitsComposition"),
    ("manual-drops-shown", "SpeechKept"),
    ("manual-discards-speech", "SpeechKept"),
    ("manual-forgets-stopped", "SpeechKept"),
    ("manual-failure-drops-body", "SpeechKept"),
    ("manual-failure-drops-prompt", "SpeechKept"),
    ("manual-failure-closes-prompt", "FailedManualKeepsPrompt"),
)
KNOWN_COUNTEREXAMPLES = (
    ("count-crossed", "SpokenField"),
    ("count-crossed", "SpeechKept"),
    ("count-cut-off", "SpeechKept"),
)

WITNESSES = (
    "SpeechArrivesDuringConfirm", "ConfirmWaitsForSwitch", "SpeechArrivesDuringSwitch",
    "NextSpeechArrivesDuringConfirm", "NextSpeechArrivesDuringSwitch", "SwitchKeepsShownWithoutFinal",
    "StopTimesOut", "SpeechArrivesDuringManual", "PromptSpeechArrivesDuringManual",
    "NextSpeechArrivesDuringManual", "ManualFailureKeepsPromptSpeech",
    "CapturedSpeechStillArriving", "DeletedSpeechStillArriving",
    "BodyPreviewDuringComposition", "BodyFinalDuringComposition", "EmptyFinalDuringComposition",
    "HeardSpeechBeforeAnotherEdit", "SpeechShownAfterRestart", "CancelledRestartOverlapsRequest",
    "RetrySucceeds", "FailureHiddenByOperation", "ModelUnavailable", "SpeechInBothFields",
    "AutoFailureKeepsPromptSpeech", "CancelledWhileSpeaking", "CancelledWhileStopping",
    "FieldChangedBeforePreview",
)
TWO_ROUND_WITNESSES = ("SpeechInSecondRound", "OldRestartEndsInSecondRound")


def verified_jar():
    default = Path.home() / ".local" / "share" / "tlaplus" / VERSION / "tla2tools.jar"
    path = Path(os.environ.get("TLAPLUS_JAR", default)).expanduser().resolve()
    if not path.is_file():
        raise SystemExit(f"Set TLAPLUS_JAR to tla2tools.jar from TLA+ v{VERSION}: {path}")
    if hashlib.sha256(path.read_bytes()).hexdigest() != JAR_SHA256:
        raise SystemExit(f"Expected tla2tools.jar SHA-256 {JAR_SHA256}: {path}")
    return path


def check(work, jar, label, bounds, *, fault="none", invariants=(), properties=(), witness=None, expected=None, haas=False):
    case = work / label
    case.mkdir()
    source = ROOT / f"{MODULE}.tla"
    model = case / source.name
    shutil.copyfile(source, model)
    if witness:
        text = model.read_text(encoding="utf-8").rstrip()
        module_body = text.rsplit("\n", 1)[0]
        model.write_text(f"{module_body}\nUnreachable == [][~({witness})]_s\n====\n", encoding="utf-8")
        properties = ("Unreachable",)
        expected = ("action", "Unreachable")

    specification = "FairSpec" if properties and not witness else "Spec"
    config = [f"SPECIFICATION {specification}", "CHECK_DEADLOCK FALSE", "CONSTANTS", f'  Fault = "{fault}"']
    config.append(f"  Haas = {str(haas).upper()}")
    config.extend(f"  {key} = {value}" for key, value in zip(BOUND_NAMES, bounds))
    if invariants:
        config.append("INVARIANTS " + " ".join(invariants))
    if properties:
        config.append("PROPERTIES " + " ".join(properties))
    (case / "Check.cfg").write_text("\n".join(config) + "\n", encoding="utf-8")

    start = time.monotonic()
    log_path = case / "tlc.log"
    with tempfile.TemporaryDirectory(prefix="koecho-tlc-states-") as states:
        command = ["java", "-Djava.rmi.server.hostname=127.0.0.1", f"-Djava.io.tmpdir={states}",
                   "-XX:+UseParallelGC", "-Xmx3g", "-cp", str(jar), "tlc2.TLC", "-workers", "2",
                   "-fp", "0", "-seed", "1", "-lncheck", "final",
                   "-metadir", states, "-config", "Check.cfg", MODULE]
        with log_path.open("w", encoding="utf-8") as output:
            try:
                run = subprocess.run(command, cwd=case, stdout=output, stderr=subprocess.STDOUT,
                                     timeout=CASE_TIMEOUT)
            except subprocess.TimeoutExpired:
                raise SystemExit(f"{label}: TLC timed out after {CASE_TIMEOUT}s\n{log_path.read_text()[-7000:]}")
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
        expected_violation_exit_code = 12 if kind == "invariant" else 13
        ok = run.returncode == expected_violation_exit_code and len(errors) == 1 and re.search(pattern, errors[0])
        result = "REACHED" if witness else f"DETECTED {rule}"
    if not ok or warnings:
        errors = "\n".join(line for line in log.splitlines() if line.startswith("Error: "))
        raise SystemExit(f"{label}: unexpected result ({run.returncode})\n{log[-7000:]}\n{errors}")
    counts = re.findall(r"([\d,]+) states generated, ([\d,]+) distinct states found", log)
    summary = f", {counts[-1][1]} distinct states" if counts else ""
    print(f"{label}: {result} (exit {run.returncode}, {duration:.2f}s{summary})", flush=True)


def expect_violation(work, jar, prefix, fault, rule, bounds=SMALL_BOUNDS):
    if rule in INVARIANTS:
        options = dict(invariants=(rule,), expected=("invariant", rule))
    else:
        options = dict(properties=(rule,), expected=("action" if rule in ACTION_RULES else "temporal", rule))
    check(work, jar, f"{prefix}-{fault}-{rule}", bounds, fault=fault, **options)


def run_suite(work, jar):
    for bounds in SAFETY_BOUNDS:
        check(work, jar, "rules-" + "-".join(map(str, bounds)), bounds, invariants=INVARIANTS)
    check(work, jar, "rules-over-time", PROPERTY_BOUNDS, properties=PROPERTIES)
    for bounds in SAFETY_BOUNDS:
        check(work, jar, "haas-rules-" + "-".join(map(str, bounds)), bounds, invariants=INVARIANTS, haas=True)
    check(work, jar, "haas-rules-over-time", PROPERTY_BOUNDS,
          properties=(*PROPERTIES, "HaasRejectsPreEditAudio"), haas=True)
    check(work, jar, "haas-edit-with-queued-audio", SMALL_BOUNDS, witness="HaasEditWithQueuedAudio", haas=True)
    check(work, jar, "fault-haas-replays-pre-edit-audio", SMALL_BOUNDS, haas=True,
          fault="haas-replays-pre-edit-audio", properties=("HaasRejectsPreEditAudio",),
          expected=("action", "HaasRejectsPreEditAudio"))
    for case in FAULTS:
        expect_violation(work, jar, "fault", *case)
    for case in KNOWN_COUNTEREXAMPLES:
        expect_violation(work, jar, "known", *case)
    for witness in WITNESSES:
        check(work, jar, f"reach-{witness}", SMALL_BOUNDS, witness=witness)
    for witness in TWO_ROUND_WITNESSES:
        check(work, jar, f"reach-{witness}", (2, 2, 3), witness=witness)


def main():
    parser = argparse.ArgumentParser(
        description="Check the voice input specification, reachability witnesses, and deliberate faults.")
    parser.add_argument("--logs", type=Path, help="keep configurations and TLC output in a new directory")
    args = parser.parse_args()
    jar = verified_jar()
    if args.logs:
        work = args.logs.resolve()
        work.mkdir(parents=True)
        run_suite(work, jar)
    else:
        with tempfile.TemporaryDirectory(prefix="koecho-voice-input-") as directory:
            run_suite(Path(directory), jar)


if __name__ == "__main__":
    main()
