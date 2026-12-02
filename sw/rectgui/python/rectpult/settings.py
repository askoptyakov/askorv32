import json
import os
from pathlib import Path
from tempfile import NamedTemporaryFile
from typing import Any


# #1 Путь к пользовательским настройкам
def settings_path() -> Path:
    local_app_data = os.getenv("LOCALAPPDATA")
    if local_app_data:
        return Path(local_app_data) / "askoRV32" / "RectPult" / "settings.json"
    config_directory = Path(os.getenv("XDG_CONFIG_HOME") or Path.home() / ".config")
    return config_directory / "askorv32" / "rectpult" / "settings.json"


# #2 Загрузка и атомарная запись настроек
def load_settings(path: Path) -> dict[str, Any]:
    try:
        saved = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        saved = {}
    if not isinstance(saved, dict):
        saved = {}
    if not isinstance(saved.get("port"), str):
        saved["port"] = ""
    if not isinstance(saved.get("scope"), dict):
        saved["scope"] = {}
    return saved


def save_settings(path: Path, settings: dict[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = None
    try:
        with NamedTemporaryFile(
            mode="w", encoding="utf-8", dir=path.parent, delete=False
        ) as file:
            temporary = Path(file.name)
            json.dump(settings, file, ensure_ascii=False, indent=2)
            file.write("\n")
        temporary.replace(path)
    finally:
        if temporary is not None:
            temporary.unlink(missing_ok=True)
