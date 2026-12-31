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
                {case.name for case in work.glob("fault-*")},
                {"fault-stop-keeps-mic-MicReleased", "fault-stop-keeps-mic-SpeechKept"},
            )

    def test_every_fault_and_witness_in_the_model_is_checked(self):
        model = (runner_path.parent / f"{verifier.MODULE}.tla").read_text(encoding="utf-8")
        cases = (*verifier.FAULTS, *verifier.KNOWN_COUNTEREXAMPLES)

        self.assertEqual({case[0] for case in cases}, set(re.findall(r'Fault (?:=|#) "([a-z-]+)"', model)))
        self.assertEqual(
            {case[1] for case in cases} | {"TypeOK"}, {*verifier.INVARIANTS, *verifier.PROPERTIES})
