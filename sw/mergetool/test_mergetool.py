"""Автономная проверка распаковкой всех байтов из готового потока GW2A-18.

python sw/mergetool/test_mergetool.py
python sw/mergetool/test_mergetool.py --exe --pnr hw/boards/tangprimer20k/impl/pnr
"""

import argparse
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest


HERE = Path(__file__).resolve().parent
COMMAND = [sys.executable, HERE / "mergetool.py"]
PNR = []
# По таблице GW2A-18. Нумерация битов идёт от младшего бита младшего
# байта, начиная от правого края SP. Не импортируем код записи.
OFFSETS = [
    [0, 9, 17, 26, 35, 43, 51, 61, 77, 86, 95, 103, 112, 121, 129, 138],
    [1, 10, 18, 27, 36, 44, 52, 62, 78, 88, 96, 104, 113, 122, 130, 139],
    [6, 14, 23, 32, 40, 49, 58, 66, 84, 92, 101, 110, 118, 127, 135, 144],
    [7, 16, 24, 33, 41, 50, 59, 68, 85, 93, 102, 111, 119, 128, 136, 145],
]


def decode(lines, row, slot):
    base = {10: 1607, 28: 1863, 46: 2119}[row]
    right = (3286 if row == 28 else 3106) - 180 * slot
    if row == 28 and slot >= 8:
        right -= 360
    data = bytearray(2048)
    for n in range(2048):
        y = base - (0, 128, 64, 192)[(n // 2) % 4] - (n // 8) % 64
        columns = OFFSETS[n // 512]
        for b in range(8):
            if lines[y][right - columns[8 * (n % 2) + b]] == "1":
                data[n] |= 1 << b
    return data


def pattern(size, salt):
    # Уникальные маркеры старших адресов важны для проверки исходного
    # порога 0x8000 и границ банков по 8 КиБ.
    raw = bytearray((i * 43 + (i >> 7) + salt) % 256 for i in range(size))
    for n in range(size // 8192):
        raw[n*8192:n*8192+4] = bytes([salt, n, 0x5a, n+1])
        raw[(n+1)*8192-4:(n+1)*8192] = bytes([0xd1, 255-n, salt, 0xfe])
    return bytes(raw)


def layout(ikb, dkb):
    physical = [(r, s) for r, count in [(10, 16), (28, 14), (46, 16)] for s in range(count)]
    return {(bank, offset // 4, offset % 4): physical.pop(0)
            for bank, kb in (("i", ikb), ("d", dkb)) for offset in range(kb // 2)}


def posp(slots):
    # Обратный порядок проверяет числовую сортировку каналов и кластеров.
    return "".join(f"cpu/{bank}mem/cluster[{c}].sector[{b}].bsram PLACE_BSRAM_R{r}[{s}]\n"
                   for (bank, c, b), (r, s) in reversed(slots.items()))


class MergeToolTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        self.binary = root / "riscv.bin"
        self.map = root / "riscv.posp"
        self.fs = root / "riscv.fs"
        self.fs.write_bytes(b"//Device: GW2A-18\n//Header\n" + (b"1"*3300+b"\n")*2120)
        self.output = root / "merged.fs"

    def run_tool(self, kb=None, failure=False):
        args = [] if kb is None else ["--imem-kb", str(kb)]
        result = subprocess.run([*COMMAND, self.binary, self.map, self.fs, self.output, *args],
                                capture_output=True, encoding="utf-8", timeout=60)
        if failure:
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("MergeTool", result.stderr)
            self.assertFalse(self.output.exists(), "Неверная карта не должна создавать .fs")
        else:
            self.assertEqual(result.returncode, 0, result.stderr)
            return [line for line in self.output.read_text().splitlines() if not line.startswith("//")]

    def check_image(self, slots, ikb, dkb, short=False, explicit=False):
        code = pattern(ikb*1024, 17)
        data = pattern(dkb*1024, 83)
        if short:
            code = code[:13]
            data = b""
            self.binary.write_bytes(code)
        else:
            self.binary.write_bytes(code.ljust(65536 if ikb == 64 else 32768, b"\0") + data)
        lines = self.run_tool(ikb if explicit else None)
        for (bank, c, lane), (row, slot) in slots.items():
            ref = code if bank == "i" else data
            expected = ref[c*8192+lane:(c+1)*8192:4].ljust(2048, b"\0")
            self.assertEqual(bytes(decode(lines,row,slot)), expected, (bank, c, lane))
        return lines

    def test_sizes(self):
        for ikb, dkb in ((8, 8), (16, 16), (32, 8), (64, 16)):
            with self.subTest(imem=ikb, dmem=dkb):
                slots = layout(ikb, dkb)
                self.map.write_text(posp(slots) + "other/ram PLACE_BSRAM_R46[15]\n")
                lines = self.check_image(slots, ikb, dkb)
                self.assertEqual(decode(lines,46,15), b"\xff"*2048)

    def test_empty_tail(self):
        slots = layout(64, 8)
        self.map.write_text(posp(slots))
        self.check_image(slots, 64, 8, short=True, explicit=True)

    def test_guardrails(self):
        self.binary.write_bytes(b"\x01")
        slots = layout(64, 8)
        self.map.write_text(posp(slots))
        self.run_tool(32, failure=True)
        self.map.write_text(posp(layout(32, 8)))
        self.run_tool(64, failure=True)
        slots["d",0,0] = slots["i",7,3]
        self.map.write_text(posp(slots))
        self.run_tool(failure=True)
        slots = layout(64, 8)
        del slots["i",4,1]
        self.map.write_text(posp(slots))
        self.run_tool(failure=True)
        self.map.write_text(posp(layout(16, 8)))
        for address in (0x4000, 0xa000):
            self.binary.write_bytes(bytes(address)+b"\x01")
            self.run_tool(failure=True)

    def test_hardware_layout(self):
        if not PNR:
            self.skipTest("Передайте --pnr для проверки реальной трассировки GW2A-18")
        for path in PNR:
            self.map = path / "riscv.posp"
            self.fs = path / "riscv.fs"
            matches = re.findall(r"([id])mem/cluster\[(\d+)\]\.sector\[(\d+)\]\.bsram"
                                 r"\s+PLACE_BSRAM_R(\d+)\[(\d+)\]", self.map.read_text())
            slots = {(bank,int(c),int(b)): (int(r),int(s)) for bank,c,b,r,s in matches}
            ikb, dkb = [sum(name == bank for name,_,_ in slots)*2 for bank in "id"]
            self.assertIn(ikb, (8,16,32,64))
            self.check_image(slots, ikb, dkb, explicit=True)
            print(f"PASS {path}: IMEM {ikb} KiB + DMEM {dkb} KiB, {(ikb+dkb)*1024} bytes")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--exe", action="store_true", help="Проверять собранный mergetool.exe")
    parser.add_argument("--pnr", action="append", type=Path, default=[], help="Каталог с riscv.fs и riscv.posp GW2A-18")
    args, unittests = parser.parse_known_args()
    if args.exe:
        COMMAND = [HERE / "mergetool.exe"]
    PNR = args.pnr
    unittest.main(argv=[sys.argv[0], *unittests])
