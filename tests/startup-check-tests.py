#!/usr/bin/env python3
"""Exercise strict-startup classification without Emacs or package operations."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class StartupChecks(unittest.TestCase):
    def run_check(self, output, status=0):
        with tempfile.TemporaryDirectory(prefix="rata-startup-check-") as directory:
            fake = Path(directory) / "just"
            fake.write_text(
                '#!/bin/sh\n[ "$1" = batch ] || exit 99\n'
                'printf "%s\\n" "$RATA_FAKE_STARTUP_OUTPUT"\n'
                'exit "$RATA_FAKE_STARTUP_STATUS"\n'
            )
            fake.chmod(0o700)
            environment = dict(os.environ, PATH=directory + os.pathsep + os.environ["PATH"],
                               RATA_FAKE_STARTUP_OUTPUT=output, RATA_FAKE_STARTUP_STATUS=str(status))
            return subprocess.run(["bash", str(ROOT / "scripts/check-startup.sh")],
                                  env=environment, capture_output=True, text=True, timeout=10)

    def test_invalid_mcp_fails(self):
        result = self.run_check("Warning (init-mcp): Invalid MCP registry entry fixture: command must be nonblank text")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("MCP", result.stderr)

    def test_missing_executable_is_graceful(self):
        result = self.run_check("Warning (init-mcp): MCP fixture: executable missing: fixture-tool; server disabled")
        self.assertEqual(result.returncode, 0)

    def test_load_order_warnings_still_fail(self):
        for warning in ("Org version mismatch", "fixture loaded before Elpaca activation"):
            with self.subTest(warning=warning):
                self.assertNotEqual(self.run_check(warning).returncode, 0)

    def test_batch_failure_propagates(self):
        self.assertEqual(self.run_check("Fixture failed", 17).returncode, 17)


if __name__ == "__main__":
    unittest.main()
