#!/usr/bin/env python3
"""Derive a line-only coverage config from a pyproject.toml.

Usage: line-coverage-config.py <pyproject.toml> <out.toml>

Writes <out.toml> holding the `tool.coverage` table of <pyproject.toml>, copied whole, with
`run.branch` set to false and nothing else changed. coverage.py reads the output exactly as
it reads those tables in pyproject.toml. The parent directory of <out.toml> is created.

Exit 0 with the file written, or exit 1 with one line on stderr giving the reason and no
file written. It refuses when coverage.py would take its settings from somewhere other than
pyproject.toml (a .coveragerc, .coveragerc.toml, or a `coverage:` section in setup.cfg or
tox.ini, looked up beside pyproject.toml), when a value has a type it cannot write, and when
the written text does not parse back to the table it was derived from.

Requires Python 3.11 or later (tomllib).
"""

import configparser
import json
import sys
import tomllib
from pathlib import Path

USAGE = "usage: line-coverage-config.py <pyproject.toml> <out.toml>"


class Refusal(Exception):
    """The reason a config is not derived, as the single stderr line."""


def check_sources(directory: Path) -> None:
    """Refuse when coverage.py would not read pyproject.toml for a plain run."""
    for name in (".coveragerc", ".coveragerc.toml"):
        if (directory / name).exists():
            raise Refusal(f"{name} exists")
    for name in ("setup.cfg", "tox.ini"):
        path = directory / name
        if not path.is_file():
            continue
        parser = configparser.RawConfigParser()
        try:
            parser.read(path, encoding="utf-8")
        except (OSError, UnicodeDecodeError, configparser.Error) as exc:
            raise Refusal(f"cannot read {name}: {' '.join(str(exc).split())}") from exc
        for section in parser.sections():
            if section.startswith("coverage:"):
                raise Refusal(f"{name} has a [{section}] section")


def load_coverage_table(pyproject: Path) -> dict:
    """The `tool.coverage` table of pyproject, empty when absent."""
    try:
        with pyproject.open("rb") as handle:
            data = tomllib.load(handle)
    except (OSError, tomllib.TOMLDecodeError) as exc:
        raise Refusal(f"cannot read {pyproject.name}: {exc}") from exc
    tool = data.get("tool", {})
    if not isinstance(tool, dict):
        raise Refusal("tool is not a table")
    table = tool.get("coverage", {})
    if not isinstance(table, dict):
        raise Refusal("tool.coverage is not a table")
    return table


def string(value: str) -> str:
    """A TOML basic string: JSON string syntax, with DEL escaped."""
    return json.dumps(value, ensure_ascii=False).replace("\x7f", "\\u007f")


def value_text(value: object, dotted: str) -> str:
    """The TOML text of a non-table value, or a Refusal naming its dotted key."""
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, (int, float)):
        return repr(value)
    if isinstance(value, str):
        return string(value)
    if isinstance(value, list):
        return "[" + ", ".join(value_text(item, dotted) for item in value) + "]"
    if isinstance(value, dict):
        pairs = (f"{string(k)} = {value_text(v, dotted + '.' + k)}" for k, v in value.items())
        return "{" + ", ".join(pairs) + "}"
    raise Refusal(f"{dotted}: unsupported value type {type(value).__name__}")


def table_lines(path: list[str], table: dict) -> list[str]:
    """The table under its header, scalar and array keys first, then nested tables."""
    header = ".".join(string(segment) for segment in ["tool", "coverage", *path])
    lines = [f"[{header}]"]
    for key, value in table.items():
        if not isinstance(value, dict):
            dotted = ".".join(path + [key])
            lines.append(f"{string(key)} = {value_text(value, dotted)}")
    for key, value in table.items():
        if isinstance(value, dict):
            lines.append("")
            lines.extend(table_lines(path + [key], value))
    return lines


def canonical(value: object) -> str:
    """A type-strict canonical form: true, 1 and 1.0 stay distinct."""
    return json.dumps(value, sort_keys=True, ensure_ascii=False)


def derive(pyproject: Path) -> str:
    """The line-only config text for pyproject, verified by round-trip."""
    check_sources(pyproject.parent)
    table = load_coverage_table(pyproject)
    run = table.get("run", {})
    if not isinstance(run, dict):
        raise Refusal("run: unsupported value type " + type(run).__name__)
    table["run"] = {**run, "branch": False}
    text = "\n".join(table_lines([], table)) + "\n"
    try:
        parsed = tomllib.loads(text)
    except tomllib.TOMLDecodeError as exc:
        raise Refusal("derived config does not round-trip") from exc
    if canonical(parsed) != canonical({"tool": {"coverage": table}}):
        raise Refusal("derived config does not round-trip")
    return text


def main(argv: list[str]) -> int:
    if len(argv) != 3:
        print(USAGE, file=sys.stderr)
        return 1
    out = Path(argv[2])
    try:
        text = derive(Path(argv[1]))
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_text(text, encoding="utf-8")
    except Refusal as exc:
        print(exc, file=sys.stderr)
        return 1
    except OSError as exc:
        print(f"cannot write {out.name}: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
