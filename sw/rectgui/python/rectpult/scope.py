from __future__ import annotations

import math
import tkinter as tk
from dataclasses import dataclass
from tkinter import ttk
from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from collections.abc import Callable

    from .protocol import Frame


# #1 Единицы, диапазоны и координаты осциллографа
VOLT_DIVISIONS = (0.01, 0.02, 0.05, 0.1, 0.2, 0.5, 1, 2, 5, 10, 20, 50, 100)
AMP_DIVISIONS = (0.01, 0.02, 0.05, 0.1, 0.2, 0.5, 1, 2, 5, 10, 20)
CODE_DIVISIONS = (1, 2, 5, 10, 20, 50, 100, 200, 500)
TIME_DIVISIONS = (1e3, 2e3, 5e3, 1e4, 2e4, 5e4, 1e5, 2e5, 5e5, 1e6, 2e6, 5e6)
X_DIVISIONS, Y_DIVISIONS = 10, 8
CHANNEL_COLORS = ("#facc55", "#55c8fa")
BACKGROUND = "#131a24"
GRID = "#2d3b4e"
AXIS = "#4b5e76"
LABEL = "#bac8d9"
TRIGGER = "#ffaa70"


def _number(value: object, default: float = 0.0) -> float:
    try:
        result = float(str(value).strip().replace(",", "."))
    except (ValueError, OverflowError):
        return default
    return result if math.isfinite(result) and abs(result) <= 1e12 else default


def _integer(value: object, default: int = 0) -> int:
    return int(_number(value, default))


def _clamp(value, lower, upper):
    return min(upper, max(lower, value))


def _display(value: float) -> str:
    return f"{value:.12g}"


def _axis_label(value: float, division: float) -> str:
    if abs(value) >= 1e6 or division < 1e-5:
        return f"{value:.3g}"
    decimals = max(0, -math.floor(math.log10(division)))
    if abs(value) < 0.5 * 10 ** -decimals:
        value = 0.0
    return f"{value:.{decimals}f}"


def _division_label(value: float, unit: str) -> str:
    if value < 1 and unit != "код":
        return f"{value * 1000:g} м{unit}/дел."
    return f"{value:g} {unit}/дел."


def _time_label(ns: float) -> str:
    if abs(ns) >= 1e6:
        return f"{ns / 1e6:g} мс"
    return f"{ns / 1e3:g} мкс"


@dataclass(frozen=True)
class Calibration:
    scale: float = 1.0
    offset: float = 0.0

    def to_value(self, code: float) -> float:
        return (code - self.offset) * self.scale

    def to_code(self, value: float) -> float:
        return value / self.scale + self.offset


@dataclass(frozen=True)
class _Plot:
    left: float
    top: float
    right: float
    bottom: float
    first_ns: float
    span_ns: float
    step_ns: float
    ranges: tuple[tuple[float, float], tuple[float, float]]

    def contains(self, x: float, y: float, margin: float = 0) -> bool:
        return (
            self.left - margin <= x <= self.right + margin
            and self.top - margin <= y <= self.bottom + margin
        )

    def x(self, index: float) -> float:
        ratio = (index * self.step_ns - self.first_ns) / self.span_ns
        return self.left + ratio * (self.right - self.left)

    def index(self, x: float) -> float:
        ratio = (x - self.left) / (self.right - self.left)
        return (self.first_ns + ratio * self.span_ns) / self.step_ns

    def y(self, value: float, channel: int) -> float:
        low, high = self.ranges[channel]
        return self.bottom - (value - low) / (high - low) * (self.bottom - self.top)

    def value(self, y: float, channel: int) -> float:
        low, high = self.ranges[channel]
        return low + (self.bottom - y) / (self.bottom - self.top) * (high - low)


def _auto_range(low: float, high: float, min_division: float) -> tuple[float, float]:
    span = max(high - low, min_division * Y_DIVISIONS)
    center = (low + high) / 2
    low, high = center - span / 2, center + span / 2
    ideal = span * 1.12 / Y_DIVISIONS
    magnitude = 10 ** math.floor(math.log10(ideal))
    for multiplier in (1, 2, 5, 10):
        division = multiplier * magnitude
        start = math.floor(low / division) * division
        if start + division * Y_DIVISIONS >= high:
            return start, start + division * Y_DIVISIONS
    return center - division * Y_DIVISIONS / 2, center + division * Y_DIVISIONS / 2


# #2 Панель осциллографа
class ScopePanel(ttk.Frame):
    # #1 Элементы управления
    def __init__(
        self,
        parent,
        preferences: dict,
        on_command: Callable[[str], None],
        on_change: Callable[[], None],
    ):
        super().__init__(parent)
        self._preferences = preferences
        self._send = on_command
        self._save = on_change
        self._frame: Frame | None = None
        self._samples: tuple[tuple[float, ...], tuple[float, ...]] = ((), ())
        self._stats: tuple[tuple[float, float, float], ...] = ()
        self._calibration = (Calibration(), Calibration())
        self._ranges = ((0.0, 1.0), (0.0, 1.0))
        self._plot: _Plot | None = None
        self._connected = False
        self._supports_continuous = True
        self._device_points = 400
        self._selected: int | None = None
        self._drag: str | None = None
        self._drag_start_ns: float | None = None
        self._codes = bool(preferences.get("codes", False))
        self._level = _number(preferences.get("trigger_level"))
        self._position = _clamp(_integer(preferences.get("trigger_position"), 25), 0, 99)
        self._shift = _clamp(_integer(preferences.get("time_shift")), -999, 999)
        self._enabled = tk.BooleanVar(self, bool(preferences.get("enabled", True)))
        self._freeze = tk.BooleanVar(self, False)
        self._zero = tk.BooleanVar(self, bool(preferences.get("zero", True)))
        self._level_text = tk.StringVar(self, _display(self._level))
        self._position_text = tk.StringVar(self, str(self._position))
        self._shift_text = tk.StringVar(self, str(self._shift))
        self._center_text = (tk.StringVar(self), tk.StringVar(self))
        self._manual_center = [0.0, 0.0]
        self._vertical_divisions = [0, 0]
        self._build_controls()
        self._load_scales()
        self._update_ranges()
        self._trigger_widgets()
        self._time_widgets()

        self._canvas = tk.Canvas(self, background=BACKGROUND, highlightthickness=0, height=275, width=500)
        self._canvas.pack(fill="both", expand=True, pady=(5, 4))
        self._summary = ttk.Label(self, anchor="w", justify="left")
        self._summary.pack(fill="x")
        self._canvas.bind("<Configure>", lambda event: self._draw())
        self._canvas.bind("<ButtonPress-1>", self._pointer_down)
        self._canvas.bind("<B1-Motion>", self._pointer_drag)
        self._canvas.bind("<ButtonRelease-1>", self._pointer_up)
        self._canvas.bind("<Motion>", self._pointer_motion)
        self._canvas.bind("<Button-3>", self._clear_point)
        self._summary.bind(
            "<Configure>",
            lambda event: self._summary.configure(wraplength=max(100, event.width - 6)),
        )

    def _build_controls(self) -> None:
        top = ttk.Frame(self)
        top.pack(fill="x", pady=(0, 4))
        ttk.Checkbutton(
            top, text="Осциллограмма", variable=self._enabled, command=self._toggle_scope,
        ).pack(side="left", padx=(0, 10))
        self._sample_combo = self._combo(
            top, None, ("Через 50 мкс", "Все отсчёты подряд"),
            _integer(self._preferences.get("sample_mode")), 19, self._sampling_changed,
        )
        self._units_combo = self._combo(
            top, None, ("В, А", "Коды АЦП"), int(self.codes), 10, self._units_changed,
        )
        ttk.Checkbutton(
            top, text="Ноль на шкале", variable=self._zero, command=self._zero_changed,
        ).pack(side="left", padx=(6, 6))
        ttk.Checkbutton(
            top, text="Стоп-кадр", variable=self._freeze, command=self._draw,
        ).pack(side="left")

        trigger = ttk.Frame(self)
        trigger.pack(fill="x", pady=(0, 4))
        self._source = self._combo(
            trigger, "Запуск", ("По U", "По I"),
            _integer(self._preferences.get("trigger_source")), 6, self._trigger_changed,
        )
        self._edge = self._combo(
            trigger, None, ("Передний фронт", "Задний фронт", "Без запуска"),
            _integer(self._preferences.get("trigger_edge")), 15, self._trigger_changed,
        )
        ttk.Label(trigger, text="Уровень").pack(side="left", padx=(4, 4))
        self._level_entry = ttk.Entry(trigger, textvariable=self._level_text, width=9)
        self._level_entry.pack(side="left")
        self._level_unit = ttk.Label(trigger, width=3)
        self._level_unit.pack(side="left", padx=(3, 5))
        self._commit(self._level_entry, self._trigger_changed)
        ttk.Label(trigger, text="Положение, %").pack(side="left", padx=(1, 4))
        position = ttk.Spinbox(
            trigger, from_=0, to=99, width=5, textvariable=self._position_text,
            command=self._trigger_changed,
        )
        position.pack(side="left")
        self._commit(position, self._trigger_changed)

        scales = ttk.Frame(self)
        scales.pack(fill="x")
        self._scale_combos = []
        self._center_entries = []
        for channel, name in enumerate(("U", "I")):
            scale = self._combo(
                scales, name, ("Авто",), 0, 12, lambda ch=channel: self._scale_changed(ch),
            )
            self._scale_combos.append(scale)
            ttk.Label(scales, text="Центр").pack(side="left", padx=(0, 4))
            center = ttk.Entry(scales, width=7, textvariable=self._center_text[channel])
            center.pack(side="left", padx=(0, 9))
            self._center_entries.append(center)
            self._commit(center, lambda ch=channel: self._center_changed(ch))
        self._time_combo = self._combo(
            scales, "Время", ("Весь кадр", *(_time_label(t) + "/дел." for t in TIME_DIVISIONS)),
            _integer(self._preferences.get("time_division")), 12, self._time_changed,
        )
        ttk.Label(scales, text="Сдвиг, дел.").pack(side="left", padx=(0, 4))
        self._shift_spin = ttk.Spinbox(
            scales, from_=-999, to=999, width=5, textvariable=self._shift_text,
            command=self._time_changed,
        )
        self._shift_spin.pack(side="left")
        self._commit(self._shift_spin, self._time_changed)

    @staticmethod
    def _combo(parent, label, values, index, width, changed) -> ttk.Combobox:
        if label:
            ttk.Label(parent, text=label).pack(side="left", padx=(0, 4))
        combo = ttk.Combobox(parent, values=values, width=width, state="readonly")
        combo.current(_clamp(index, 0, len(values) - 1))
        combo.pack(side="left", padx=(0, 6))
        combo.bind("<<ComboboxSelected>>", lambda event: changed())
        return combo

    @staticmethod
    def _commit(widget, action) -> None:
        widget.bind("<Return>", lambda event: action())
        widget.bind("<FocusOut>", lambda event: action())

    # #2 Связь со стендом и пересчёт отсчётов
    @property
    def codes(self) -> bool:
        return self._codes

    def measurement_codes(self, u_volts: float, i_amps: float) -> tuple[float, float]:
        u, i = self._calibration
        return u.to_code(u_volts), i.to_code(i_amps)

    def set_connected(self, connected: bool) -> None:
        self._connected = connected
        if not connected:
            self._frame = None
            self._selected = None
            self._drag = None
            self._drag_start_ns = None
            self._freeze.set(False)
            self._update_samples()
        self._draw()

    def set_info(self, info: dict[str, str]) -> None:
        def calibration(scale_key: str, offset_key: str) -> Calibration:
            scale = _number(info.get(scale_key), 1e6) / 1e6
            return Calibration(scale or 1.0, _number(info.get(offset_key)) / 1000)

        self._calibration = calibration("vs", "vo"), calibration("cs", "co")
        self._device_points = _clamp(_integer(info.get("n"), 400), 1, 16384)
        self._supports_continuous = info.get("fw") != "hw_rect"
        mode = _clamp(_integer(self._preferences.get("sample_mode")), 0, 1)
        self._sample_combo.current(mode if self._supports_continuous else 0)
        self._sample_combo.configure(state="readonly" if self._supports_continuous else "disabled")
        self._update_samples()
        self._draw()

    def set_frame(self, frame: Frame) -> None:
        if self._freeze.get() or self._drag is not None:
            return
        self._frame = frame
        if self._selected is not None and self._selected >= frame.n:
            self._selected = None
        self._update_samples(force=False)
        self._draw()

    def sync_device(self) -> None:
        if not self._connected:
            return
        self._send_trigger()
        if self._supports_continuous:
            self._send(f"@P {self._sample_combo.current()}")
        self._send(f"@O {int(self._enabled.get())}")

    def _send_trigger(self) -> None:
        if not self._connected:
            return
        source = self._source.current()
        raw = self._level if self.codes else self._calibration[source].to_code(self._level)
        code = _clamp(math.floor(raw + 0.5), 0, 4095)
        pre = self._index_for_position(self._device_points)
        self._send(f"@T {source} {self._edge.current()} {code} {pre}")

    def _index_for_position(self, count: int) -> int:
        return min(count - 1, count * self._position // 100)

    def _toggle_scope(self) -> None:
        enabled = self._enabled.get()
        self._preferences["enabled"] = enabled
        if self._connected:
            self._send(f"@O {int(enabled)}")
        self._save()
        self._draw()

    def _sampling_changed(self) -> None:
        mode = self._sample_combo.current()
        self._preferences["sample_mode"] = mode
        if self._connected and self._supports_continuous:
            self._send(f"@P {mode}")
        self._save()
        self._draw()

    # #3 Настройки запуска, шкал и единиц
    def _units(self) -> tuple[str, str]:
        return ("код", "код") if self.codes else ("В", "А")

    def _units_changed(self) -> None:
        use_codes = bool(self._units_combo.current())
        if self._codes == use_codes:
            return
        calibration = self._calibration[self._source.current()]
        if use_codes:
            self._level = _clamp(math.floor(calibration.to_code(self._level) + 0.5), 0, 4095)
        else:
            self._level = calibration.to_value(self._level)
        self._codes = use_codes
        self._preferences.update(codes=use_codes, trigger_level=self._level)
        self._level_text.set(_display(self._level))
        self._load_scales()
        self._trigger_widgets()
        self._update_samples()
        self._save()
        self._draw()

    def _trigger_widgets(self) -> None:
        state = "disabled" if self._edge.current() == 2 else "normal"
        self._level_entry.configure(state=state)
        self._level_unit.configure(text=self._units()[self._source.current()])

    def _trigger_changed(self) -> None:
        level = _number(self._level_text.get(), self._level)
        self._level = _clamp(level, 0, 4095) if self.codes else level
        self._position = _clamp(_integer(self._position_text.get(), self._position), 0, 99)
        self._level_text.set(_display(self._level))
        self._position_text.set(str(self._position))
        new_values = {
            "trigger_source": self._source.current(),
            "trigger_edge": self._edge.current(),
            "trigger_level": self._level,
            "trigger_position": self._position,
        }
        changed = any(self._preferences.get(key) != value for key, value in new_values.items())
        self._preferences.update(new_values)
        self._trigger_widgets()
        if changed:
            self._send_trigger()
            self._save()
        self._draw()

    def _zero_changed(self) -> None:
        self._preferences["zero"] = self._zero.get()
        self._update_ranges()
        self._save()
        self._draw()

    def _division_values(self, channel: int) -> tuple:
        if self.codes:
            return CODE_DIVISIONS
        return VOLT_DIVISIONS if channel == 0 else AMP_DIVISIONS

    def _scale_preferences(self) -> dict:
        key = "scales_adc" if self.codes else "scales_physical"
        if not isinstance(self._preferences.get(key), dict):
            self._preferences[key] = {}
        return self._preferences[key]

    def _load_scales(self) -> None:
        settings = self._scale_preferences()
        for channel, name in enumerate(("u", "i")):
            unit = self._units()[channel]
            values = self._division_values(channel)
            combo = self._scale_combos[channel]
            combo.configure(values=("Авто", *(_division_label(value, unit) for value in values)))
            division = _clamp(_integer(settings.get(f"{name}_division")), 0, len(values))
            combo.current(division)
            self._vertical_divisions[channel] = division
            self._manual_center[channel] = _number(settings.get(f"{name}_center"))

    def _vertical_widgets(self) -> None:
        for channel, entry in enumerate(self._center_entries):
            manual = self._vertical_divisions[channel] > 0
            center = self._manual_center[channel] if manual else sum(self._ranges[channel]) / 2
            if not manual or entry.focus_get() is not entry:
                self._center_text[channel].set(_display(center))
            entry.configure(state="normal" if manual else "disabled")

    def _scale_changed(self, channel: int) -> None:
        new = self._scale_combos[channel].current()
        old = self._vertical_divisions[channel]
        if new > 0 and old == 0:
            samples = self._samples[channel]
            self._manual_center[channel] = (
                sum(samples) / len(samples) if samples else sum(self._ranges[channel]) / 2
            )
        self._vertical_divisions[channel] = new
        self._store_scale(channel)

    def _center_changed(self, channel: int) -> None:
        if not self._vertical_divisions[channel]:
            return
        new = _number(self._center_text[channel].get(), self._manual_center[channel])
        self._center_text[channel].set(_display(new))
        if new != self._manual_center[channel]:
            self._manual_center[channel] = new
            self._store_scale(channel)

    def _store_scale(self, channel: int) -> None:
        name = "u" if channel == 0 else "i"
        settings = self._scale_preferences()
        settings[f"{name}_division"] = self._vertical_divisions[channel]
        settings[f"{name}_center"] = self._manual_center[channel]
        self._update_ranges()
        self._save()
        self._draw()

    def _time_widgets(self) -> None:
        self._shift_spin.configure(state="normal" if self._time_combo.current() else "disabled")

    def _time_changed(self) -> None:
        shift = _clamp(_integer(self._shift_text.get(), self._shift), -999, 999)
        division = self._time_combo.current()
        self._shift = shift
        self._shift_text.set(str(shift))
        self._time_widgets()
        if self._preferences.get("time_division") != division or self._preferences.get("time_shift") != shift:
            self._preferences.update(time_division=division, time_shift=shift)
            self._save()
        self._draw()

    # #4 Отображение кадра
    def _update_samples(self, force: bool = True) -> None:
        frame = self._frame
        if frame is None:
            self._samples = ((), ())
            self._stats = ()
        elif self.codes:
            self._samples = tuple(frame.u), tuple(frame.i)
        else:
            u, i = self._calibration
            self._samples = (
                tuple(map(u.to_value, frame.u)),
                tuple(map(i.to_value, frame.i)),
            )
        if frame is not None:
            self._stats = tuple((min(s), max(s), sum(s) / len(s)) for s in self._samples)
        self._update_ranges(force=force)

    def _update_ranges(self, force: bool = True) -> None:
        ranges = []
        for channel, index in enumerate(self._vertical_divisions):
            if index:
                center = self._manual_center[channel]
                half_span = self._division_values(channel)[index - 1] * Y_DIVISIONS / 2
                ranges.append((center - half_span, center + half_span))
                continue
            if not self._stats:
                ranges.append((0.0, float(Y_DIVISIONS) if self.codes else 1.0))
                continue
            low, high, _ = self._stats[channel]
            if self._zero.get():
                low, high = min(low, 0), max(high, 0)
            previous = self._ranges[channel]
            if not force and previous[0] <= low <= high <= previous[1] and high - low > (previous[1] - previous[0]) / 3:
                ranges.append(previous)
                continue
            resolution = 1 if self.codes else abs(self._calibration[channel].scale)
            ranges.append(_auto_range(low, high, resolution))
        self._ranges = (ranges[0], ranges[1])
        self._vertical_widgets()

    def _draw(self) -> None:
        canvas = self._canvas
        canvas.delete("all")
        width, height = canvas.winfo_width(), canvas.winfo_height()
        if width < 180 or height < 90:
            self._plot = None
            return
        frame = self._frame
        count = frame.n if frame else self._device_points
        if frame is not None:
            step_ns = max(1, frame.dtn or frame.dt * 1000)
        else:
            step_ns = 3000 if self._sample_combo.current() else 50000
        position = self._index_for_position(count)
        origin = frame.pre if frame is not None and frame.trig else position
        time_selection = self._time_combo.current()
        if time_selection:
            division = TIME_DIVISIONS[time_selection - 1]
            span = X_DIVISIONS * division
            first_ns = position * step_ns + self._shift * division - span / 2
        else:
            first_ns, span = 0, max(1, count - 1) * step_ns
        if self._drag_start_ns is not None:
            first_ns = self._drag_start_ns
        plot = _Plot(72, 26, width - 72, height - 31, first_ns, span, step_ns, self._ranges)
        self._plot = plot

        self._draw_grid(plot, origin * step_ns)
        if frame is not None:
            for channel in (1, 0):
                self._draw_trace(plot, channel)
        else:
            self._draw_waiting(plot)
        self._draw_trigger(plot, position)
        self._draw_point(plot, origin)
        self._draw_summary()

    def _draw_waiting(self, plot: _Plot) -> None:
        if not self._connected:
            message = "Подключите стенд для просмотра осциллограммы"
        elif not self._enabled.get():
            message = "Осциллограмма выключена"
        else:
            message = "Ожидание кадра"
        self._canvas.create_text(
            (plot.left + plot.right) / 2, (plot.top + plot.bottom) / 2, text=message, fill=LABEL,
        )

    def _draw_grid(self, plot: _Plot, origin_ns: float) -> None:
        canvas = self._canvas
        units = self._units()
        for k in range(X_DIVISIONS + 1):
            x = plot.left + k / X_DIVISIONS * (plot.right - plot.left)
            if 0 < k < X_DIVISIONS:
                canvas.create_line(x, plot.top, x, plot.bottom, fill=GRID, dash=(2, 4))
            if k % 2 == 0:
                ns = plot.first_ns + k / X_DIVISIONS * plot.span_ns - origin_ns
                text = f"{ns / 1e6:.2f} мс" if plot.span_ns >= 2e6 else f"{ns / 1e3:.1f} мкс"
                canvas.create_text(x, plot.bottom + 13, text=text, fill=LABEL)
        for k in range(Y_DIVISIONS + 1):
            y = plot.bottom - k / Y_DIVISIONS * (plot.bottom - plot.top)
            if 0 < k < Y_DIVISIONS:
                canvas.create_line(plot.left, y, plot.right, y, fill=GRID, dash=(2, 4))
            for channel, (low, high) in enumerate(plot.ranges):
                division = (high - low) / Y_DIVISIONS
                x, anchor = (plot.left - 7, "e") if channel == 0 else (plot.right + 7, "w")
                label = _axis_label(low + k * division, division)
                canvas.create_text(x, y, text=label, anchor=anchor, fill=CHANNEL_COLORS[channel])
        canvas.create_rectangle(plot.left, plot.top, plot.right, plot.bottom, outline=AXIS)
        for channel, label in enumerate(("U", "I")):
            low, high = plot.ranges[channel]
            x, anchor = (5, "w") if channel == 0 else (plot.right + 67, "e")
            per_division = _division_label((high - low) / Y_DIVISIONS, units[channel])
            canvas.create_text(x, 12, text=f"{label}  {per_division}", anchor=anchor, fill=CHANNEL_COLORS[channel])
        canvas.create_text(
            (plot.left + plot.right) / 2, 12,
            text=f"{_time_label(plot.span_ns / X_DIVISIONS)}/дел.", fill=LABEL,
        )

    def _draw_trace(self, plot: _Plot, channel: int) -> None:
        samples = self._samples[channel]
        start = max(0, math.floor(plot.index(plot.left)))
        stop = min(len(samples) - 1, math.ceil(plot.index(plot.right)))
        color = CHANNEL_COLORS[channel]
        if start == stop and 0 <= start < len(samples):
            x, y = plot.x(start), plot.y(samples[start], channel)
            if plot.contains(x, y):
                self._canvas.create_oval(x - 1, y - 1, x + 1, y + 1, fill=color, outline="")
            return

        # Скрываем участки кривой за границами области графика.
        run = []
        for index in range(start, stop):
            x0, x1 = plot.x(index), plot.x(index + 1)
            y0, y1 = plot.y(samples[index], channel), plot.y(samples[index + 1], channel)
            dx, dy = x1 - x0, y1 - y0
            lo, hi = max(0, (plot.left - x0) / dx), min(1, (plot.right - x0) / dx)
            if dy:
                limits = sorted(((plot.top - y0) / dy, (plot.bottom - y0) / dy))
                lo, hi = max(lo, limits[0]), min(hi, limits[1])
            elif not plot.top <= y0 <= plot.bottom:
                lo, hi = 1, 0
            if lo <= hi:
                if not run:
                    run.extend((x0 + lo * dx, y0 + lo * dy))
                run.extend((x0 + hi * dx, y0 + hi * dy))
            if run and (hi < 1 or lo > hi):
                self._canvas.create_line(*run, fill=color, width=1.5)
                run = []
        if run:
            self._canvas.create_line(*run, fill=color, width=1.5)

    def _draw_trigger(self, plot: _Plot, position: int) -> None:
        canvas = self._canvas
        x = plot.x(position)
        if plot.left <= x <= plot.right:
            canvas.create_line(x, plot.top, x, plot.bottom, fill=TRIGGER, dash=(4, 4))
            canvas.create_polygon(x - 5, plot.top - 6, x + 5, plot.top - 6, x, plot.top, fill=TRIGGER)
        edge = self._edge.current()
        if edge == 2:
            return
        channel = self._source.current()
        y = _clamp(plot.y(self._level, channel), plot.top, plot.bottom)
        color = CHANNEL_COLORS[channel]
        canvas.create_line(plot.left, y, plot.right, y, fill=color, dash=(2, 6))
        marker_x, offset = (plot.left, -6) if channel == 0 else (plot.right, 6)
        canvas.create_polygon(marker_x, y, marker_x + offset, y - 5, marker_x + offset, y + 5, fill=color)
        arrow = "↑" if edge == 0 else "↓"
        label = f"{arrow} {self._level:.6g} {self._units()[channel]}"
        label_y = _clamp(y - 10, plot.top + 10, plot.bottom - 10)
        canvas.create_text(plot.right - 7, label_y, text=label, anchor="e", fill=TRIGGER)

    def _draw_point(self, plot: _Plot, origin: int) -> None:
        index = self._selected
        frame = self._frame
        if index is None or frame is None:
            return
        x = plot.x(index)
        if not plot.left <= x <= plot.right:
            return
        canvas = self._canvas
        canvas.create_line(x, plot.top, x, plot.bottom, fill=LABEL, dash=(2, 3))
        units = self._units()
        text = [f"Точка {index}   t = {_time_label((index - origin) * plot.step_ns)}"]
        for channel, (code, prefix) in enumerate(((frame.u[index], "U"), (frame.i[index], "I"))):
            value = self._samples[channel][index]
            y = plot.y(value, channel)
            if plot.top <= y <= plot.bottom:
                canvas.create_oval(x - 3, y - 3, x + 3, y + 3, fill=CHANNEL_COLORS[channel], outline=BACKGROUND)
            suffix = "" if self.codes else f" ({code} код)"
            text.append(f"{prefix} = {value:.6g} {units[channel]}{suffix}")
        anchor = "nw" if x < (plot.left + plot.right) / 2 else "ne"
        dx = 10 if anchor == "nw" else -10
        label = canvas.create_text(
            x + dx, plot.top + 16, text="\n".join(text), justify="left", anchor=anchor, fill=LABEL,
        )
        x0, y0, x1, y1 = canvas.bbox(label)
        box = canvas.create_rectangle(x0 - 4, y0 - 3, x1 + 4, y1 + 3, outline=AXIS, fill="#202c3b")
        canvas.tag_lower(box, label)

    def _draw_summary(self) -> None:
        frame = self._frame
        if frame is None:
            self._summary.configure(text="")
            return
        fields = [f"Кадр {frame.seq}"]
        if self._freeze.get():
            fields.append("стоп-кадр")
        if frame.edge != 2:
            fields.append("запуск есть" if frame.trig else "запуск не сработал")
        if frame.cont:
            fields.append(f"шаг {_time_label(frame.dtn or frame.dt * 1000)}")
            if frame.gap:
                fields.append(f"пропущено {frame.gap}")
        for prefix, (low, high, mean), unit in zip(("U", "I"), self._stats, self._units()):
            fields.append(f"{prefix} ср. {mean:.5g} ({low:.5g}…{high:.5g}) {unit}")
        self._summary.configure(text="  ·  ".join(fields))

    # #5 Перетаскивание маркеров и выбор точки
    def _hit(self, x: int, y: int) -> str | None:
        plot = self._plot
        if plot is None or not plot.contains(x, y, margin=6):
            return None
        channel = self._source.current()
        level_y = _clamp(plot.y(self._level, channel), plot.top, plot.bottom)
        count = self._frame.n if self._frame else self._device_points
        if self._edge.current() != 2 and abs(y - level_y) <= 5:
            return "level"
        if abs(x - plot.x(self._index_for_position(count))) <= 6:
            return "position"
        return None

    def _pointer_motion(self, event) -> None:
        hit = self._drag or self._hit(event.x, event.y)
        cursor = {"level": "sb_v_double_arrow", "position": "sb_h_double_arrow"}.get(hit, "crosshair")
        self._canvas.configure(cursor=cursor)

    def _pointer_down(self, event) -> None:
        plot = self._plot
        if plot is None:
            return
        self._drag = self._hit(event.x, event.y)
        if self._drag == "position":
            self._drag_start_ns = plot.first_ns
        if self._drag is None and self._frame is not None and plot.contains(event.x, event.y):
            index = round(plot.index(event.x))
            if 0 <= index < self._frame.n:
                self._selected = index
                self._draw()

    def _pointer_drag(self, event) -> None:
        plot = self._plot
        if plot is None or self._drag is None:
            return
        if self._drag == "level":
            y = _clamp(event.y, plot.top, plot.bottom)
            value = plot.value(y, self._source.current())
            self._level = _clamp(round(value), 0, 4095) if self.codes else value
            self._level_text.set(_display(self._level))
        else:
            count = self._frame.n if self._frame else self._device_points
            index = plot.index(_clamp(event.x, plot.left, plot.right))
            self._position = _clamp(round(index * 100 / count), 0, 99)
            self._position_text.set(str(self._position))
        self._draw()

    def _pointer_up(self, event) -> None:
        if self._drag is not None:
            self._drag = None
            self._drag_start_ns = None
            self._trigger_changed()
        self._pointer_motion(event)

    def _clear_point(self, event) -> None:
        self._selected = None
        self._draw()
