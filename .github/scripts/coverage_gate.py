"""Coverage gates over a coverage.py JSON report: diff coverage and the floor ratchet.

Reads the ``coverage.json`` the shared test workflow uploads and the repo's own
``[tool.coverage.report] fail_under`` (never a hard-coded floor), then:

* **diff coverage** (pull requests only): of the statements the PR adds or changes in files the
  report measures, the share that ran, counting branch arcs that leave a changed statement when
  the report carries branch data (``(covered statements + covered arcs) / (statements +
  arcs)``, coverage.py's own combined formula). Fails under ``--diff-threshold``. Changed lines
  that are not statements (blank, comment, excluded) and files the report does not measure
  (tests, workflows, docs) are not counted; the summary names the changed ``.py`` files among
  the latter (files with added lines; a literal ``run.omit`` exemption is named as not gated
  instead), so added Python outside the measured packages is visible in the summary.
* **ratchet** (every event, unless ``--no-ratchet``, which skips the floor and its
  ``fail_under`` read for a line-only report): fails when the measured total, rounded to the
  report's ``precision``, is more than ``--ratchet-slack`` above ``fail_under`` (naming the
  floor to commit) or below ``fail_under``.

``--source-root`` contract (the flag repeats, once per measured package directory): the report
must list every module under each root (coverage's ``source=`` does, executed or not, and
``[tool.coverage.report] include_namespace_packages = true`` extends that to directories without
``__init__.py``). Rather than re-implement coverage.py's matching rules, the gate refuses the
flag on every run when pyproject's ``[tool.coverage.*]`` sets ``report.omit``,
``report.include`` or ``report.skip_empty``, or a ``run.omit`` entry that is not a literal path
to one file (the rules are ``_literal_omits``'), and when a root is not a relative directory
under ``--repo-root``. On a diff run, a changed module under a root that the report lacks is
then a path mismatch between report and diff, reported as exit 2. The files a literal
``run.omit`` names are the only exemption, and the summary lists the changed ones as not gated.

Writes a Markdown summary to ``--summary`` (``$GITHUB_STEP_SUMMARY`` in CI) or stdout.
Stdlib only, so it runs on any Python 3.11+ without the project env.
Exit status: 0 pass, 1 a gate failed, 2 the inputs could not be read.
"""

from __future__ import annotations

import argparse
import json
import math
import re
import subprocess
import sys
import tomllib
from dataclasses import dataclass, field
from pathlib import Path, PurePosixPath

_HUNK = re.compile(r"^@@ -\d+(?:,(\d+))? \+(\d+)(?:,(\d+))? @@")


class GateError(Exception):
    """An input the gate cannot read; reported with exit status 2."""


@dataclass(frozen=True)
class Totals:
    combined: float
    lines: float
    branches: float | None


@dataclass(frozen=True)
class DiffResult:
    covered_lines: int
    num_lines: int
    covered_branches: int
    num_branches: int
    missing: dict[str, list[int]] = field(default_factory=dict)
    missing_branches: dict[str, list[str]] = field(default_factory=dict)
    changed_files: int = 0  # files with added lines in the diff
    matched_files: int = 0  # of those, the ones the report lists

    @property
    def percent(self) -> float | None:
        total = self.num_lines + self.num_branches
        if total == 0:
            return None
        return 100.0 * (self.covered_lines + self.covered_branches) / total


@dataclass(frozen=True)
class RatchetResult:
    ok: bool
    message: str
    suggested_floor: float | None = None


_ESCAPES = {"a": 7, "b": 8, "t": 9, "n": 10, "v": 11, "f": 12, "r": 13, '"': 34, "\\": 92}


def _unquote(quoted: str) -> str:
    """Undo git's C-style path quoting (``"..."`` with backslash and octal escapes)."""
    if len(quoted) < 2 or not quoted.endswith('"'):
        raise GateError(f"unterminated quoted path in diff header: {quoted}")
    body, out, i = quoted[1:-1], bytearray(), 0
    while i < len(body):
        ch = body[i]
        if ch != "\\":
            out += ch.encode("utf-8")
            i += 1
            continue
        nxt = body[i + 1 : i + 2]
        if nxt in _ESCAPES:
            out.append(_ESCAPES[nxt])
            i += 2
        elif re.fullmatch(r"[0-7]{3}", body[i + 1 : i + 4]):
            out.append(int(body[i + 1 : i + 4], 8))
            i += 4
        else:
            raise GateError(f"bad escape in quoted diff header path: {quoted}")
    return out.decode("utf-8", errors="surrogateescape")


def _header_path(target: str) -> str | None:
    """The new-side path of a ``+++`` header, ``None`` for ``/dev/null`` (a deleted file).

    The gate asks git for ``b/`` prefixes, so any other shape is refused rather than skipped:
    a skipped header would silently drop that file's lines from the diff.
    """
    if target == "/dev/null":
        return None
    if target.startswith('"'):
        path = _unquote(target)
    else:
        # git ends an unquoted header whose path holds a space with one TAB
        path = target[:-1] if target.endswith("\t") else target
    if not path.startswith("b/"):
        raise GateError(f"unparseable diff header '+++ {target}' (expected a b/ prefix)")
    return path[2:]


def parse_changed_lines(diff_text: str) -> dict[str, set[int]]:
    """Map each post-change path in a ``git diff`` to the line numbers of its ``+`` lines.

    Only the hunk body's ``+`` lines count, never the ``@@`` header's new-side range: a host
    ``diff.interHunkContext`` (or any context) fuses hunks and puts unchanged lines inside the
    range. The body is consumed by its ``@@`` counts, so a removed line reading ``-- a/x`` or an
    added one reading ``++ b/x`` is content, never a file header.

    Raises ``GateError`` on a ``+++`` header that is not ``b/<path>``, a C-quoted
    ``"b/<path>"`` or ``/dev/null``.
    """
    changed: dict[str, set[int]] = {}
    path: str | None = None
    previous = ""
    old_left = new_left = 0  # body lines still owed to the current hunk, per side
    new_line = 0  # new-side line number of the next body line
    # split("\n"), not splitlines(): a path may hold characters splitlines() breaks on
    for line in diff_text.split("\n"):
        if old_left or new_left:
            tag = line[:1]
            if tag == "+":
                if path is not None:
                    changed.setdefault(path, set()).add(new_line)
                new_line += 1
                new_left -= 1
            elif tag == "-":
                old_left -= 1
            elif tag == " ":
                new_line += 1
                old_left -= 1
                new_left -= 1
            # "\ No newline at end of file" belongs to neither side
            continue
        is_header = line.startswith("+++ ") and previous.startswith("--- ")
        previous = line
        if is_header:
            path = _header_path(line[4:])
            continue
        match = _HUNK.match(line)
        if match:
            old_left = int(match.group(1)) if match.group(1) is not None else 1
            new_line = int(match.group(2))
            new_left = int(match.group(3)) if match.group(3) is not None else 1
    return changed


def _read_pyproject(pyproject: Path) -> dict:
    """``pyproject`` parsed as TOML; an unreadable or malformed file raises ``GateError``."""
    try:
        return tomllib.loads(pyproject.read_text())
    except (OSError, tomllib.TOMLDecodeError) as e:
        raise GateError(f"cannot read {pyproject}: {e}") from e


def read_floor(pyproject: Path) -> tuple[float, int]:
    """``(fail_under, precision)`` from ``[tool.coverage.report]``; precision defaults to 0."""
    data = _read_pyproject(pyproject)
    report = data.get("tool", {}).get("coverage", {}).get("report", {})
    if "fail_under" not in report:
        raise GateError(f"{pyproject} has no [tool.coverage.report] fail_under to ratchet")
    raw, precision = report["fail_under"], report.get("precision", 0)
    # bool is an int subclass, and TOML's nan/inf are floats: refuse all three explicitly
    if isinstance(raw, bool) or not isinstance(raw, (int, float)):
        raise GateError(f"{pyproject}: fail_under must be a number, got {raw!r}")
    floor = float(raw)
    if not math.isfinite(floor) or not 0 <= floor <= 100:
        raise GateError(f"{pyproject}: fail_under must be a finite number in 0-100, got {raw!r}")
    if isinstance(precision, bool) or not isinstance(precision, int) or precision < 0:
        raise GateError(f"{pyproject}: precision must be a non-negative int, got {precision!r}")
    return floor, precision


def totals(cov: dict) -> Totals:
    """Combined, line-only and branch-only totals of a coverage.py JSON report."""
    t = cov.get("totals")
    if not t or "percent_covered" not in t:
        raise GateError("coverage report has no totals.percent_covered")
    combined = float(t["percent_covered"])
    lines = float(t.get("percent_statements_covered", combined))
    branches = t.get("percent_branches_covered") if _has_branches(cov) else None
    return Totals(combined, lines, None if branches is None else float(branches))


def _has_branches(cov: dict) -> bool:
    return bool(cov.get("meta", {}).get("branch_coverage"))


def _relative(key: str, repo_root: Path | None) -> str:
    path = Path(key)
    if path.is_absolute() and repo_root is not None:
        try:
            return path.relative_to(repo_root.resolve()).as_posix()
        except ValueError:
            return path.as_posix()
    return path.as_posix()


def _report_files(cov: dict, repo_root: Path | None) -> dict[str, dict]:
    return {_relative(k, repo_root): v for k, v in cov.get("files", {}).items()}


_DROPPING_KEYS = (
    ("report", "omit"),
    ("report", "include"),
    ("report", "skip_empty"),
)

_PATTERN_CHARS = frozenset("*?[$")
_CANNOT_VOUCH = "--source-root cannot vouch that every changed module is reported"


def _literal_omits(entries: object, pyproject: Path, repo_root: Path) -> frozenset[str]:
    """The repo-relative paths a ``[tool.coverage.run] omit`` of literal file paths names.

    ``entries`` must be a list of strings, and each entry a literal path to one file:

    * no glob character (``*``, ``?``, ``[``) and no ``$`` (coverage.py expands ``$VAR``);
    * ``/`` separators only, never ``\\``;
    * at least one ``/``: coverage.py matches a slash-free entry by file name anywhere in the
      tree, so a repo-root file is spelled ``./name.py``;
    * relative, without ``..``, naming an existing file under ``repo_root`` with no symlink on
      the way (coverage.py matches the resolved path).

    For such an entry coverage.py's own matching reduces to equality with the one path, so the
    gate can subtract it exactly; anything else is refused rather than matched. Assumes coverage
    ran with ``repo_root`` as its working directory, the directory coverage.py resolves a
    relative entry against.
    """
    where = f"{pyproject} [tool.coverage.run] omit"
    if not isinstance(entries, list) or not all(isinstance(e, str) for e in entries):
        raise GateError(f"{_CANNOT_VOUCH}: {where} must be a list of strings")
    paths: set[str] = set()
    for entry in entries:
        path = PurePosixPath(entry)
        if not _PATTERN_CHARS.isdisjoint(entry):
            why = "is a pattern, not a literal path (no glob character and no '$')"
        elif "\\" in entry:
            why = "uses a '\\' separator; write it with '/'"
        elif "/" not in entry:
            why = (
                "has no '/', so coverage.py omits every file of that name anywhere in the "
                f"tree; spell a repo-root file as './{entry}'"
            )
        elif path.is_absolute() or ".." in path.parts:
            why = "must be a relative path under the repo root, without '..'"
        elif not (repo_root / path).is_file():
            why = (
                f"is not an existing file under the repo root {repo_root} (a stale entry, a "
                "directory, or stray whitespace)"
            )
        elif (repo_root / path).resolve() != repo_root.resolve() / path:
            why = "goes through a symlink, and coverage.py omits the resolved path; name the real path"
        else:
            paths.add(path.as_posix())
            continue
        raise GateError(f"{_CANNOT_VOUCH}: {where} entry {entry!r} {why}, or drop --source-root")
    return frozenset(paths)


def check_source_root_config(pyproject: Path, repo_root: Path) -> frozenset[str]:
    """Refuse ``--source-root`` when pyproject's ``[tool.coverage.*]`` can drop files from the
    report in a way the gate cannot account for exactly; return the files it drops literally.

    ``unmatched_sources`` rests on "every module under the measured package is reported, except
    the ones named here". ``report.omit``, ``report.include`` and ``report.skip_empty`` are
    refused outright, and so is a ``run.omit`` with any entry that is not a literal path to
    one file (``_literal_omits`` holds the rules): re-implementing coverage.py's pattern and
    emptiness rules here would be a second, drifting copy of them, so the gate fails loud
    instead of guessing. A ``run.omit`` of literal file paths is accepted and its
    repo-relative paths are returned, for the caller to pass to ``unmatched_sources`` as
    ``omitted``. Only the ``--pyproject`` file is read: a
    ``.coveragerc``, ``setup.cfg`` or ``tox.ini`` coverage config is outside this check.
    """
    try:
        data = tomllib.loads(pyproject.read_text())
    except (OSError, tomllib.TOMLDecodeError) as e:
        raise GateError(f"cannot read {pyproject}: {e}") from e
    coverage = data.get("tool", {}).get("coverage", {})
    set_keys = [
        f"[tool.coverage.{table}] {key}"
        for table, key in _DROPPING_KEYS
        if coverage.get(table, {}).get(key)
    ]
    if set_keys:
        raise GateError(
            f"{_CANNOT_VOUCH}: {pyproject} sets {', '.join(set_keys)}, which drops files from the report; drop --source-root "
            "or that setting"
        )
    run = coverage.get("run", {})
    return _literal_omits(run["omit"], pyproject, repo_root) if "omit" in run else frozenset()


def check_source_root(source_root: Path, repo_root: Path) -> None:
    """``source_root`` must be a relative directory that exists under ``repo_root``."""
    if source_root.is_absolute() or not (repo_root / source_root).is_dir():
        raise GateError(
            f"--source-root {source_root} is not a directory relative to the repo root {repo_root}"
        )


def unmatched_sources(
    cov: dict,
    changed: dict[str, set[int]],
    source_root: Path,
    *,
    repo_root: Path = Path("."),
    omitted: frozenset[str] = frozenset(),
) -> list[str]:
    """Changed ``.py`` files under ``source_root`` that the report does not list, less the
    repo-relative paths in ``omitted`` (the literal ``run.omit`` files
    ``check_source_root_config`` returns).

    Contract (the precondition of the exit-2 rule): coverage measures the package at
    ``source_root`` through ``source=``; pyproject's ``[tool.coverage.*]`` drops no file from
    the report other than those in ``omitted`` (enforced by ``check_source_root_config``); and
    ``[tool.coverage.report] include_namespace_packages = true``, so a module in a directory
    without ``__init__.py``, which a built wheel can still ship, is listed too. coverage.py then
    reports every other module under the root, executed or not, so a missing one means the
    report's paths and the diff's paths do not line up, or that namespace directories are not
    included. ``omitted`` is the only exemption. ``source_root`` must be a relative directory
    that exists under ``repo_root`` (``check_source_root``); anything else raises
    ``GateError`` rather than silently checking nothing.
    """
    check_source_root(source_root, repo_root)
    files = _report_files(cov, repo_root)
    root = source_root.as_posix().rstrip("/")
    return sorted(
        p
        for p in changed
        if p.startswith(root + "/") and p.endswith(".py") and p not in files and p not in omitted
    )


def diff_coverage(
    cov: dict, changed: dict[str, set[int]], *, repo_root: Path | None = None
) -> DiffResult:
    """Coverage of ``changed`` lines (and the branch arcs leaving them) in measured files."""
    files = _report_files(cov, repo_root)
    branch = _has_branches(cov)
    covered_lines = num_lines = covered_branches = num_branches = matched = 0
    missing: dict[str, list[int]] = {}
    missing_branches: dict[str, list[str]] = {}
    for path in sorted(changed):
        entry = files.get(path)
        if entry is None:
            continue
        matched += 1
        lines = changed[path]
        hit = lines & set(entry.get("executed_lines", []))
        miss = lines & set(entry.get("missing_lines", []))
        covered_lines += len(hit)
        num_lines += len(hit) + len(miss)
        if miss:
            missing[path] = sorted(miss)
        if branch:
            hit_arcs = [a for a in entry.get("executed_branches", []) if a[0] in lines]
            miss_arcs = [a for a in entry.get("missing_branches", []) if a[0] in lines]
            covered_branches += len(hit_arcs)
            num_branches += len(hit_arcs) + len(miss_arcs)
            if miss_arcs:
                missing_branches[path] = [f"{a}->{b}" for a, b in sorted(miss_arcs)]
    return DiffResult(
        covered_lines,
        num_lines,
        covered_branches,
        num_branches,
        missing,
        missing_branches,
        changed_files=len(changed),
        matched_files=matched,
    )


def _fmt_floor(value: float) -> str:
    return str(int(value)) if float(value).is_integer() else f"{value:g}"


def ratchet(total: float, floor: float, *, slack: float, precision: int) -> RatchetResult:
    """Fail above ``floor + slack`` (naming the floor to commit) or below ``floor``.

    Both comparisons use the total rounded to the report's ``precision``, as coverage.py's own
    ``fail_under`` check does, so the gate and pytest-cov never disagree on a boundary. Like
    coverage.py, a floor of 100 needs a total of exactly 100 (no rounding), and the gate never
    suggests 100 for a total that is not exactly 100.
    """
    rounded = round(total, precision)
    if rounded < floor or (floor == 100 and total != 100):
        return RatchetResult(
            False,
            f"total {total:.2f}% is below the floor fail_under = {_fmt_floor(floor)}",
        )
    if rounded > floor + slack:
        # The largest multiple of `slack` not above the rounded total (with slack 0.5, the total
        # rounded down to a half point), held below 100 unless the total is exactly 100, so
        # always a value the next run accepts.
        suggested = math.floor(rounded / slack) * slack
        if suggested >= 100 and total != 100:  # coverage.py would reject 100 for this total
            suggested = math.ceil(100 / slack - 1) * slack
        return RatchetResult(
            False,
            f"total {total:.2f}% is more than {slack:g} points above the floor "
            f"{_fmt_floor(floor)}: set `[tool.coverage.report] fail_under = "
            f"{_fmt_floor(suggested)}` in pyproject.toml in this PR",
            suggested,
        )
    return RatchetResult(True, f"total {total:.2f}% is within {slack:g} of the floor")


def _pct(value: float | None) -> str:
    return "n/a" if value is None else f"{value:.2f}%"


def render_summary(
    t: Totals,
    floor: float | None,
    r: RatchetResult | None,
    d: DiffResult | None,
    *,
    diff_threshold: float,
    exempted: list[str] | None = None,
    unmeasured: list[str] | None = None,
) -> str:
    """The Markdown block the gate writes to the job summary. ``exempted`` lists the changed
    files a literal ``run.omit`` took out of the report, which the diff gate never scores;
    ``unmeasured`` lists the other changed ``.py`` files the report does not list.
    ``floor=None`` (the floor was not read) renders the floor row as ``not checked``;
    ``r=None`` (the ratchet did not run) renders the floor check as skipped."""
    out = [
        "### Coverage gates",
        "",
        "| Figure | Value |",
        "|---|---|",
        f"| Total (lines + branches) | {_pct(t.combined)} |",
        f"| Lines | {_pct(t.lines)} |",
        f"| Branches | {_pct(t.branches)} |",
        f"| Floor (`fail_under`) | {'not checked' if floor is None else _fmt_floor(floor)} |",
    ]
    if d is None:
        diff_cell = "not a pull request"
    elif d.percent is None:
        diff_cell = "no measured lines changed"
    else:
        verdict = "pass" if d.percent >= diff_threshold else "FAIL"
        diff_cell = (
            f"{_pct(d.percent)} ({d.covered_lines}/{d.num_lines} lines, "
            f"{d.covered_branches}/{d.num_branches} branches; needs {diff_threshold:g}%) "
            f"{verdict}"
        )
    out.append(f"| Diff coverage | {diff_cell} |")
    if d is not None:
        out += [
            "",
            f"Diff scope: {d.changed_files} changed files, {d.matched_files} matched the report",
        ]
    if r is None:
        floor_check = "skipped — a line-only (testmon) report; the floor is checked on full runs"
    else:
        floor_check = f"{'pass' if r.ok else 'FAIL'} — {r.message}"
    out += ["", f"**Floor check:** {floor_check}"]
    if d is not None and (d.missing or d.missing_branches):
        out += ["", "**Changed lines not covered:**", ""]
        for path in sorted(set(d.missing) | set(d.missing_branches)):
            parts = [str(n) for n in d.missing.get(path, [])]
            parts += d.missing_branches.get(path, [])
            out.append(f"- `{path}`: {', '.join(parts)}")
    if exempted:
        named = ", ".join(f"`{p}`" for p in exempted)
        out += ["", f"Not gated (named in `[tool.coverage.run] omit`): {named}"]
    if unmeasured:
        n = len(unmeasured)
        noun = f"{n} changed <code>.py</code> file{'' if n == 1 else 's'}"
        out += [
            "",
            f"<details><summary>Not measured: {noun} the report does not list</summary>",
            "",
            ", ".join(f"`{p}`" for p in unmeasured),
            "",
            "</details>",
        ]
    return "\n".join(out) + "\n"


def require_merge_head(repo_root: Path) -> None:
    """Refuse ``--base HEAD^1`` unless HEAD is a merge commit (has a second parent).

    ``HEAD^1...HEAD`` is a PR's change only when HEAD is the PR's merge commit, the default
    ``pull_request`` checkout. On a plain commit (say, a checkout of the PR head sha), HEAD^1 is
    the PR's previous commit and the gate would score only the last commit.
    """
    proc = subprocess.run(
        ["git", "-C", str(repo_root), "rev-parse", "-q", "--verify", "HEAD^2"],
        capture_output=True,
        text=True,
    )
    if proc.returncode != 0:
        raise GateError(
            "--base HEAD^1 expects HEAD to be the PR merge commit (the default pull_request "
            "checkout, refs/pull/<n>/merge), but HEAD has no second parent; check out the merge "
            "ref, not the PR head"
        )


def git_changed_lines(base: str, repo_root: Path) -> dict[str, set[int]]:
    """Lines added since the merge base of ``base`` and ``HEAD`` (``base...HEAD``).

    Every diff option the parser depends on is explicit, overriding the host config it would
    otherwise read: prefixes (``diff.noprefix`` / ``diff.mnemonicPrefix``), hunk fusion
    (``diff.interHunkContext``), rename detection (``diff.renames``), ``diff.relative``, color
    and external diff drivers. The parser also counts only ``+`` body lines, so a fused hunk
    could not score its context lines anyway.
    """
    cmd = [
        "git",
        "-C",
        str(repo_root),
        "-c",
        "core.quotePath=false",
        "diff",
        "--no-color",
        "--no-ext-diff",
        "--no-relative",
        "--src-prefix=a/",
        "--dst-prefix=b/",
        "--unified=0",
        "--inter-hunk-context=0",
        "-M",
        f"{base}...HEAD",
    ]
    proc = subprocess.run(cmd, capture_output=True, text=True)
    if proc.returncode != 0:
        raise GateError(f"git diff {base}...HEAD failed: {proc.stderr.strip()}")
    return parse_changed_lines(proc.stdout)


def _parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    p.add_argument("--coverage-json", type=Path, required=True)
    p.add_argument("--pyproject", type=Path, default=Path("pyproject.toml"))
    src = p.add_mutually_exclusive_group()
    src.add_argument("--base", help="base commit; diff coverage runs against base...HEAD")
    src.add_argument("--diff-file", type=Path, help="a saved `git diff --unified=0` instead")
    p.add_argument("--repo-root", type=Path, default=Path("."))
    p.add_argument(
        "--source-root",
        type=Path,
        action="append",
        help="a measured package's directory, relative to --repo-root (e.g. src/<package>); repeat "
        "it for each package. A changed .py under one that the report does not list is an input "
        "error, not an unmeasured file, unless [tool.coverage.run] omit names it literally. "
        "Refused on every run when pyproject's [tool.coverage.*] sets report.omit, "
        "report.include or report.skip_empty, or a run.omit entry that is not a literal path to "
        "one file: no glob character or '$', '/' separators with at least one '/' (a repo-root "
        "file is ./name.py), relative without '..', an existing file reached without a symlink.",
    )
    p.add_argument("--diff-threshold", type=float, default=90.0)
    p.add_argument("--ratchet-slack", type=float, default=0.5)
    p.add_argument("--summary", type=Path, help="append the Markdown summary here")
    p.add_argument(
        "--no-ratchet",
        action="store_true",
        help="skip the floor ratchet and the fail_under read (a line-only testmon report); "
        "diff coverage still runs",
    )
    return p


def _emit(text: str, summary: Path | None) -> None:
    if summary is None:
        sys.stdout.write(text)
        return
    with summary.open("a") as f:
        f.write(text)
    sys.stdout.write(text)


def main(argv: list[str] | None = None) -> int:
    args = _parser().parse_args(argv)
    try:
        try:
            cov = json.loads(args.coverage_json.read_text())
        except (OSError, ValueError) as e:
            raise GateError(f"cannot read coverage report {args.coverage_json}: {e}") from e
        floor: float | None = None
        precision = 0
        if args.no_ratchet:
            _read_pyproject(args.pyproject)
        else:
            floor, precision = read_floor(args.pyproject)
        t = totals(cov)
        roots: list[Path] = args.source_root or []
        omitted: frozenset[str] = frozenset()
        if roots:  # on every run, not only on a diff run
            omitted = check_source_root_config(args.pyproject, args.repo_root)
            for root in roots:
                check_source_root(root, args.repo_root)
        changed = None
        if args.base == "HEAD^1":
            require_merge_head(args.repo_root)
        if args.base:
            changed = git_changed_lines(args.base, args.repo_root)
        elif args.diff_file:
            try:
                diff_text = args.diff_file.read_text()
            except OSError as e:
                raise GateError(f"cannot read diff file {args.diff_file}: {e}") from e
            changed = parse_changed_lines(diff_text)
        if changed is not None and roots:
            unmatched = sorted(
                {
                    path
                    for root in roots
                    for path in unmatched_sources(
                        cov, changed, root, repo_root=args.repo_root, omitted=omitted
                    )
                }
            )
            if unmatched:
                named = ", ".join(str(root) for root in roots)
                raise GateError(
                    f"coverage did not report changed source files under {named}: "
                    f"{', '.join(unmatched)}. Either the report's paths and the diff's do not "
                    "line up (a path mismatch), the file has a name coverage skips (not an "
                    "importable module name), or it sits in a directory without __init__.py "
                    "and [tool.coverage.report] include_namespace_packages is not true"
                )
    except GateError as e:
        _emit(f"### Coverage gates\n\n**Could not run:** {e}\n", args.summary)
        sys.stdout.write(f"::error::coverage gates could not run: {e}\n")
        return 2
    r = (
        None
        if floor is None
        else ratchet(t.combined, floor, slack=args.ratchet_slack, precision=precision)
    )
    d = None if changed is None else diff_coverage(cov, changed, repo_root=args.repo_root)
    reported = _report_files(cov, args.repo_root)
    exempted = sorted(p for p in omitted & set(changed or ()) if p not in reported)
    unmeasured = sorted(
        p for p in changed or () if p.endswith(".py") and p not in reported and p not in exempted
    )
    summary = render_summary(
        t,
        floor,
        r,
        d,
        diff_threshold=args.diff_threshold,
        exempted=exempted,
        unmeasured=unmeasured,
    )
    _emit(summary, args.summary)
    diff_ok = d is None or d.percent is None or d.percent >= args.diff_threshold
    return 0 if ((r is None or r.ok) and diff_ok) else 1


if __name__ == "__main__":
    sys.exit(main())
