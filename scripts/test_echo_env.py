from pathlib import Path
import shutil
import unittest

from surfaces import echo_env


class EchoEnvTests(unittest.TestCase):
    def test_displays_stdin_byte_for_byte(self):
        script = Path(__file__).resolve().parents[1] / "examples" / "echo-env.sh"
        environment = {
            "PATH": "/usr/bin:/bin",
            "KOECHO_SELECTION": "selected",
            "KOECHO_SELECTION_START": "1",
            "KOECHO_SELECTION_END": "9",
            "KOECHO_PROMPT": "prompt",
        }
        environment_output = (
            b"=== Environment ===\n"
            b"KOECHO_SELECTION: selected\n"
            b"KOECHO_SELECTION_START: 1\n"
            b"KOECHO_SELECTION_END: 9\n"
            b"KOECHO_PROMPT: prompt\n"
        )
        inputs = (
            b"",
            "日本語".encode("utf-8"),
            b"text\n",
            b"text\n\n\n",
            rb"literal\nbackslash",
            b"-n",
        )
        shells = ["/bin/sh"]
        if dash := shutil.which("dash"):
            shells.append(dash)

        for shell in shells:
            for payload in inputs:
                with self.subTest(shell=shell, payload=payload):
                    output = echo_env(script, environment, payload, shell=shell)
                    self.assertEqual(
                        output,
                        b"=== Input (stdin) ===\n" + payload + b"\n\n" + environment_output,
                    )
