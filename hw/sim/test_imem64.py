"""IMEM 64 КиБ: генерация, компоновка, чтение и запись, исполнение на стыке банков."""
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest

import run_tests as sim

ROOT = sim.HW_DIR.parent
SOCGEN = ROOT / "sw/socgen/socgen.py"
MPM = ROOT / "fw/boards/mpm_can/mpm_can.gwsoc"


class Imem64Test(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.work = Path(work.name)

    def test_socgen_and_linker(self):
        # Generate board files only inside the temporary project.
        config = json.loads(MPM.read_text(encoding="utf-8"))
        config["paths"] = {"hw": "hw", "soc": "soc.h"}
        (self.work / "hw").mkdir()
        cfg = self.work / "test.gwsoc"
        prefix = sim.find_riscv_prefix()
        (self.work / "app.S").write_text(
            ".text\n.globl main\nmain: j main\n.data\n.word 0xA504FE11\n", encoding="ascii")
        for kb in (64, 32, 16, 8):
            with self.subTest(imem_kb=kb):
                config["core"]["imem"]["kb"] = kb
                cfg.write_text(json.dumps(config), encoding="utf-8")
                for flags in (["--firmware-only"], []):
                    result = sim.run([sys.executable, SOCGEN, cfg, *flags])
                    self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                    header = (self.work / "firmware_mode.h").read_text(encoding="utf-8")
                    self.assertEqual("#define ASKORV_IMEM64 1" in header, kb == 64)
                self.assertRegex((self.work / "soc.h").read_text(encoding="cp1251"),
                                 rf"#define SOC_IMEM_BYTES\s+{kb*1024}U")
                self.assertRegex((self.work / "hw/top.sv").read_text(encoding="utf-8"),
                                 rf"BSRAM_IMEM_SIZE\s*=\s*{kb}\b")
                subprocess.run([prefix + "gcc", "-march=rv32im_zicsr", "-mabi=ilp32", "-nostdlib",
                                "-I.", "-T", ROOT / "fw/GW1NR9.lds", ROOT / "fw/Core/Startup/start.S",
                                "app.S", "-o", "app.elf"], cwd=self.work, check=True)
                subprocess.run([prefix + "objcopy", "-O", "binary", "-j", ".text", "-j", ".data",
                                "app.elf", "app.bin"], cwd=self.work, check=True)
                data_at = 0x10000 if kb == 64 else 0x8000
                self.assertEqual((self.work / "app.bin").read_bytes()[data_at:], bytes.fromhex("11 fe 04 a5"))

        # 64 + 32 KiB would need 48 blocks, while the GW2A-18 has 46.
        config["core"]["imem"]["kb"] = 64
        config["core"]["dmem"]["kb"] = 32
        cfg.write_text(json.dumps(config), encoding="utf-8")
        result = sim.run([sys.executable, SOCGEN, cfg, "--check"])
        self.assertNotEqual(result.returncode, 0)
        self.assertRegex(result.stdout, r"BSRAM: .*48.*46")

    def test_all_words(self):
        image = "".join(f"{0xA50C0000 + addr:08x}\n" for addr in range(0, 65536, 4))
        (self.work / "i.mem").write_text(image, encoding="ascii")
        subprocess.run([sim.need("iverilog"), "-g2012", "-s", "tb_mem64", "-o", "mem64.vvp",
                        sim.SIM_DIR / "tb_mem64.sv", sim.HW_DIR / "src/mem.sv", sim.find_prim_sim()],
                       cwd=self.work, check=True)
        subprocess.run([sim.need("vvp"), "-n", "mem64.vvp"], cwd=self.work, check=True, timeout=120)

    def test_execute(self):
        # The reset vector at 0 and instructions at 0x8000 must not alias.
        result = sim.run([sys.executable, sim.SIM_DIR / "run_tests.py", "--imem-kb", "64",
                          "--text-base", "0x7ffc", "add", "lw", "jal", "dbg"])
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(len(re.findall(r"PASS \(", result.stdout)), 8, result.stdout)


if __name__ == "__main__":
    unittest.main()
