#Для создания исполнительного файла EXE используем строку:
#pyinstaller --onefile sw/mergetool/mergetool.py

import argparse
from pathlib import Path
import re
import sys

#0.1 Соотносим блоки BSRAM и начальные позиции записи в строке *.fs - по кристаллам (кристалл - из заголовка .fs,
#строка //Device). Найдено опытным путём: GW1NR-9 - разбор в README.md; GW2A-18 - серией пробных сборок (README.md,
#раздел «GW2A-18»): раскладка битов внутри блока та же, другие только ряды блоков и их положение в строке.
#  zones  - ряд блоков BSRAM (R10 в .posp) -> (номер последней строки ряда в файле, позиции правого края блоков по индексу)
#  header - сколько строк комментариев заголовка заложено в номера строк (файл с другим заголовком - сдвиг)
#  width  - ширина окна блока в строке: GW1NR-9 - 155 символов (как было в mergetool), GW2A-18 - 146 (только данные)
LAYOUTS = {
    "GW1N": dict(header=21, width=155, zones={
                  #    0    1    2    3    4    5    6    7   8   9  10
        "10": (999 - 1, [2570, 2390, 2210, 2030, 1850, 1670, 1490, 950, 770, 590, 410]),
                  #    0    1    2    3    4    5    6    7    8    9   10  11  12  13  14
        "28": (1255 - 1, [2750, 2570, 2390, 2210, 2030, 1850, 1670, 1490, 1310, 1130, 950, 770, 590, 410, 230])}),
    #GW2A-18: 46 блоков в трёх рядах; номера строк - без заголовка (0 - первая строка данных после комментариев)
    "GW2A": dict(header=0, width=146, zones={
        "10": (1607, [3106 - 180 * k for k in range(16)]),
        "28": (1863, [3286 - 180 * k for k in range(8)] + [1486 - 180 * k for k in range(6)]),
        "46": (2119, [3106 - 180 * k for k in range(16)])}),
}
#0.2 Позиции изменяемых битов при каждом новом проходе строки BSRAM файла *.fs (одинаковы у GW1NR-9 и GW2A-18)
bit_loc_pas0 = [138,129,121,112,103,95,86,77,61,51,43,35,26,17,9,0]                                 #Позиции битов для первого прохода
bit_loc_pas1 = [139,130,122,113,104,96,88,78,62,52,44,36,27,18,10,1]                                #Позиции битов для второго прохода
bit_loc_pas2 = [144,135,127,118,110,101,92,84,66,58,49,40,32,23,14,6]                               #Позиции битов для третьего прохода
bit_loc_pas3 = [145,136,128,119,111,102,93,85,68,59,50,41,33,24,16,7]                               #Позиции битов для четвертого прохода
bit_loc_pas = [bit_loc_pas0, bit_loc_pas1, bit_loc_pas2, bit_loc_pas3]                              #Собираем массивы в один лист для дальнейшей работы с ним

CLUSTER_BYTES = 8192
# В одном кластере четыре SP. Каждый SP хранит свою байтовую дорожку слова.
LOCATION = re.compile(
    r"(?:^|[/.])([id]mem)/(?:cluster\[(\d+)\]\.sector\[(\d+)\]\.bsram|sp_inst_(\d+))"
    r"\s+PLACE_BSRAM_R(\d+)\[(\d+)\]\s*$"
)


def placements(text):
    """Получить IMEM и DMEM в логическом порядке. Не уплотнять пропуски."""
    banks = {"imem": {}, "dmem": {}}
    occupied = set()
    for line in text.splitlines():
        if "PLACE_BSRAM_" not in line:
            continue
        match = LOCATION.search(line.strip())
        if not match:
            if re.search(r"(?:^|[/.])[id]mem/", line.strip()):
                raise ValueError(f"неизвестный формат блока памяти в .posp: {line}")
            continue
        bank, cluster, lane, legacy, row, number = match.groups()
        key = (int(cluster or 0), int(lane or legacy))
        loc = (row, int(number))
        if key in banks[bank] or loc in occupied:
            raise ValueError(f"повтор логического или физического блока в .posp: {line}")
        occupied.add(loc)
        banks[bank][key] = loc

    result = []
    for name, entries in banks.items():
        count = len(entries) // 4
        allowed = (0, 1, 2, 4, 8) if name == "imem" else (0, 1, 2, 4)
        if count not in allowed or set(entries) != {(c, b) for c in range(count) for b in range(4)}:
            raise ValueError(f"{name.upper()}: неполная или неверная карта кластеров .posp")
        result.append([[entries[c, b] for b in range(4)] for c in range(count)])
    return result


def pack(binary, locations, imem_kb=None):
    """Разделить образ по LMA линкера, затем учесть физический объём каждой памяти."""
    actual_kb = len(locations[0]) * (CLUSTER_BYTES // 1024)
    if imem_kb is not None and actual_kb != imem_kb:
        raise ValueError(f"IMEM: в .posp {actual_kb} КиБ BSRAM, ожидалось {imem_kb} КиБ")
    # Для IMEM 8/16/32 КиБ линкер оставляет окно кода в 32 КиБ.
    # В профиле 64 КиБ диапазон 0x8000..0xffff также принадлежит IMEM.
    data_at = 0x10000 if actual_kb == 64 else 0x8000
    memories = []
    for name, slots, data in zip(("IMEM", "DMEM"), locations, (binary[:data_at], binary[data_at:])):
        capacity = len(slots) * CLUSTER_BYTES
        used = (len(data.rstrip(b"\0")) + 3) & ~3
        if capacity and used > capacity:
            raise ValueError(f"{name}: образ занимает {used} байт, доступно {capacity} байт BSRAM")
        # Заполняем даже полностью пустые кластеры, чтобы в них не осталась
        # прошивка из исходного .fs при повторной сборке с коротким .bin.
        memories.append((data[:capacity].ljust(capacity, b"\0"), used))
    return memories


def write_sector(lines, base, right, width, data):
    """2048 байт одного SP. Пары хранятся в четырёх проходах по 256 строк."""
    left = right - width + 1
    for i in range(256):
        # Порядок смещений строк Gowin: 0, 128, 64, 192, 1, 129, 65, 193, ...
        row = base - ((i & 1) * 128 + (i & 2) * 32 + (i >> 2))
        bits = ["0"] * width
        for p, positions in enumerate(bit_loc_pas):
            offset = 2 * (256 * p + i)
            word = data[offset] | (data[offset+1] << 8)
            for column, digit in zip(positions, f"{word:016b}"):
                bits[width - 1 - column] = digit
        line = lines[row]
        if len(line.rstrip("\n")) <= right:
            raise ValueError(f"слишком короткая строка {row+1} в .fs")
        lines[row] = line[:left] + "".join(bits) + line[right+1:]


def merge(binary, posp, fs, output, imem_kb=None):
    locations = placements(posp.read_text(encoding="utf-8-sig"))
    memories = pack(binary.read_bytes(), locations, imem_kb)
    with fs.open("r", encoding="utf-8") as file:
        lines = file.readlines()
    device = next((s.split(":", 1)[1].strip() for s in lines if s.startswith("//Device:")), "GW1NR-9")
    layout = LAYOUTS["GW2A" if device.startswith("GW2A") else "GW1N"]
    header = 0
    while header < len(lines) and lines[header].startswith("//"):
        header += 1
    # У GW1N таблица рассчитана с 21 строкой заголовка, у GW2A без него.
    for slots, (data, _) in zip(locations, memories):
        for c, cluster in enumerate(slots):
            start = c * CLUSTER_BYTES
            for lane, (row, index) in enumerate(cluster):
                if row not in layout["zones"] or index >= len(layout["zones"][row][1]):
                    raise ValueError(f"блока BSRAM R{row}[{index}] нет в раскладке кристалла {device}")
                base, edges = layout["zones"][row]
                base += header - layout["header"]
                if base >= len(lines) or base - 255 < header:
                    raise ValueError(f"нет строк для ряда R{row} в .fs")
                write_sector(lines, base, edges[index], layout["width"],
                             data[start+lane:start+CLUSTER_BYTES:4])

    with output.open("w", encoding="utf-8") as file:
        file.writelines(lines)
    print(f"Статистика используемой памяти ({device}):")
    print("--------------------------------")
    for name, (data, used) in zip(("IMEM", "DMEM"), memories):
        if data:
            print(f"BSRAM {name}: {used:5d}/{len(data):5d} байт({used*100/len(data):.2f} %)")
        else:
            print(f"SYNTH {name}: {used:11d} байт")


def main():
    sys.stdout.reconfigure(encoding="utf-8")
    sys.stderr.reconfigure(encoding="utf-8")
    parser = argparse.ArgumentParser(description="Загрузка IMEM и DMEM askoRV32 в конфигурацию Gowin")
    for arg in ("binary", "posp", "fs", "output"):
        parser.add_argument(arg, type=Path)
    parser.add_argument("--imem-kb", type=int, choices=(8, 16, 32, 64),
                        help="проверить объём IMEM в .posp по конфигурации проекта")
    args = parser.parse_args()
    try:
        merge(args.binary, args.posp, args.fs, args.output, args.imem_kb)
    except (OSError, ValueError) as err:
        parser.exit(1, f"Ошибка MergeTool: {err}\n")


if __name__ == "__main__":
    main()
