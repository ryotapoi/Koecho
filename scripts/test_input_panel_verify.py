"""Regression check for the input panel verifier's case directories."""

from importlib.util import module_from_spec, spec_from_file_location
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

runner_path = Path(__file__).resolve().parents[1] / "specs" / "input-panel" / "verify.py"
runner_spec = spec_from_file_location("input_panel_verify", runner_path)
verifier = module_from_spec(runner_spec)
runner_spec.loader.exec_module(verifier)


class InputPanelVerificationTests(unittest.TestCase):
    def test_adding_another_rule_for_a_fault_keeps_case_directories_distinct(self):
        def create_case_directory(work, jar, label, module, bounds, **options):
            (work / label).mkdir()

        faults = (*verifier.FAULTS, ("lose-speech", "OneSend"))
        with TemporaryDirectory() as directory:
            work = Path(directory)
            with patch.object(verifier, "FAULTS", faults), \
                 patch.object(verifier, "check", side_effect=create_case_directory):
                verifier.run_suite(work, Path("unused.jar"))

            self.assertEqual(
                {case.name for case in work.glob("fault-lose-speech*")},
                {"fault-lose-speech-SpeechPreserved", "fault-lose-speech-OneSend"},
            )
            self.assertTrue((work / "reach-voice-VoiceToggleAcceptsFinal").is_dir())
