"""Load a ``.github/scripts`` program as a module for its tests."""

from __future__ import annotations

import importlib.util
import sys
from pathlib import Path
from types import ModuleType


def load_script(name: str, path: Path) -> ModuleType:
    """Import ``path`` as module ``name`` without adding its directory to ``sys.path``.

    The module is registered in ``sys.modules`` before it executes, so dataclasses and
    postponed annotations resolve ``cls.__module__`` as they would on a normal import.
    """
    spec = importlib.util.spec_from_file_location(name, path)
    if spec is None or spec.loader is None:
        raise ImportError(f"cannot load {path}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module
