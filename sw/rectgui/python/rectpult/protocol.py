"""Транспорт UART и разбор протокола пульта выпрямителя."""

import re
from collections import deque
from dataclasses import dataclass
from queue import Queue
from threading import Lock, Thread
from time import monotonic

import serial
from serial.tools import list_ports as serial_ports


# #1 Параметры обмена
_BAUD_RATE = 115200
_ENCODING = "cp1251"
_POLL_INTERVAL = 0.3
_ANSWER_TIMEOUT = 0.6
_READ_TIMEOUT = 0.02
_WRITE_TIMEOUT = 0.25
_MAX_LINE = 4096
_MAX_POINTS = 10000
_HEX_SAMPLES = re.compile(r"[0-9A-Fa-f]+")


def list_ports() -> list[str]:
    """Вернуть имена последовательных портов в естественном порядке."""
    return [port.device for port in sorted(serial_ports.comports())]


# #2 Кадр осциллограммы
@dataclass(frozen=True)
class Frame:
    seq: int
    n: int
    dt: int
    pre: int
    trig: int
    src: int
    edge: int
    lvl: int
    cont: int
    dtn: int
    gap: int
    u: tuple[int, ...]
    i: tuple[int, ...]
    late: int = 0


class _FrameBuilder:
    def __init__(self, header: dict[str, int]) -> None:
        self.header = header
        self.points = header["n"]
        self.channels = {"U": [-1] * self.points, "C": [-1] * self.points}
        self.remaining = 2 * self.points

    def add_row(self, row: str) -> Frame | None:
        channel, offset_text, payload = row.split()
        offset = int(offset_text)
        count, leftover = divmod(len(payload), 3)
        end = offset + count
        if (
            channel not in self.channels
            or offset < 0
            or end > self.points
            or leftover
            or not _HEX_SAMPLES.fullmatch(payload)
        ):
            raise ValueError("Неверная строка отсчётов")

        samples = self.channels[channel]
        if any(value != -1 for value in samples[offset:end]):
            raise ValueError("Повтор отсчётов в кадре")
        samples[offset:end] = [int(payload[index:index + 3], 16) for index in range(0, len(payload), 3)]
        self.remaining -= count
        if self.remaining == 0:
            return Frame(**self.header, u=tuple(self.channels["U"]), i=tuple(self.channels["C"]))
        return None


# #3 Разбор строк и асинхронных кадров
def _fields(payload: str) -> dict[str, str]:
    fields = {}
    for token in payload.split():
        key, separator, value = token.partition("=")
        if key and separator and value:
            fields[key] = value
    return fields


def _integers(payload: str) -> dict[str, int]:
    integers = {}
    for key, value in _fields(payload).items():
        try:
            integers[key] = int(value)
        except ValueError:
            continue
    return integers


class _ProtocolReader:
    def __init__(self, events: Queue) -> None:
        self._events = events
        self._line = bytearray()
        self._line_overflow = False
        self._frame: _FrameBuilder | None = None

    def feed(self, chunk: bytes) -> list[tuple[str, str]]:
        """Передать события интерфейсу и вернуть ответы на команды."""
        answers = []
        for byte in chunk:
            if byte in (10, 13):
                if self._line and not self._line_overflow:
                    line = self._line.decode(_ENCODING, errors="replace")
                    answer = self._handle_line(line)
                    if answer is not None:
                        answers.append(answer)
                self._line.clear()
                self._line_overflow = False
            elif len(self._line) < _MAX_LINE:
                self._line.append(byte)
            elif not self._line_overflow:
                self._line_overflow = True
                self._frame = None
        return answers

    def _handle_line(self, line: str) -> tuple[str, str] | None:
        while line.startswith("> "):
            line = line[2:]
        line = line.strip()
        parts = line.split(maxsplit=1)
        if not parts:
            return None
        kind = parts[0]
        payload = parts[1] if len(parts) == 2 else ""
        if kind == "#S":
            status = _integers(payload)
            if status:
                self._events.put(("status", status))
                return kind, payload
        elif kind == "#I":
            info = _fields(payload)
            if info:
                self._events.put(("info", info))
                return kind, payload
        elif kind == "#E":
            self._events.put(("log", f"Стенд отклонил команду: {payload}"))
            return kind, payload
        elif kind == "#W":
            self._start_frame(_integers(payload))
        elif kind == "#D":
            self._add_samples(payload)
        else:
            self._events.put(("log", line))
        return None

    def _start_frame(self, values: dict[str, int]) -> None:
        self._frame = None
        n = values.get("n", 0)
        dt = values.get("dt", 50)
        pre = values.get("pre", 0)
        dtn = values.get("dtn", dt * 1000)
        src = values.get("src", 0)
        edge = values.get("edge", 0)
        if not (
            0 < n <= _MAX_POINTS
            and 0 <= pre < n
            and dt > 0
            and dtn > 0
            and src in (0, 1)
            and edge in (0, 1, 2)
        ):
            return
        self._frame = _FrameBuilder({
            "seq": values.get("seq", 0),
            "n": n,
            "dt": dt,
            "pre": pre,
            "trig": values.get("trig", 0),
            "src": src,
            "edge": edge,
            "lvl": values.get("lvl", 0),
            "cont": values.get("cont", 0),
            "dtn": dtn,
            "gap": values.get("gap", 0),
            "late": values.get("late", 0),
        })

    def _add_samples(self, payload: str) -> None:
        if self._frame is None:
            return
        try:
            frame = self._frame.add_row(payload)
        except ValueError:
            self._frame = None
            return
        if frame is not None:
            self._frame = None
            self._events.put(("frame", frame))


# #4 Управление последовательным портом
class RectLink:
    def __init__(self, events: Queue) -> None:
        self._events = events
        self._lock = Lock()
        self._port: serial.Serial | None = None
        self._closing = False
        self._commands: deque[str] = deque()

    @property
    def is_open(self) -> bool:
        with self._lock:
            return self._port is not None

    def open(self, name: str) -> None:
        """Открыть порт и запустить рабочий поток. Ошибки пробрасываются вызывающему."""
        with self._lock:
            if self._port is not None:
                raise serial.SerialException("Порт уже открыт")
            port = serial.Serial(
                name,
                baudrate=_BAUD_RATE,
                bytesize=serial.EIGHTBITS,
                parity=serial.PARITY_NONE,
                stopbits=serial.STOPBITS_ONE,
                timeout=_READ_TIMEOUT,
                write_timeout=_WRITE_TIMEOUT,
            )
            self._port = port
            worker = Thread(target=self._run, args=(port,), name=f"rectpult-uart-{name}")
            try:
                worker.start()
            except RuntimeError:
                self._port = None
                port.close()
                raise

    def send(self, command: str) -> None:
        """Поставить одну команду без завершающего CR в очередь передачи."""
        if not command.startswith("@") or "\r" in command or "\n" in command:
            raise ValueError("Ожидается одна команда UART без перевода строки")
        with self._lock:
            if self._port is not None and not self._closing:
                if command == "@E 0":
                    self._commands = deque(
                        queued for queued in self._commands if queued not in {"@E 0", "@E 1"}
                    )
                    self._commands.appendleft(command)
                else:
                    self._commands.append(command)

    def close(self) -> None:
        """Снять осциллограмму и вернуть местное управление перед закрытием порта."""
        with self._lock:
            if self._port is not None and not self._closing:
                self._closing = True
                self._commands.clear()
                self._commands.extend(("@O 0", "@R 0"))

    def _write_next(self, port: serial.Serial, poll_due: bool) -> tuple[str | None, bool]:
        with self._lock:
            if self._commands:
                command = self._commands.popleft()
            elif self._closing:
                return None, True
            elif poll_due:
                command = "@S"
            else:
                return None, False
            data = (command + "\r").encode(_ENCODING)
            if port.write(data) != len(data):
                raise serial.SerialTimeoutException("команда передана не полностью")
            return command, False

    # #5 Цикл UART и подтверждения команд
    def _run(self, port: serial.Serial) -> None:
        reader = _ProtocolReader(self._events)
        pending = None
        stamp = monotonic()
        error = None
        try:
            while True:
                incoming = port.read(min(_MAX_LINE, port.in_waiting) or 1)
                for kind, payload in reader.feed(incoming):
                    if pending is not None and self._matches_answer(pending, kind, payload):
                        pending = None
                now = monotonic()
                if pending is not None and now - stamp >= _ANSWER_TIMEOUT:
                    if pending not in ("@S", "@I"):
                        self._events.put(("log", f"Нет ответа на команду {pending}"))
                    pending = None
                if pending is not None:
                    continue

                command, finished = self._write_next(port, now - stamp >= _POLL_INTERVAL)
                if finished:
                    break
                if command is not None:
                    pending = command
                    stamp = monotonic()
        except (OSError, UnicodeError) as exc:
            error = f"Ошибка UART: {exc}"
        finally:
            try:
                port.close()
            except OSError as exc:
                if error is None:
                    error = f"Ошибка закрытия порта: {exc}"
            with self._lock:
                self._port = None
                self._closing = False
                self._commands.clear()
                self._events.put(("closed", error))

    @staticmethod
    def _matches_answer(command: str, kind: str, payload: str) -> bool:
        if kind == "#E":
            return payload.split() == command.split()
        return kind == ("#I" if command == "@I" else "#S")
