#!/usr/bin/env python3
"""Derive a line-only coverage config from a pyproject.toml.

Usage: line-coverage-config.py <pyproject.toml> <out.toml>

Writes <out.toml> holding the `tool.coverage` table of <pyproject.toml>, copied whole, with
`run.branch` set to false. Each package-name entry of `run.source` and `run.source_pkgs` is
named by its directory relative to the directory of <pyproject.toml>, as the running
interpreter resolves it; the `source_pkgs` rewrites land in `source`. Directory entries of
`source`, top-level modules inside that directory, `source_dirs` and `include` stay as they
are, and everything else is unchanged. coverage.py reads the output exactly as it reads those
tables in pyproject.toml. The parent directory of <out.toml> is created.

It must run under the job venv's interpreter with the current directory set to the directory
of <pyproject.toml>, so that the packages resolve as the tests import them.

Exit 0 with the file written, or exit 1 with one line on stderr giving the reason and no
file written. It refuses when coverage.py would take its settings from somewhere other than
pyproject.toml (a .coveragerc, .coveragerc.toml, or a `coverage:` section in setup.cfg or
tox.ini, looked up beside pyproject.toml), when a value has a type it cannot write, and when
`run.source` or `run.source_pkgs` is not an array, or an entry is not a string, contains `$`,
cannot be resolved (a parent package that raises or exits during resolution gives `cannot
resolve`), is not importable (an entry containing `/` that is not a directory is neither a
directory nor an importable name), resolves to an installed copy in the interpreter's library
paths or outside the directory of <pyproject.toml> or to its root, resolves to a path
containing `$`, has no source file, or is a submodule, and when the written text does not
parse back to the table it was derived from.

Requires Python 3.11 or later (tomllib).
"""

import configparser
import contextlib
import functools
import importlib.machinery
import importlib.util
import json
import os
import sys
import sysconfig
import tomllib
from pathlib import Path
from typing import TextIO

USAGE = "usage: line-coverage-config.py <pyproject.toml> <out.toml>"
EDITABLE = "(install the project editable)"
DOLLAR = "which coverage expands from the environment"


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


@functools.cache
def installed_roots() -> tuple[str, ...]:
    """The real paths of the running interpreter's library directories (keys ending in lib)."""
    paths = sysconfig.get_paths()
    return tuple(os.path.realpath(path) for key, path in paths.items() if key.endswith("lib"))


def under(path: str, root: str) -> bool:
    """Whether path is root or lies below it."""
    return path == root or path.startswith(root + "/")


def checked_location(entry: str, key: str, location: str, workspace: str) -> str:
    """The real path of location, refused when installed or not inside the workspace."""
    real = os.path.realpath(location)
    if any(under(real, root) for root in installed_roots()):
        raise Refusal(
            f"{key}: {entry} resolves to {real}, an installed copy in the job venv {EDITABLE}"
        )
    if not (under(real, workspace) and real != workspace):
        raise Refusal(f"{key}: {entry} resolves to {real}, outside the workspace {EDITABLE}")
    return real


def reinstate(name: str, fd: int, stream: TextIO) -> None:
    """Flush stream and put it back as `sys.<name>`.

    A stream that was closed has nothing left to flush and is replaced by a new line-buffered
    writer on fd, so later output still reaches that descriptor.
    """
    try:
        if not stream.closed:
            stream.flush()
    finally:
        if stream.closed:
            stream = open(  # noqa: SIM115 - the stream outlives this call
                fd, "w", encoding=stream.encoding, errors=stream.errors, buffering=1, closefd=False
            )
        setattr(sys, name, stream)


def find_spec_quietly(name: str) -> importlib.machinery.ModuleSpec | None:
    """`importlib.util.find_spec(name)` with file descriptors 1 and 2 on /dev/null.

    Whatever the imported parents of name write through `sys.stdout`, `sys.stderr` or straight
    to those descriptors is discarded: the stream objects in place on entry are flushed before
    the redirect and again before the descriptors are restored. On every exit, the descriptors
    are restored and `sys.stdout` and `sys.stderr` are the objects in place on entry, or a new
    writer on the same descriptor where a parent closed one. Exceptions, a failing flush among
    them, propagate after the restore.
    """
    streams = (sys.stdout, sys.stderr)
    for stream in streams:
        stream.flush()
    # Callbacks run last-registered first: flush and put back stdout, then stderr, restore the
    # descriptors, close the copies. Each runs even when an earlier one raises.
    with contextlib.ExitStack() as restore:
        for fd in (1, 2):
            copy = os.dup(fd)
            restore.callback(os.close, copy)
            restore.callback(os.dup2, copy, fd)
        devnull = os.open(os.devnull, os.O_WRONLY)
        restore.callback(os.close, devnull)
        restore.callback(reinstate, "stderr", 2, streams[1])
        restore.callback(reinstate, "stdout", 1, streams[0])
        os.dup2(devnull, 1)
        os.dup2(devnull, 2)
        return importlib.util.find_spec(name)


def resolve(entry: str, key: str, workspace: str) -> list[str] | None:
    """The workspace-relative directories that stand for package entry, in import order.

    None for a top-level module inside the workspace, which stays named as it is. Refuses a
    name the running interpreter cannot import (an entry containing / that is not a directory
    under workspace as neither a directory nor an importable name), one without a source file,
    a dotted module, any package or module location that is installed or not inside the
    workspace, and a package directory whose path contains $. A parent package that raises, or
    exits, while it is imported gives a `cannot resolve` refusal.
    """
    try:
        spec = find_spec_quietly(entry)
    except (Exception, SystemExit) as exc:
        message = " ".join(str(exc).split())
        raise Refusal(f"{key}: cannot resolve {entry}: {type(exc).__name__}: {message}") from exc
    if spec is None:
        if "/" in entry and not os.path.isdir(os.path.join(workspace, entry)):
            raise Refusal(f"{key}: {entry} is neither a directory nor an importable name")
        raise Refusal(f"{key}: {entry} is not importable from the job venv {EDITABLE}")
    locations = list(spec.submodule_search_locations or [])
    if locations:
        relpaths = [
            os.path.relpath(checked_location(entry, key, location, workspace), workspace)
            for location in locations
        ]
        for relpath in relpaths:
            if "$" in relpath:
                raise Refusal(f"{key}: {entry} resolves to {relpath}, which contains $, {DOLLAR}")
        return relpaths
    if not spec.has_location:
        raise Refusal(f"{key}: {entry} has no source file")
    if "." in entry:
        raise Refusal(f"{key}: {entry} is a submodule, which testmon runs cannot measure by name")
    checked_location(entry, key, spec.origin, workspace)
    return None


def entry_directories(entry: object, key: str, workspace: str, dirs_ok: bool) -> list[str] | None:
    """The directories that name package entry, or None when the entry stays as it is.

    Refuses an entry that is not a string and one containing $. With dirs_ok, an entry that is
    a directory under workspace stays as it is without being resolved.
    """
    if not isinstance(entry, str):
        raise Refusal(f"{key}: {entry!r} is not a string")
    if "$" in entry:
        raise Refusal(f"{key}: {entry} contains $, {DOLLAR}")
    if dirs_ok and os.path.isdir(os.path.join(workspace, entry)):
        return None
    return resolve(entry, key, workspace)


def source_entries(table: dict, workspace: str) -> None:
    """Name each package entry of table["run"]["source"] and ["source_pkgs"] by its directory.

    In `source`, entries that are directories under workspace, and top-level modules inside
    it, stay as they are; every other entry is replaced, in its position, by the directories
    `resolve` gives. In `source_pkgs`, every entry is resolved; the ones `resolve` rewrites are
    appended to `source` (created when absent) after its own entries, the others stay in
    `source_pkgs`, and the key is dropped when none is left. Refuses a value that is not an
    array of strings and an entry containing $. Turns off bytecode writing first, so importing
    a dotted name's parents writes no `__pycache__`.
    """
    run = table["run"]
    sys.dont_write_bytecode = True
    for name in ("source", "source_pkgs"):
        if name in run and not isinstance(run[name], list):
            raise Refusal(f"run.{name} is not an array")
    source = []
    for entry in run.get("source", []):
        directories = entry_directories(entry, "run.source", workspace, dirs_ok=True)
        source.extend([entry] if directories is None else directories)
    kept = []
    for entry in run.get("source_pkgs", []):
        directories = entry_directories(entry, "run.source_pkgs", workspace, dirs_ok=False)
        if directories is None:
            kept.append(entry)
        else:
            source.extend(directories)
    if "source" in run or source:
        run["source"] = source
    if kept:
        run["source_pkgs"] = kept
    else:
        run.pop("source_pkgs", None)


def derive(pyproject: Path) -> str:
    """The line-only config text for pyproject, verified by round-trip."""
    check_sources(pyproject.parent)
    table = load_coverage_table(pyproject)
    run = table.get("run", {})
    if not isinstance(run, dict):
        raise Refusal("run: unsupported value type " + type(run).__name__)
    table["run"] = dict(run)
    source_entries(table, os.path.realpath(pyproject.parent))
    table["run"]["branch"] = False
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
