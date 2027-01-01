from importlib.util import module_from_spec, spec_from_file_location
from pathlib import Path
import re
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

runner_path = Path(__file__).resolve().parents[1] / "specs" / "input-panel" / "verify.py"
runner_spec = spec_from_file_location("input_panel_verify", runner_path)
verifier = module_from_spec(runner_spec)
runner_spec.loader.exec_module(verifier)


class VoiceInputVerificationTests(unittest.TestCase):
    def test_adding_another_rule_for_a_fault_keeps_case_directories_distinct(self):
        def create_case_directory(work, jar, label, bounds, **options):
            (work / label).mkdir()

        faults = (("stop-keeps-mic", "MicReleased"), ("stop-keeps-mic", "SpeechKept"))
        with TemporaryDirectory() as directory:
            work = Path(directory)
            with patch.object(verifier, "FAULTS", faults), \
                 patch.object(verifier, "check", side_effect=create_case_directory):
                verifier.run_suite(work, Path("unused.jar"))

            self.assertEqual(
                {case.name for case in work.glob("fault-stop-keeps-mic-*")},
                {"fault-stop-keeps-mic-MicReleased", "fault-stop-keeps-mic-SpeechKept"},
            )

    def test_every_fault_and_rule_in_the_model_is_checked(self):
        model = (runner_path.parent / f"{verifier.MODULE}.tla").read_text(encoding="utf-8")
        with patch.object(verifier, "check") as check:
            verifier.run_suite(Path("unused"), Path("unused.jar"))
        options = [call.kwargs for call in check.call_args_list]
        faults = {case["fault"] for case in options if "fault" in case}
        detected_rules = {case["expected"][1] for case in options if "fault" in case}
        checked_rules = {
            rule for case in options if "fault" not in case
            for key in ("invariants", "properties") for rule in case.get(key, ())
        }

        self.assertEqual(faults, set(re.findall(r'Fault (?:=|#) "([a-z-]+)"', model)))
        self.assertEqual(detected_rules | {"TypeOK"}, checked_rules)
