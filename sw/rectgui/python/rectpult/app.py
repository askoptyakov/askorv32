from __future__ import annotations

from decimal import Decimal, InvalidOperation, ROUND_HALF_UP
from pathlib import Path
from queue import Empty, Queue
from time import monotonic, strftime
import tkinter as tk
from tkinter import ttk

from .protocol import RectLink, list_ports
from .scope import ScopePanel
from .settings import load_settings, save_settings, settings_path


# #1 Режимы и поля протокола
MODES = {
    1: "Имитатор сети · ручной угол",
    2: "Сеть · ручной угол",
    3: "Сеть · ПИ-регулятор",
}
LOCAL_MODES = {
    0: "импульсы сняты",
    1: "DI1 · имитатор",
    2: "DI2 · ручной угол",
    3: "DI3 · ПИ-регулятор",
    4: "несколько DI",
}
FAULTS = (
    "Нет подтверждённой синхронизации",
    "Нет синхронизации (прежние прошивки)",
    "Авария сети или потеря синхронизации",
    "АЦП напряжения · ошибка кадра",
    "АЦП тока · ошибка кадра",
    "Компаратор напряжения",
    "Компаратор тока · мгновенная защита",
    "Включено несколько входов DI",
)
SETPOINTS = (
    ("us", "Напряжение", "В", 1000, 2),
    ("il", "Ограничение тока", "А", 1000, 3),
    ("a", "Ручной угол α", "°", 10, 1),
)
GAINS = (
    ("kpu", "KP напряжения", "", 4096, 4),
    ("kiu", "KI напряжения", "", 4096, 4),
    ("kpi", "KP тока", "", 4096, 4),
    ("kii", "KI тока", "", 4096, 4),
)


# #2 Числовые поля с защитой ручного ввода от обновления телеметрии
class Parameter:
    def __init__(
        self, parent: ttk.LabelFrame, row: int, title: str, unit: str, digits: int
    ) -> None:
        self.title = title
        self.digits = digits
        self.value = tk.StringVar(parent)
        self.dirty = False
        self.updating = False
        self.value.trace_add("write", self.mark_edited)
        ttk.Label(parent, text=title).grid(row=row, column=0, sticky="w", pady=2)
        self.entry = ttk.Entry(parent, textvariable=self.value, width=11, justify="right")
        self.entry.grid(row=row, column=1, sticky="ew", padx=(8, 0), pady=2)
        ttk.Label(parent, text=unit, width=3).grid(row=row, column=2, padx=(4, 0))

    def mark_edited(self, *_args: str) -> None:
        if not self.updating:
            self.dirty = True

    def show(self, value: float | None) -> None:
        # Раскрытый список ttk может передать фокус внутреннему окну Tcl.
        if value is not None and (self.dirty or str(self.entry.tk.call("focus")) == str(self.entry)):
            return
        self.updating = True
        self.value.set("" if value is None else f"{value:.{self.digits}f}")
        self.updating = False

    def read(self, maximum: Decimal | int, factor: int) -> int:
        try:
            value = Decimal(self.value.get().strip().replace(",", "."))
        except InvalidOperation:
            value = Decimal("NaN")
        if not value.is_finite() or not 0 <= value <= maximum:
            self.entry.focus_set()
            self.entry.selection_range(0, tk.END)
            raise ValueError(f"{self.title} · введите число от 0 до {maximum}.")
        return int((value * factor).to_integral_value(rounding=ROUND_HALF_UP))


# #3 Главное окно
class RectPult:
    # #1 Состояние и компоновка окна
    def __init__(self, root: tk.Tk, config_path: Path | None = None) -> None:
        self.root = root
        self.config_path = config_path if config_path is not None else settings_path()
        self.settings = load_settings(self.config_path)
        self.events = Queue()
        self.link = RectLink(self.events)
        self.status: dict[str, int] = {}
        self.info: dict[str, str] = {}
        self.last_status: float | None = None
        self.last_info_request = 0.0
        self.opened_at = 0.0
        self.session_active = False
        self.closing = False
        self.exiting = False
        self.stale_reported = False
        self.save_timer: str | None = None
        self.parameters: dict[str, Parameter] = {}

        root.title("Пульт выпрямителя askoRV32")
        root.geometry("1330x850")
        root.minsize(1060, 660)
        root.protocol("WM_DELETE_WINDOW", self.exit)
        self.create_styles()
        self.create_layout()
        self.refresh_ports()
        self.refresh_status()
        self.port_box.focus_set()
        root.after(30, self.process_events)

    def create_styles(self) -> None:
        style = ttk.Style(self.root)
        if "vista" in style.theme_names():
            style.theme_use("vista")
        style.configure("Heading.TLabel", font=("Segoe UI", 13, "bold"))
        style.configure("Value.TLabel", font=("Segoe UI", 16, "bold"))
        style.configure("Muted.TLabel", foreground="#536373")
        style.configure("Status.TLabel", foreground="#135c41")
        style.configure("Warning.TLabel", foreground="#855a0a")
        style.configure("Alarm.TLabel", foreground="#a1222f")

    def create_layout(self) -> None:
        layout = ttk.Frame(self.root, padding=(12, 8))
        layout.pack(fill="both", expand=True)
        top = ttk.Frame(layout, padding=(0, 2, 0, 8))
        top.pack(fill="x")
        ttk.Label(top, text="Пульт выпрямителя", style="Heading.TLabel").pack(
            side="left", padx=(0, 20)
        )
        ttk.Label(top, text="COM-порт").pack(side="left", padx=(0, 5))
        self.port = tk.StringVar(value=self.settings["port"])
        self.port_box = ttk.Combobox(top, textvariable=self.port, width=10)
        self.port_box.pack(side="left")
        self.port_box.bind("<Return>", lambda _event: self.toggle_connection())
        self.refresh_button = ttk.Button(top, text="Обновить", command=self.refresh_ports)
        self.refresh_button.pack(side="left", padx=5)
        self.connect_button = ttk.Button(top, text="Подключить", command=self.toggle_connection)
        self.connect_button.pack(side="left")
        self.connection = ttk.Label(top, padding=(8, 0))
        self.connection.pack(side="left", fill="x", expand=True)

        vertical = ttk.Panedwindow(layout, orient="vertical")
        vertical.pack(fill="both", expand=True)
        horizontal = ttk.Panedwindow(vertical, orient="horizontal")
        vertical.add(horizontal, weight=5)
        sidebar = ttk.Frame(horizontal, width=332)
        horizontal.add(sidebar, weight=0)
        self.create_sidebar(sidebar)

        self.scope = ScopePanel(
            horizontal, self.settings["scope"], self.send_scope, self.scope_changed
        )
        horizontal.add(self.scope, weight=1)

        log_panel = ttk.LabelFrame(vertical, text="Журнал стенда", padding=(6, 3))
        vertical.add(log_panel, weight=0)
        self.log_box = tk.Text(
            log_panel, height=5, state="disabled", wrap="word", borderwidth=0,
            padx=4, pady=3, font=("Consolas", 10), background="#f5f7fa",
            foreground="#233644", highlightthickness=0
        )
        log_scroll = ttk.Scrollbar(log_panel, command=self.log_box.yview)
        log_scroll.pack(side="right", fill="y")
        self.log_box.configure(yscrollcommand=log_scroll.set)
        self.log_box.pack(fill="both", expand=True)

        sidebar_placed = False
        log_placed = False

        def place_sidebar(event: tk.Event) -> None:
            nonlocal sidebar_placed
            if not sidebar_placed and event.width >= 900:
                sidebar_placed = True
                horizontal.sashpos(0, 332)

        def place_log(event: tk.Event) -> None:
            nonlocal log_placed
            if not log_placed and event.height >= 480:
                log_placed = True
                vertical.sashpos(0, event.height - 115)

        horizontal.bind("<Configure>", place_sidebar)
        vertical.bind("<Configure>", place_log)

    def create_sidebar(self, parent: ttk.Frame) -> None:
        canvas = tk.Canvas(parent, width=304, borderwidth=0, highlightthickness=0)
        scrollbar = ttk.Scrollbar(parent, orient="vertical", command=canvas.yview)
        scrollbar.pack(side="right", fill="y")
        canvas.pack(side="left", fill="both", expand=True)
        canvas.configure(yscrollcommand=scrollbar.set)
        canvas.configure(background=ttk.Style(self.root).lookup("TFrame", "background"))
        body = ttk.Frame(canvas, padding=(0, 0, 6, 0))
        content_window = canvas.create_window((0, 0), anchor="nw", window=body)
        body.bind("<Configure>", lambda _e: canvas.configure(scrollregion=canvas.bbox("all")))
        canvas.bind("<Configure>", lambda e: canvas.itemconfigure(content_window, width=e.width))
        def scroll_sidebar(event: tk.Event) -> None:
            if str(event.widget).startswith(str(canvas)):
                canvas.yview_scroll(-int(event.delta / 120), "units")

        self.root.bind("<MouseWheel>", scroll_sidebar, add=True)

        controls = self.section(body, "Управление")
        self.remote = tk.BooleanVar()
        self.remote_button = ttk.Checkbutton(
            controls, text="Управление с ПК", variable=self.remote, command=self.change_remote
        )
        self.remote_button.pack(anchor="w")
        self.mode = ttk.Combobox(controls, width=27, state="disabled")
        self.mode.pack(fill="x", pady=(5, 0))
        self.mode.bind("<<ComboboxSelected>>", self.change_mode)
        self.sim_note = ttk.Label(controls, style="Muted.TLabel", wraplength=275)
        self.sim_note.pack(anchor="w")
        self.pulse_button = ttk.Button(controls, text="Включить импульсы", command=self.toggle_pulses)
        self.pulse_button.pack(fill="x", pady=(5, 3))
        self.pulse_state = ttk.Label(controls, style="Muted.TLabel", wraplength=275)
        self.pulse_state.pack(fill="x")

        measurements = self.section(body, "Измерения")
        self.measured_u = ttk.Label(measurements, text="U —", style="Value.TLabel")
        self.measured_i = ttk.Label(measurements, text="I —", style="Value.TLabel")
        self.measured_u.pack(anchor="w")
        self.measured_i.pack(anchor="w")
        self.measurement = ttk.Label(measurements, wraplength=275, justify="left")
        self.measurement.pack(anchor="w", pady=(3, 0))
        self.regulator = ttk.Label(measurements, wraplength=275, justify="left")
        self.regulator.pack(anchor="w")

        self.set_button = self.parameter_section(body, "Задание", SETPOINTS, self.write_setpoints)
        self.gain_button = self.parameter_section(body, "ПИ-регуляторы", GAINS, self.write_gains)

        errors = self.section(body, "Ошибки")
        self.error_labels: list[ttk.Label] = []
        for fault in FAULTS:
            label = ttk.Label(errors, text=f"○  {fault}", style="Muted.TLabel", wraplength=275)
            label.pack(anchor="w", pady=1)
            self.error_labels.append(label)
        self.reset_button = ttk.Button(
            errors, text="Сбросить защёлкнутые", command=lambda: self.send_control("@X")
        )
        self.reset_button.pack(anchor="w", pady=(5, 0))

    @staticmethod
    def section(parent: ttk.Frame, title: str) -> ttk.LabelFrame:
        section = ttk.LabelFrame(parent, text=title, padding=(8, 5))
        section.pack(fill="x", pady=(0, 6))
        return section

    def parameter_section(self, parent, title, rows, write) -> ttk.Button:
        section = self.section(parent, title)
        section.columnconfigure(0, weight=1)
        for row, (key, name, unit, _factor, digits) in enumerate(rows):
            parameter = Parameter(section, row, name, unit, digits)
            parameter.entry.bind("<Return>", lambda _event: write())
            self.parameters[key] = parameter
        button = ttk.Button(section, text="Записать", command=write)
        button.grid(row=len(rows), column=0, columnspan=3, sticky="e", pady=(3, 0))
        return button

    # #2 Подключение и обработка событий UART в потоке интерфейса
    def refresh_ports(self) -> None:
        try:
            ports = list_ports()
        except OSError as error:
            self.log(f"Список портов недоступен · {error}")
            return
        self.port_box.configure(values=ports)
        if not self.port.get() and len(ports) == 1:
            self.port.set(ports[0])

    def toggle_connection(self) -> None:
        if self.closing:
            return
        if self.session_active:
            self.begin_close()
            return
        port = self.port.get().strip()
        if not port:
            self.port_box.focus_set()
            return
        try:
            self.link.open(port)
        except (OSError, ValueError) as error:
            self.log(f"Порт {port} не открыт · {error}")
            return
        self.log(f"Подключено к {port}")
        self.settings["port"] = port
        self.schedule_save()
        self.opened_at = monotonic()
        self.session_active = True
        self.scope.set_connected(True)
        self.request_info()
        self.refresh_status()

    def request_info(self) -> None:
        self.last_info_request = monotonic()
        self.link.send("@I")

    def begin_close(self) -> None:
        self.closing = True
        self.link.close()
        self.refresh_status()

    def process_events(self) -> None:
        changed = False
        for _ in range(200):
            try:
                kind, payload = self.events.get_nowait()
            except Empty:
                break
            if kind == "closed":
                self.connection_closed(payload)
                if self.exiting:
                    return
                changed = True
            elif kind == "log":
                self.log(payload)
            elif self.closing:
                continue
            elif kind == "status":
                self.status = payload
                self.last_status = monotonic()
                changed = True
            elif kind == "info":
                self.receive_info(payload)
                changed = True
            elif kind == "frame":
                self.scope.set_frame(payload)
        if self.link.is_open and not self.closing:
            now = monotonic()
            if not self.info and now - self.last_info_request >= 2.0:
                self.request_info()
            stale = now - (self.last_status or self.opened_at) >= 2.0
            if stale != self.stale_reported:
                self.stale_reported = stale
                changed = True
                if stale:
                    self.log("Стенд не отвечает на опрос")
        if changed:
            self.refresh_status()
        self.root.after(30, self.process_events)

    def receive_info(self, info: dict[str, str]) -> None:
        if not info.get("fw"):
            return
        first = not self.info
        self.info = info
        self.scope.set_info(info)
        if first:
            parts = [info["fw"]]
            if "sifu" in info:
                parts.append(f"СИФУ {info['sifu']}")
            parts.append({"1": "с входами DI", "0": "без входов DI"}.get(
                info.get("io", ""), "сведения о DI отсутствуют"
            ))
            parts.append(f"α до {self.max_angle()}°")
            if "n" in info and "dt" in info:
                parts.append(f"{info['n']} точек через {info['dt']} мкс")
            if "avg" in info:
                parts.append(f"отсчётов АЦП на точку: {info['avg']}")
            if info.get("freqsrc") == "nsb":
                parts.append("частота внешней сети от NSB")
            self.log("Стенд · " + " · ".join(parts))
            self.scope.sync_device()

    def connection_closed(self, reason: str | None) -> None:
        self.log(f"Связь прервана · {reason}" if reason else "Отключено")
        self.session_active = False
        self.closing = False
        self.status = {}
        self.info = {}
        self.last_status = None
        self.stale_reported = False
        if self.exiting:
            self.finish_exit()
            return
        self.scope.set_connected(False)
        self.scope.set_info({})
        for parameter in self.parameters.values():
            parameter.dirty = False
            parameter.show(None)

    # #3 Управление и запись параметров
    def control_ready(self) -> bool:
        return bool(
            self.link.is_open and not self.closing and self.last_status is not None
            and monotonic() - self.last_status < 2.0
        )

    def mode_options(self) -> tuple[int, ...]:
        supported = self.info.get("modes")
        if supported is not None:
            known = {part.strip() for part in supported.split(",")}
            return tuple(mode for mode in MODES if str(mode) in known)
        legacy = self.info.get("fw") in {"fw_rect", "hw_rect"} and "sifu" not in self.info
        reports_simulator = 1 in (self.status.get("m"), self.status.get("pm"))
        return (1, 2, 3) if legacy or reports_simulator else (2, 3)

    def max_angle(self) -> Decimal:
        try:
            angle = int(self.info.get("amax", "1200"))
        except ValueError:
            angle = 1200
        return Decimal(min(1800, max(0, angle))) / 10

    def send_control(self, command: str) -> None:
        if self.control_ready():
            self.link.send(command)

    def send_scope(self, command: str) -> None:
        if self.info and self.link.is_open and not self.closing:
            self.link.send(command)

    def change_remote(self) -> None:
        self.send_control(f"@R {int(self.remote.get())}")

    def change_mode(self, _event: tk.Event) -> None:
        if not self.status.get("r"):
            return
        for mode in self.mode_options():
            if self.mode.get() == MODES[mode]:
                self.send_control(f"@M {mode}")
                return

    def toggle_pulses(self) -> None:
        if self.closing or not self.link.is_open or not self.status.get("r"):
            return
        if self.status.get("on") or not self.control_ready():
            self.link.send("@E 0")
        elif self.status.get("pm") in self.mode_options():
            self.send_control("@E 1")

    def read_parameters(self, rows, limits) -> list[int] | None:
        if not self.control_ready():
            return None
        try:
            return [
                self.parameters[key].read(maximum, factor)
                for (key, _title, _unit, factor, _digits), maximum in zip(rows, limits)
            ]
        except ValueError as error:
            self.log(str(error))
            return None

    def write_setpoints(self) -> None:
        values = self.read_parameters(SETPOINTS, (2000, 1000, self.max_angle()))
        if values is not None:
            self.write_parameters(SETPOINTS, [f"@{key} {value}" for key, value in zip("ULA", values)])

    def write_gains(self) -> None:
        values = self.read_parameters(GAINS, (Decimal("15.99"),) * len(GAINS))
        if values is not None:
            kpu, kiu, kpi, kii = values
            self.write_parameters(GAINS, [f"@KU {kpu} {kiu}", f"@KI {kpi} {kii}"])

    def write_parameters(self, rows, commands: list[str]) -> None:
        for command in commands:
            self.link.send(command)
        for key, *_ in rows:
            self.parameters[key].dirty = False

    # #4 Индикация связи, измерений и защит
    @staticmethod
    def set_enabled(widget: ttk.Widget, enabled: bool) -> None:
        widget.state(["!disabled"] if enabled else ["disabled"])

    def refresh_status(self) -> None:
        opened = self.session_active
        self.set_enabled(self.port_box, not opened)
        self.set_enabled(self.refresh_button, not opened)
        self.set_enabled(self.connect_button, not self.closing)
        self.connect_button.configure(text="Отключить" if opened else "Подключить")
        ready = self.control_ready()
        remote = ready and bool(self.status.get("r"))
        mode = self.status.get("pm") if remote else self.status.get("m")
        options = self.mode_options()

        message, style = "Нет связи", "Muted.TLabel"
        if self.closing:
            message = "Возврат к местному управлению…"
        elif opened and not ready:
            message = "Ожидание ответа стенда…"
            if self.stale_reported:
                message, style = "Стенд не отвечает", "Alarm.TLabel"
        elif remote:
            message, style = "Связь есть · управление с ПК", "Status.TLabel"
        elif ready:
            local = LOCAL_MODES.get(mode, "неизвестный режим")
            message, style = f"Связь есть · местное управление · {local}", "Warning.TLabel"
        self.connection.configure(text=message, style=style)

        self.remote.set(remote)
        self.set_enabled(self.remote_button, ready)
        self.mode.configure(values=tuple(MODES[index] for index in options))
        self.mode.configure(state="readonly" if remote and options else "disabled")
        self.mode.set(MODES.get(mode, "") if ready else "")
        sim_note = ""
        if 1 in options:
            sim_note = "Имитатор включают при обесточенной силовой части."
        elif self.info:
            sim_note = "Стенд не сообщает о поддержке режима имитатора."
        self.sim_note.configure(text=sim_note)
        requested = bool(self.status.get("on") if remote else self.status.get("en"))
        stop_only = (
            not ready and not self.closing and self.link.is_open and bool(self.status.get("r"))
        )
        self.pulse_button.configure(
            text="Выключить импульсы" if stop_only or (ready and requested) else "Включить импульсы"
        )
        self.set_enabled(self.pulse_button, stop_only or (remote and (requested or mode in options)))
        self.pulse_state.configure(text=self.pulse_text() if ready else "Состояние импульсов неизвестно")

        for key, _title, _unit, factor, _digits in (*SETPOINTS, *GAINS):
            parameter = self.parameters[key]
            self.set_enabled(parameter.entry, ready)
            if ready and key in self.status:
                parameter.show(self.status[key] / factor)
        for button in (self.set_button, self.gain_button, self.reset_button):
            self.set_enabled(button, ready)
        self.refresh_measurements()
        self.refresh_faults(ready)

    def pulse_text(self) -> str:
        if self.status.get("run"):
            return "Импульсы идут"
        if self.status.get("en") or (self.status.get("r") and self.status.get("on")):
            return "Импульсы запрошены · выходы заблокированы"
        return "Импульсы сняты"

    def refresh_measurements(self) -> None:
        status = self.status if self.control_ready() else {}
        u, i = status.get("u"), status.get("i")
        measurements = ["U —", "I —"]
        if u is not None and i is not None:
            if self.scope.codes:
                u_code, i_code = self.scope.measurement_codes(u / 1000, i / 1000)
                measurements = [f"U  {u_code:.1f} код", f"I  {i_code:.1f} код"]
            else:
                measurements = [f"U  {u / 1000:.2f} В", f"I  {i / 1000:.3f} А"]
        self.measured_u.configure(text=measurements[0])
        self.measured_i.configure(text=measurements[1])

        angle = status.get("ae")
        angle_text = f"{angle / 10:.1f}°" if angle is not None else "—"
        frequency = status.get("f", 0)
        frequency_text = f"{frequency / 100:.2f} Гц" if frequency > 0 else "—"
        simulator_active = status.get("m") == 1
        if self.info.get("freqsrc") == "nsb":
            frequency_name = "Частота внешней сети"
        elif simulator_active:
            frequency_name = "Частота синхронизации"
        else:
            frequency_name = "Частота сети"
        errors = status.get("err")
        sync_name = "Синхронизация от имитатора" if simulator_active else "Синхронизация от сети"
        sync_text = "—" if errors is None else "нет" if errors & 1 else "есть"
        lines = [
            f"Действующий угол  {angle_text}",
            f"{frequency_name}  {frequency_text}",
            f"{sync_name}  {sync_text}",
        ]
        if "st" in status:
            lines.append(f"Шагов регулятора  {status['st']}/с")
        self.measurement.configure(text="\n".join(lines))
        if status.get("m") != 3:
            self.regulator.configure(text="")
            return
        if not status.get("run"):
            regulator = "Регулятор остановлен"
        elif status.get("cc"):
            regulator = "Ограничение тока"
        else:
            regulator = "Стабилизация напряжения"
        if "ou" in status and "oi" in status:
            regulator += f"\nPI_U  {status['ou']}   PI_I  {status['oi']}"
        self.regulator.configure(text=regulator, style="Warning.TLabel" if status.get("cc") else "TLabel")

    def refresh_faults(self, ready: bool) -> None:
        errors = self.status.get("err") if ready else None
        for bit, (label, fault) in enumerate(zip(self.error_labels, FAULTS)):
            active = errors is not None and bool(errors & (1 << bit))
            mark = "●" if active else "○"
            style = "Muted.TLabel" if errors is None else "Alarm.TLabel" if active else "Status.TLabel"
            label.configure(text=f"{mark}  {fault}", style=style)

    # #5 Журнал, настройки и закрытие окна
    def log(self, message: str) -> None:
        self.log_box.configure(state="normal")
        self.log_box.insert(tk.END, f"{strftime('%H:%M:%S')}  {message}\n")
        lines = int(self.log_box.index("end-1c").split(".")[0])
        if lines > 501:
            self.log_box.delete("1.0", f"{lines - 500}.0")
        self.log_box.configure(state="disabled")
        self.log_box.see(tk.END)

    def scope_changed(self) -> None:
        self.schedule_save()
        self.refresh_measurements()

    def schedule_save(self) -> None:
        if self.save_timer is not None:
            self.root.after_cancel(self.save_timer)
        self.save_timer = self.root.after(250, self.persist)

    def persist(self) -> None:
        self.save_timer = None
        try:
            save_settings(self.config_path, self.settings)
        except OSError as error:
            self.log(f"Не удалось сохранить настройки · {error}")

    def exit(self) -> None:
        self.exiting = True
        if self.closing:
            return
        if self.session_active:
            self.begin_close()
        else:
            self.finish_exit()

    def finish_exit(self) -> None:
        if self.save_timer is not None:
            self.root.after_cancel(self.save_timer)
        self.persist()
        self.root.destroy()


# #4 Точка входа
def main() -> None:
    root = tk.Tk()
    RectPult(root)
    root.mainloop()
