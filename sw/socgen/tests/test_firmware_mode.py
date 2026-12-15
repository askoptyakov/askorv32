"""Generator regression tests, no Eclipse or FPGA tools required."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

GENERATOR = Path(__file__).resolve().parents[1] / "socgen.py"


class FirmwareModeTests(unittest.TestCase):
    def generate(self, directory, body):
        cfg = directory / "board.gwsoc"
        cfg.write_text(json.dumps(body), encoding="utf-8")
        return subprocess.run(
            [sys.executable, GENERATOR, cfg, "--firmware-only"],
            capture_output=True, text=True, check=False,
        )

    def test_round_trip_and_default(self):
        with tempfile.TemporaryDirectory() as t:
            d = Path(t)
            marker = d / "soc.h"
            marker.write_bytes(b"existing-soc-description")
            header = d / "firmware_mode.h"
            for mode, value in [(None, 0), ("freertos", 1), ("baremetal", 0)]:
                body = {} if mode is None else {"firmware": {"rtos": mode, "tickHz": 1000}}
                result = self.generate(d, body)
                self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
                self.assertIn(f"#define ASKORV_USE_FREERTOS {value}\n", header.read_text())
                self.assertIn("#define ASKORV_RTOS_TICK_HZ 1000\n", header.read_text())
                self.assertEqual({p.name for p in d.iterdir()}, {"board.gwsoc", "firmware_mode.h", "soc.h"})
                self.assertEqual(marker.read_bytes(), b"existing-soc-description")
            mtime = header.stat().st_mtime_ns
            result = self.generate(d, {"firmware": {"rtos": "baremetal"}})
            self.assertEqual(result.returncode, 0)
            self.assertEqual(header.stat().st_mtime_ns, mtime)

    def test_invalid_firmware_does_not_replace_header(self):
        with tempfile.TemporaryDirectory() as t:
            d = Path(t)
            header = d / "firmware_mode.h"
            header.write_bytes(b"valid-previous-header")
            for fw in ([], {"rtos": "cmsis"}, {"tickHz": 0}, {"tickHz": "1000"}, {"tickHz": True}):
                with self.subTest(fw=fw):
                    result = self.generate(d, {"firmware": fw})
                    self.assertNotEqual(result.returncode, 0)
                    self.assertEqual(header.read_bytes(), b"valid-previous-header")


if __name__ == "__main__":
    unittest.main()
