"""Tests for ``.github/scripts/coverage_gate.py``: diff coverage, the floor ratchet, the summary."""

from __future__ import annotations

import json
import subprocess
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent))

from _script_loader import load_script  # noqa: E402

_REPO = Path(__file__).resolve().parents[2]
_SCRIPT = _REPO / ".github" / "scripts" / "coverage_gate.py"
gate = load_script("_ci_coverage_gate", _SCRIPT)


# --- fixtures ---------------------------------------------------------------------------------


def _file(executed, missing, executed_branches=None, missing_branches=None):
    entry = {"executed_lines": executed, "missing_lines": missing}
    if executed_branches is not None:
        entry["executed_branches"] = executed_branches
        entry["missing_branches"] = missing_branches or []
    return entry


def _cov(files, *, branch=True, totals=None):
    if totals is None:
        totals = {
            "percent_covered": 95.5,
            "percent_statements_covered": 96.25,
            "percent_branches_covered": 91.0,
            "covered_lines": 77,
            "num_statements": 80,
            "covered_branches": 91,
            "num_branches": 100,
        }
    return {"meta": {"branch_coverage": branch}, "files": files, "totals": totals}


def _pyproject(tmp_path, body):
    path = tmp_path / "pyproject.toml"
    path.write_text(body)
    return path


_DIFF = """\
diff --git a/src/pkg/a.py b/src/pkg/a.py
index 1111111..2222222 100644
--- a/src/pkg/a.py
+++ b/src/pkg/a.py
@@ -3,0 +4,2 @@ def f():
+    x = 1
+    y = 2
@@ -10 +12 @@ def g():
-    return 0
+    return 1
@@ -20,3 +22,0 @@ def h():
-    a
-    b
-    c
diff --git a/src/pkg/gone.py b/src/pkg/gone.py
deleted file mode 100644
--- a/src/pkg/gone.py
+++ /dev/null
@@ -1,2 +0,0 @@
-x = 1
-y = 2
diff --git a/src/pkg/new.py b/src/pkg/new.py
new file mode 100644
--- /dev/null
+++ b/src/pkg/new.py
@@ -0,0 +1,3 @@
+a = 1
+b = 2
+c = 3
diff --git a/old_name.py b/src/pkg/renamed.py
similarity index 90%
rename from old_name.py
rename to src/pkg/renamed.py
--- a/old_name.py
+++ b/src/pkg/renamed.py
@@ -5 +5 @@
-z = 0
+z = 9
"""


# --- parse_changed_lines ----------------------------------------------------------------------


def test_parse_changed_lines_reads_added_lines_per_new_path():
    changed = gate.parse_changed_lines(_DIFF)
    assert changed == {
        "src/pkg/a.py": {4, 5, 12},
        "src/pkg/new.py": {1, 2, 3},
        "src/pkg/renamed.py": {5},
    }


def test_parse_changed_lines_skips_pure_deletions_and_deleted_files():
    changed = gate.parse_changed_lines(_DIFF)
    assert "src/pkg/gone.py" not in changed
    assert 22 not in changed["src/pkg/a.py"]


def test_parse_changed_lines_handles_hunk_without_count():
    diff = "--- a/x.py\n+++ b/x.py\n@@ -1 +7 @@\n+q\n"
    assert gate.parse_changed_lines(diff) == {"x.py": {7}}


def test_parse_changed_lines_an_added_line_like_a_header_is_content():
    # The added line's text is "++ b/y.py": it is content of x.py, not a new file header.
    diff = "--- a/x.py\n+++ b/x.py\n@@ -0,0 +1,2 @@\n+++ b/y.py\n+z\n@@ -9,0 +10 @@\n+w\n"
    assert gate.parse_changed_lines(diff) == {"x.py": {1, 2, 10}}


def test_parse_changed_lines_empty_diff():
    assert gate.parse_changed_lines("") == {}


def test_parse_changed_lines_unquotes_a_c_quoted_header():
    # git C-quotes a path holding `"`, `\`, a tab or a newline, prefix included
    diff = '--- "a/src/we\\"ird\\tname.py"\n+++ "b/src/we\\"ird\\tname.py"\n@@ -0,0 +1 @@\n+x\n'
    assert gate.parse_changed_lines(diff) == {'src/we"ird\tname.py': {1}}


def test_parse_changed_lines_unquotes_octal_escapes_as_utf8():
    diff = '--- "a/caf\\303\\251.py"\n+++ "b/caf\\303\\251.py"\n@@ -0,0 +2 @@\n+x\n'
    assert gate.parse_changed_lines(diff) == {"café.py": {2}}


@pytest.mark.parametrize(
    "target",
    ["src/pkg/a.py", "w/src/pkg/a.py", '"src/pkg/a.py"', '"b/unterminated', '"b/bad\\qescape.py"'],
    ids=["noprefix", "mnemonic", "quoted-noprefix", "bad-quote", "bad-escape"],
)
def test_parse_changed_lines_refuses_an_unparseable_header(target):
    diff = f"--- a/src/pkg/a.py\n+++ {target}\n@@ -0,0 +1 @@\n+x\n"
    with pytest.raises(gate.GateError, match="header"):
        gate.parse_changed_lines(diff)


def test_parse_changed_lines_scores_only_added_body_lines_of_a_fused_hunk():
    # diff.interHunkContext fuses two -U0 hunks; the context lines between them are unchanged
    diff = (
        "--- a/x.py\n+++ b/x.py\n@@ -2,5 +2,5 @@\n"
        "-old2\n+new2\n three\n four\n five\n-old6\n+new6\n"
    )
    assert gate.parse_changed_lines(diff) == {"x.py": {2, 6}}


def test_parse_changed_lines_a_removed_line_like_a_header_is_content():
    # removed "-- a/y.py" then added "++ b/y.py": both are hunk body, not a file header
    diff = "--- a/x.py\n+++ b/x.py\n@@ -3 +3 @@\n--- a/y.py\n+++ b/y.py\n"
    assert gate.parse_changed_lines(diff) == {"x.py": {3}}


def test_parse_changed_lines_attributes_nothing_to_a_deleted_file():
    # even a malformed `+` body line under a /dev/null target names no file
    diff = "--- a/x.py\n+++ /dev/null\n@@ -1 +1 @@\n-a\n+b\n"
    assert gate.parse_changed_lines(diff) == {}


def test_parse_changed_lines_ignores_the_no_newline_marker():
    diff = "--- a/x.py\n+++ b/x.py\n@@ -1 +1 @@\n-a\n\\ No newline at end of file\n+b\n"
    assert gate.parse_changed_lines(diff) == {"x.py": {1}}


def test_parse_changed_lines_strips_only_that_one_tab():
    # a path that itself ends in a space keeps it: only git's one trailing TAB goes
    diff = "--- a/src/trail \t\n+++ b/src/trail \t\n@@ -0,0 +1 @@\n+x\n"
    assert gate.parse_changed_lines(diff) == {"src/trail ": {1}}


def test_parse_changed_lines_strips_the_tab_git_puts_after_a_spaced_path():
    diff = "--- a/src/a b.py\t\n+++ b/src/a b.py\t\n@@ -0,0 +1 @@\n+x\n"
    assert gate.parse_changed_lines(diff) == {"src/a b.py": {1}}


# --- read_floor -------------------------------------------------------------------------------


def test_read_floor_reads_fail_under_and_precision(tmp_path):
    path = _pyproject(tmp_path, "[tool.coverage.report]\nfail_under = 93\nprecision = 2\n")
    assert gate.read_floor(path) == (93.0, 2)


def test_read_floor_precision_defaults_to_zero(tmp_path):
    path = _pyproject(tmp_path, "[tool.coverage.report]\nfail_under = 93.5\n")
    assert gate.read_floor(path) == (93.5, 0)


def test_read_floor_refuses_unreadable_toml(tmp_path):
    path = _pyproject(tmp_path, "[tool.coverage.report\n")
    with pytest.raises(gate.GateError, match="cannot read"):
        gate.read_floor(path)


def test_read_floor_refuses_missing_fail_under(tmp_path):
    path = _pyproject(tmp_path, "[tool.coverage.run]\nbranch = true\n")
    with pytest.raises(gate.GateError, match="fail_under"):
        gate.read_floor(path)


@pytest.mark.parametrize(
    "body",
    [
        "fail_under = nan\n",
        "fail_under = inf\n",
        'fail_under = "ninety"\n',
        "fail_under = -1\n",
        "fail_under = 100.5\n",
        "fail_under = true\n",
        "fail_under = 90\nprecision = -1\n",
        "fail_under = 90\nprecision = 1.5\n",
        'fail_under = 90\nprecision = "2"\n',
    ],
    ids=[
        "nan",
        "inf",
        "string",
        "negative",
        "over-100",
        "bool",
        "precision-negative",
        "precision-float",
        "precision-string",
    ],
)
def test_read_floor_refuses_an_invalid_floor_or_precision(tmp_path, body):
    path = _pyproject(tmp_path, "[tool.coverage.report]\n" + body)
    with pytest.raises(gate.GateError, match=r"fail_under|precision"):
        gate.read_floor(path)


@pytest.mark.parametrize("value", ["0", "100", "94.5"])
def test_read_floor_accepts_the_range_ends(tmp_path, value):
    path = _pyproject(tmp_path, f"[tool.coverage.report]\nfail_under = {value}\n")
    assert gate.read_floor(path) == (float(value), 0)


def test_main_reports_a_nan_floor_as_an_input_error(tmp_path):
    cov_path, pyproject = _write_inputs(tmp_path)
    pyproject.write_text("[tool.coverage.report]\nfail_under = nan\n")
    rc, text = _run(tmp_path, cov_path, pyproject)
    assert rc == 2
    assert "**Could not run:**" in text and "fail_under" in text


# --- totals -----------------------------------------------------------------------------------


def test_totals_with_branch_data():
    t = gate.totals(_cov({}))
    assert (t.combined, t.lines, t.branches) == (95.5, 96.25, 91.0)


def test_totals_without_branch_data():
    cov = _cov({}, branch=False, totals={"percent_covered": 96.0, "num_statements": 10})
    t = gate.totals(cov)
    assert (t.combined, t.lines, t.branches) == (96.0, 96.0, None)


def test_totals_refuses_a_report_with_no_totals():
    with pytest.raises(gate.GateError, match="totals"):
        gate.totals({"files": {}})


# --- diff_coverage ----------------------------------------------------------------------------


def test_diff_coverage_counts_only_executable_changed_lines():
    cov = _cov({"src/pkg/a.py": _file([1, 4, 12], [5])})
    result = gate.diff_coverage(cov, {"src/pkg/a.py": {4, 5, 6, 12}})
    assert (result.covered_lines, result.num_lines) == (2, 3)
    assert result.missing == {"src/pkg/a.py": [5]}


def test_diff_coverage_counts_branches_from_changed_lines():
    cov = _cov(
        {
            "src/pkg/a.py": _file(
                [4, 5, 6, 9],
                [],
                executed_branches=[[4, 5], [9, 10]],
                missing_branches=[[4, 6], [9, -1]],
            )
        }
    )
    result = gate.diff_coverage(cov, {"src/pkg/a.py": {4}})
    assert (result.covered_branches, result.num_branches) == (1, 2)
    assert result.missing_branches == {"src/pkg/a.py": ["4->6"]}
    assert result.percent == pytest.approx(100 * (1 + 1) / (1 + 2))


def test_diff_coverage_ignores_files_coverage_does_not_measure():
    cov = _cov({"src/pkg/a.py": _file([1], [])})
    result = gate.diff_coverage(cov, {".github/scripts/x.py": {1, 2}, "README.md": {3}})
    assert result.num_lines == 0 and result.num_branches == 0
    assert result.percent is None


def test_diff_coverage_counts_changed_and_matched_files():
    cov = _cov({"src/pkg/a.py": _file([1], [])})
    changed = {"src/pkg/a.py": {1}, "README.md": {3}, "tests/t.py": {1}}
    result = gate.diff_coverage(cov, changed)
    assert (result.changed_files, result.matched_files) == (3, 1)


def _packages(root, *dirs):
    """Create package dirs (with ``__init__.py``) under ``root``."""
    for d in dirs:
        (root / d).mkdir(parents=True, exist_ok=True)
        (root / d / "__init__.py").write_text("")


def test_unmatched_sources_names_python_files_under_the_root_the_report_lacks(tmp_path):
    _packages(tmp_path, "src/pkg", "src/pkg/sub")
    (tmp_path / "src/pkg/nspkg").mkdir()  # no __init__.py: still shipped, so still required
    cov = _cov({"src/pkg/a.py": _file([1], [])})
    changed = {
        "src/pkg/a.py": {1},
        "src/pkg/new.py": {1},  # under the root, a .py, not in the report: a mapping fault
        "src/pkg/sub/deep.py": {1},  # a nested package counts too
        "src/pkg/nspkg/loose.py": {1},  # a namespace dir is no exemption
        "src/pkg/py.typed": {1},  # not a .py
        "src/other/x.py": {1},  # outside the root
        "tests/t.py": {1},
    }
    got = gate.unmatched_sources(cov, changed, Path("src/pkg"), repo_root=tmp_path)
    assert got == ["src/pkg/new.py", "src/pkg/nspkg/loose.py", "src/pkg/sub/deep.py"]


def test_unmatched_sources_accepts_a_root_with_a_trailing_slash(tmp_path):
    _packages(tmp_path, "src/pkg", "src/pkgx")
    cov = _cov({})
    got = gate.unmatched_sources(cov, {"src/pkg/a.py": {1}}, Path("src/pkg/"), repo_root=tmp_path)
    assert got == ["src/pkg/a.py"]
    got = gate.unmatched_sources(cov, {"src/pkgx/a.py": {1}}, Path("src/pkg"), repo_root=tmp_path)
    assert got == []


@pytest.mark.parametrize("root", ["src/missing", "/abs/src/pkg"], ids=["missing", "absolute"])
def test_unmatched_sources_refuses_a_root_that_is_not_a_repo_dir(tmp_path, root):
    _packages(tmp_path, "src/pkg")
    with pytest.raises(gate.GateError, match="source-root"):
        gate.unmatched_sources(_cov({}), {"src/pkg/a.py": {1}}, Path(root), repo_root=tmp_path)


@pytest.mark.parametrize(
    "body",
    [
        "[tool.coverage.report]\nskip_empty = true\n",
        '[tool.coverage.report]\nomit = ["*/x.py"]\n',
        '[tool.coverage.report]\ninclude = ["src/pkg/a.py"]\n',
    ],
    ids=["report-skip-empty", "report-omit", "report-include"],
)
def test_source_root_refuses_a_config_that_drops_files_from_the_report(tmp_path, body):
    path = _pyproject(tmp_path, body)
    with pytest.raises(gate.GateError, match="--source-root"):
        gate.check_source_root_config(path, tmp_path)


def test_source_root_config_check_refuses_an_unreadable_pyproject(tmp_path):
    with pytest.raises(gate.GateError, match="cannot read"):
        gate.check_source_root_config(tmp_path / "absent.toml", tmp_path)


def test_source_root_accepts_a_config_that_drops_nothing(tmp_path):
    path = _pyproject(tmp_path, '[tool.coverage.run]\nsource = ["pkg"]\nbranch = true\n')
    assert gate.check_source_root_config(path, tmp_path) == frozenset()


def _omitted_file(tmp_path, rel="src/pkg/_smoke.py"):
    target = tmp_path / rel
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text("import torch\n")
    return rel


@pytest.mark.parametrize(
    ("rel", "spelling"),
    [
        ("src/pkg/_smoke.py", "src/pkg/_smoke.py"),
        ("src/pkg/_smoke.py", "./src/pkg/_smoke.py"),
        ("_smoke.py", "./_smoke.py"),
    ],
    ids=["plain", "dot-slash", "repo-root-file"],
)
def test_source_root_accepts_a_literal_run_omit_and_returns_its_path(tmp_path, rel, spelling):
    _omitted_file(tmp_path, rel)
    path = _pyproject(tmp_path, f'[tool.coverage.run]\nomit = ["{spelling}"]\n')
    assert gate.check_source_root_config(path, tmp_path) == frozenset({rel})


def test_source_root_accepts_a_literal_run_omit_with_a_relative_repo_root(tmp_path, monkeypatch):
    # CI passes no --repo-root, so the default Path(".") is what runs there
    _omitted_file(tmp_path)
    path = _pyproject(tmp_path, '[tool.coverage.run]\nomit = ["src/pkg/_smoke.py"]\n')
    monkeypatch.chdir(tmp_path)
    assert gate.check_source_root_config(path, Path(".")) == frozenset({"src/pkg/_smoke.py"})


def test_source_root_accepts_a_literal_run_omit_under_a_symlinked_repo_root(tmp_path):
    _omitted_file(tmp_path / "real")
    (tmp_path / "link").symlink_to(tmp_path / "real")
    path = _pyproject(tmp_path, '[tool.coverage.run]\nomit = ["src/pkg/_smoke.py"]\n')
    got = gate.check_source_root_config(path, tmp_path / "link")
    assert got == frozenset({"src/pkg/_smoke.py"})


def test_source_root_returns_every_literal_entry_once(tmp_path):
    _omitted_file(tmp_path)
    _omitted_file(tmp_path, "src/other/_probe.py")
    path = _pyproject(
        tmp_path,
        '[tool.coverage.run]\nomit = ["src/pkg/_smoke.py", "src/other/_probe.py", '
        '"./src/pkg/_smoke.py"]\n',
    )
    got = gate.check_source_root_config(path, tmp_path)
    assert got == frozenset({"src/pkg/_smoke.py", "src/other/_probe.py"})


def test_source_root_accepts_an_empty_run_omit_list(tmp_path):
    path = _pyproject(tmp_path, "[tool.coverage.run]\nomit = []\n")
    assert gate.check_source_root_config(path, tmp_path) == frozenset()


def test_source_root_resolves_omit_entries_against_the_repo_root_not_the_pyproject(tmp_path):
    repo, elsewhere = tmp_path / "repo", tmp_path / "cfg"
    _omitted_file(repo)
    _omitted_file(elsewhere, "src/pkg/_other.py")
    path = _pyproject(elsewhere, '[tool.coverage.run]\nomit = ["src/pkg/_smoke.py"]\n')
    assert gate.check_source_root_config(path, repo) == frozenset({"src/pkg/_smoke.py"})
    path.write_text('[tool.coverage.run]\nomit = ["src/pkg/_other.py"]\n')
    with pytest.raises(gate.GateError, match="not an existing file"):
        gate.check_source_root_config(path, repo)


@pytest.mark.parametrize(
    "entry",
    [
        "src/pkg/gen_*.py",
        "src/pkg/gen_?.py",
        "src/pkg/gen_[ab].py",
        "**/_smoke.py",
        "$SRC/pkg/_smoke.py",
        "src/$PKG/_smoke.py",
    ],
    ids=["star", "question", "bracket", "double-star", "env-var", "env-var-mid"],
)
def test_source_root_refuses_a_pattern_run_omit(tmp_path, entry):
    _omitted_file(tmp_path)
    path = _pyproject(tmp_path, f'[tool.coverage.run]\nomit = ["{entry}"]\n')
    with pytest.raises(gate.GateError, match=r"not a literal path.*drop --source-root"):
        gate.check_source_root_config(path, tmp_path)


def test_source_root_refuses_a_pattern_among_literal_entries(tmp_path):
    _omitted_file(tmp_path)
    path = _pyproject(
        tmp_path, '[tool.coverage.run]\nomit = ["src/pkg/_smoke.py", "src/pkg/gen_*.py"]\n'
    )
    with pytest.raises(gate.GateError, match=r"gen_\*\.py"):
        gate.check_source_root_config(path, tmp_path)


def test_source_root_refuses_a_backslash_separated_run_omit(tmp_path):
    _omitted_file(tmp_path)
    path = _pyproject(tmp_path, "[tool.coverage.run]\nomit = ['src\\pkg\\_smoke.py']\n")
    with pytest.raises(gate.GateError, match="write it with '/'"):
        gate.check_source_root_config(path, tmp_path)


def test_source_root_refuses_a_slash_free_run_omit(tmp_path):
    # coverage.py omits every file of a slash-free name, at any depth
    _omitted_file(tmp_path, "_smoke.py")
    path = _pyproject(tmp_path, '[tool.coverage.run]\nomit = ["_smoke.py"]\n')
    with pytest.raises(gate.GateError, match=r"\./_smoke\.py"):
        gate.check_source_root_config(path, tmp_path)


def test_source_root_refuses_a_run_omit_through_a_symlink(tmp_path):
    _omitted_file(tmp_path, "real/_smoke.py")
    (tmp_path / "src").mkdir()
    (tmp_path / "src" / "pkg").symlink_to(tmp_path / "real")
    path = _pyproject(tmp_path, '[tool.coverage.run]\nomit = ["src/pkg/_smoke.py"]\n')
    with pytest.raises(gate.GateError, match="symlink"):
        gate.check_source_root_config(path, tmp_path)


@pytest.mark.parametrize(
    "entry",
    ["src/pkg/gone.py", "src/pkg", "src/pkg/", "src/pkg/_smoke.py "],
    ids=["missing", "directory", "directory-slash", "trailing-space"],
)
def test_source_root_refuses_a_run_omit_that_is_not_an_existing_file(tmp_path, entry):
    _omitted_file(tmp_path)
    path = _pyproject(tmp_path, f'[tool.coverage.run]\nomit = ["{entry}"]\n')
    with pytest.raises(gate.GateError, match=r"not an existing file.*stale entry, a directory"):
        gate.check_source_root_config(path, tmp_path)


@pytest.mark.parametrize(
    "entry", ["/abs/src/pkg/_smoke.py", "src/../src/pkg/_smoke.py"], ids=["absolute", "dotdot"]
)
def test_source_root_refuses_a_run_omit_that_is_not_a_plain_relative_path(tmp_path, entry):
    _omitted_file(tmp_path)
    path = _pyproject(tmp_path, f'[tool.coverage.run]\nomit = ["{entry}"]\n')
    with pytest.raises(gate.GateError, match="relative"):
        gate.check_source_root_config(path, tmp_path)


@pytest.mark.parametrize(
    "value",
    ['"src/pkg/_smoke.py"', '""', "false", "[1]", '["src/pkg/_smoke.py", 1]'],
    ids=["string", "empty-string", "false", "int-entry", "mixed-entry"],
)
def test_source_root_refuses_a_run_omit_that_is_not_a_list_of_strings(tmp_path, value):
    _omitted_file(tmp_path)
    path = _pyproject(tmp_path, f"[tool.coverage.run]\nomit = {value}\n")
    with pytest.raises(gate.GateError, match="list of strings"):
        gate.check_source_root_config(path, tmp_path)


def test_source_root_still_refuses_report_keys_beside_a_literal_run_omit(tmp_path):
    _omitted_file(tmp_path)
    path = _pyproject(
        tmp_path,
        '[tool.coverage.run]\nomit = ["src/pkg/_smoke.py"]\n\n'
        '[tool.coverage.report]\nomit = ["src/pkg/_smoke.py"]\n',
    )
    with pytest.raises(gate.GateError, match=r"report\] omit"):
        gate.check_source_root_config(path, tmp_path)


def test_unmatched_sources_skips_a_literally_omitted_path(tmp_path):
    _packages(tmp_path, "src/pkg")
    # the exemption is the whole path: a same-named file elsewhere is still unmatched
    changed = {"src/pkg/_smoke.py": {1}, "src/pkg/sub/_smoke.py": {1}, "src/pkg/new.py": {1}}
    got = gate.unmatched_sources(
        _cov({}),
        changed,
        Path("src/pkg"),
        repo_root=tmp_path,
        omitted=frozenset({"src/pkg/_smoke.py"}),
    )
    assert got == ["src/pkg/new.py", "src/pkg/sub/_smoke.py"]


def test_diff_coverage_matches_absolute_report_paths(tmp_path):
    key = str(tmp_path / "src" / "pkg" / "a.py")
    cov = _cov({key: _file([4], [5])})
    result = gate.diff_coverage(cov, {"src/pkg/a.py": {4, 5}}, repo_root=tmp_path)
    assert (result.covered_lines, result.num_lines) == (1, 2)


def test_diff_coverage_leaves_absolute_paths_outside_the_repo_alone(tmp_path):
    outside = tmp_path / "elsewhere" / "a.py"
    cov = _cov({str(outside): _file([4], [])})
    result = gate.diff_coverage(cov, {"src/a.py": {4}}, repo_root=tmp_path / "repo")
    assert result.num_lines == 0


def test_diff_coverage_percent_is_lines_only_without_branch_data():
    cov = _cov({"a.py": _file([1, 2, 3], [4])}, branch=False)
    result = gate.diff_coverage(cov, {"a.py": {1, 2, 3, 4}})
    assert result.percent == pytest.approx(75.0)


# --- ratchet ----------------------------------------------------------------------------------


def test_ratchet_passes_within_slack():
    r = gate.ratchet(94.4, 94.0, slack=0.5, precision=0)
    assert r.ok and r.suggested_floor is None


def test_ratchet_passes_exactly_at_slack():
    assert gate.ratchet(94.5, 94.0, slack=0.5, precision=0).ok


def test_ratchet_fails_above_slack_and_names_the_new_floor():
    r = gate.ratchet(96.29, 94.0, slack=0.5, precision=0)
    assert not r.ok
    assert r.suggested_floor == 96.0
    assert "fail_under = 96" in r.message
    assert "pyproject.toml" in r.message


def test_ratchet_fails_just_above_the_slack():
    r = gate.ratchet(94.51, 94.0, slack=0.5, precision=2)
    assert not r.ok
    assert r.suggested_floor == 94.5
    assert "fail_under = 94.5" in r.message


def test_ratchet_suggested_floor_always_passes_the_ratchet():
    # floor(96.7) = 96 would still be more than 0.5 under 96.7; the suggestion steps by slack.
    r = gate.ratchet(96.7, 94.0, slack=0.5, precision=2)
    assert r.suggested_floor == 96.5
    assert "fail_under = 96.5" in r.message
    assert gate.ratchet(96.7, r.suggested_floor, slack=0.5, precision=2).ok


def test_ratchet_rounds_to_precision_in_the_slack_check_too():
    # 94.504 reports as 94.50 at precision 2: exactly at the slack, so it passes
    assert gate.ratchet(94.504, 94.0, slack=0.5, precision=2).ok
    # 94.506 reports as 94.51: over the slack
    assert not gate.ratchet(94.506, 94.0, slack=0.5, precision=2).ok


def test_ratchet_at_a_floor_of_100_needs_exactly_100():
    # coverage.py special-cases fail_under = 100: no rounding, the total must be exactly 100
    r = gate.ratchet(99.996, 100.0, slack=0.5, precision=2)
    assert not r.ok and "below" in r.message
    assert gate.ratchet(100.0, 100.0, slack=0.5, precision=2).ok


def test_ratchet_never_suggests_100_below_an_exact_100():
    # 99.996 rounds to 100.00, but a floor of 100 would fail it: suggest the grid step below
    r = gate.ratchet(99.996, 99.0, slack=0.5, precision=2)
    assert not r.ok and r.suggested_floor == 99.5
    assert gate.ratchet(99.996, r.suggested_floor, slack=0.5, precision=2).ok
    r = gate.ratchet(100.0, 99.0, slack=0.5, precision=2)
    assert r.suggested_floor == 100.0
    assert "fail_under = 100" in r.message


def test_ratchet_suggests_a_floor_from_the_rounded_total():
    # at precision 0, 94.6 reports as 95: the floor named is 95, and it passes the next run
    r = gate.ratchet(94.6, 93.0, slack=0.5, precision=0)
    assert not r.ok and r.suggested_floor == 95.0
    assert gate.ratchet(94.6, 95.0, slack=0.5, precision=0).ok


def test_ratchet_fails_below_the_floor_at_report_precision():
    r = gate.ratchet(93.9, 94.0, slack=0.5, precision=2)
    assert not r.ok and "below" in r.message
    # 93.996 reports as 94.00 at precision 2, which coverage's own fail_under accepts
    assert gate.ratchet(93.996, 94.0, slack=0.5, precision=2).ok


# --- summary ----------------------------------------------------------------------------------


def test_render_summary_reports_every_figure():
    t = gate.Totals(combined=95.5, lines=96.25, branches=91.0)
    d = gate.DiffResult(
        covered_lines=9,
        num_lines=10,
        covered_branches=1,
        num_branches=2,
        missing={"src/a.py": [7]},
        missing_branches={"src/a.py": ["7->9"]},
        changed_files=3,
        matched_files=1,
    )
    r = gate.ratchet(95.5, 95.0, slack=0.5, precision=2)
    text = gate.render_summary(t, 95.0, r, d, diff_threshold=90.0)
    assert "95.50%" in text  # total
    assert "96.25%" in text  # lines
    assert "91.00%" in text  # branches
    assert "83.33%" in text  # diff: (9 + 1) / (10 + 2)
    assert "- `src/a.py`: 7, 7->9" in text
    assert "3 changed files, 1 matched the report" in text
    assert "| Floor (`fail_under`) | 95 |" in text
    assert "**Floor check:** pass" in text


def test_render_summary_without_a_diff():
    t = gate.Totals(combined=95.5, lines=95.5, branches=None)
    r = gate.ratchet(95.5, 95.0, slack=0.5, precision=0)
    text = gate.render_summary(t, 95.0, r, None, diff_threshold=90.0)
    assert "not a pull request" in text
    assert "n/a" in text  # branch figure without branch data


def test_render_summary_with_no_measured_changed_lines():
    t = gate.Totals(combined=95.5, lines=95.5, branches=90.0)
    d = gate.DiffResult(0, 0, 0, 0, {}, {})
    r = gate.ratchet(95.5, 95.0, slack=0.5, precision=0)
    assert "no measured lines" in gate.render_summary(t, 95.0, r, d, diff_threshold=90.0)


@pytest.mark.parametrize(
    ("paths", "noun"),
    [
        (["hooks/a.py", "tests/x.py"], "2 changed <code>.py</code> files"),
        (["hooks/a.py"], "1 changed <code>.py</code> file"),
    ],
    ids=["plural", "singular"],
)
def test_render_summary_names_changed_python_files_the_report_does_not_list(paths, noun):
    t = gate.Totals(combined=95.5, lines=95.5, branches=90.0)
    d = gate.DiffResult(0, 0, 0, 0, {}, {}, changed_files=len(paths), matched_files=0)
    r = gate.ratchet(95.5, 95.0, slack=0.5, precision=0)
    text = gate.render_summary(t, 95.0, r, d, diff_threshold=90.0, unmeasured=paths)
    named = ", ".join(f"`{p}`" for p in paths)
    # GitHub renders the backticked paths only with a blank line after </summary>
    block = f"<details><summary>Not measured: {noun} the report does not list</summary>\n\n"
    assert f"{block}{named}\n\n</details>\n" in text


def test_render_summary_shows_not_gated_then_not_measured():
    t = gate.Totals(combined=95.5, lines=95.5, branches=90.0)
    d = gate.DiffResult(0, 0, 0, 0, {}, {}, changed_files=2, matched_files=0)
    r = gate.ratchet(95.5, 95.0, slack=0.5, precision=0)
    text = gate.render_summary(
        t, 95.0, r, d, diff_threshold=90.0, exempted=["src/pkg/_smoke.py"], unmeasured=["t.py"]
    )
    gated = text.index("Not gated (named in `[tool.coverage.run] omit`): `src/pkg/_smoke.py`")
    assert gated < text.index("Not measured: 1 changed")


@pytest.mark.parametrize("unmeasured", [None, []], ids=["none", "empty"])
def test_render_summary_has_no_unmeasured_block_when_nothing_is_unmeasured(unmeasured):
    t = gate.Totals(combined=95.5, lines=95.5, branches=90.0)
    d = gate.DiffResult(0, 0, 0, 0, {}, {})
    r = gate.ratchet(95.5, 95.0, slack=0.5, precision=0)
    text = gate.render_summary(t, 95.0, r, d, diff_threshold=90.0, unmeasured=unmeasured)
    assert "Not measured" not in text


# --- main -------------------------------------------------------------------------------------


def _write_inputs(tmp_path, *, floor=95, percent=95.2, run_omit=None, files=None):
    cov = _cov(
        files or {"src/pkg/a.py": _file([1, 2, 3, 4], [5])},
        totals={
            "percent_covered": percent,
            "percent_statements_covered": percent,
            "percent_branches_covered": 90.0,
        },
    )
    cov_path = tmp_path / "coverage.json"
    cov_path.write_text(json.dumps(cov))
    run = "" if run_omit is None else f"[tool.coverage.run]\nomit = {json.dumps(run_omit)}\n\n"
    pyproject = _pyproject(tmp_path, f"{run}[tool.coverage.report]\nfail_under = {floor}\n")
    return cov_path, pyproject


def _run(tmp_path, cov_path, pyproject, *extra):
    summary = tmp_path / "summary.md"
    rc = gate.main(
        [
            "--coverage-json",
            str(cov_path),
            "--pyproject",
            str(pyproject),
            "--summary",
            str(summary),
            *extra,
        ]
    )
    return rc, summary.read_text()


def test_main_push_event_runs_the_ratchet_only(tmp_path):
    cov_path, pyproject = _write_inputs(tmp_path)
    rc, text = _run(tmp_path, cov_path, pyproject)
    assert rc == 0
    assert "not a pull request" in text


def test_main_fails_the_ratchet(tmp_path):
    cov_path, pyproject = _write_inputs(tmp_path, floor=90, percent=95.2)
    rc, text = _run(tmp_path, cov_path, pyproject)
    assert rc == 1
    assert "fail_under = 95" in text


def test_main_fails_diff_coverage_under_threshold(tmp_path):
    cov_path, pyproject = _write_inputs(tmp_path)
    diff = tmp_path / "pr.diff"
    diff.write_text("--- a/src/pkg/a.py\n+++ b/src/pkg/a.py\n@@ -0,0 +4,2 @@\n+x\n+y\n")
    rc, text = _run(tmp_path, cov_path, pyproject, "--diff-file", str(diff))
    assert rc == 1  # 1 of 2 changed lines covered = 50%
    assert "50.00%" in text
    assert "- `src/pkg/a.py`: 5" in text
    assert "1/2 lines" in text


def _diff_for(path, lines):
    """A `git diff -U0` section adding one line at each of ``lines`` in ``path``."""
    hunks = "".join(f"@@ -0,0 +{n} @@\n+l{n}\n" for n in lines)
    return f"--- a/{path}\n+++ b/{path}\n{hunks}"


def _boundary_inputs(tmp_path, covered, missed):
    cov = _cov(
        {"src/pkg/a.py": _file(covered, missed)},
        branch=False,
        totals={"percent_covered": 95.2, "percent_statements_covered": 95.2},
    )
    cov_path = tmp_path / "coverage.json"
    cov_path.write_text(json.dumps(cov))
    pyproject = _pyproject(tmp_path, "[tool.coverage.report]\nfail_under = 95\n")
    diff = tmp_path / "pr.diff"
    diff.write_text(_diff_for("src/pkg/a.py", sorted(covered + missed)))
    return cov_path, pyproject, diff


def test_main_passes_diff_coverage_exactly_at_the_threshold(tmp_path):
    cov_path, pyproject, diff = _boundary_inputs(tmp_path, list(range(1, 10)), [10])
    rc, text = _run(tmp_path, cov_path, pyproject, "--diff-file", str(diff))
    assert rc == 0, text  # 9/10 = 90.00%
    assert "90.00% (9/10 lines" in text


def test_main_fails_diff_coverage_just_under_the_threshold(tmp_path):
    cov_path, pyproject, diff = _boundary_inputs(tmp_path, list(range(1, 9)), [9])
    rc, text = _run(tmp_path, cov_path, pyproject, "--diff-file", str(diff))
    assert rc == 1, text  # 8/9 = 88.89%
    assert "88.89% (8/9 lines" in text and "FAIL" in text


def test_main_passes_when_no_measured_lines_changed(tmp_path):
    cov_path, pyproject = _write_inputs(tmp_path)
    diff = tmp_path / "pr.diff"
    diff.write_text(_diff_for("README.md", [3]) + _diff_for("tests/x.py", [1, 2]))
    rc, text = _run(tmp_path, cov_path, pyproject, "--diff-file", str(diff))
    assert rc == 0, text
    assert "no measured lines changed" in text
    assert "2 changed files, 0 matched the report" in text


def test_main_names_changed_python_files_the_report_does_not_measure(tmp_path):
    cov_path, pyproject = _write_inputs(tmp_path)
    diff = tmp_path / "pr.diff"
    diff.write_text(
        _diff_for("src/pkg/a.py", [1])
        + _diff_for("README.md", [3])
        + _diff_for("tests/x.py", [1])
        + _diff_for("hooks/h.py", [2])
    )
    rc, text = _run(tmp_path, cov_path, pyproject, "--diff-file", str(diff))
    assert rc == 0, text
    block = text.split("Not measured: ")[1]
    # only .py files the report lacks: the measured a.py and the non-Python README stay out
    assert block.startswith("2 changed <code>.py</code> files")
    assert "`hooks/h.py`, `tests/x.py`" in block
    assert "`src/pkg/a.py`" not in block and "README" not in block


def test_main_push_run_has_no_unmeasured_block(tmp_path):
    cov_path, pyproject = _write_inputs(tmp_path)
    rc, text = _run(tmp_path, cov_path, pyproject)
    assert rc == 0, text
    assert "Not measured" not in text


def test_main_does_not_call_an_absolute_report_path_unmeasured(tmp_path):
    files = {str(tmp_path / "src/pkg/a.py"): _file([1], [])}
    cov_path, pyproject = _write_inputs(tmp_path, files=files)
    diff = tmp_path / "pr.diff"
    diff.write_text(_diff_for("src/pkg/a.py", [1]) + _diff_for("hooks/h.py", [1]))
    rc, text = _run(
        tmp_path, cov_path, pyproject, "--diff-file", str(diff), "--repo-root", str(tmp_path)
    )
    assert rc == 0, text
    block = text.split("Not measured: ")[1]
    assert block.startswith("1 changed <code>.py</code> file ")
    assert "`hooks/h.py`" in block and "`src/pkg/a.py`" not in block


def test_main_without_source_root_calls_a_literally_omitted_file_unmeasured(tmp_path):
    # the omit exemption is computed only for --source-root; otherwise the file is simply
    # one the report does not list
    cov_path, pyproject = _literal_omit_inputs(tmp_path)
    diff = tmp_path / "pr.diff"
    diff.write_text(_diff_for("src/pkg/_smoke.py", [1]))
    rc, text = _run(tmp_path, cov_path, pyproject, "--diff-file", str(diff))
    assert rc == 0, text
    assert _NOT_GATED not in text
    assert "`src/pkg/_smoke.py`" in text.split("Not measured: ")[1]


def test_main_fails_below_the_floor(tmp_path):
    cov_path, pyproject = _write_inputs(tmp_path, floor=96, percent=95.2)
    rc, text = _run(tmp_path, cov_path, pyproject)
    assert rc == 1
    assert "below the floor fail_under = 96" in text


def test_main_reports_a_missing_coverage_report(tmp_path):
    _, pyproject = _write_inputs(tmp_path)
    rc, text = _run(tmp_path, tmp_path / "absent.json", pyproject)
    assert rc == 2
    assert "**Could not run:**" in text and "absent.json" in text


def test_main_reports_a_malformed_coverage_report(tmp_path):
    _, pyproject = _write_inputs(tmp_path)
    bad = tmp_path / "bad.json"
    bad.write_text("{not json")
    rc, text = _run(tmp_path, bad, pyproject)
    assert rc == 2
    assert "**Could not run:**" in text and "bad.json" in text


def test_main_reports_a_missing_diff_file(tmp_path):
    cov_path, pyproject = _write_inputs(tmp_path)
    rc, text = _run(tmp_path, cov_path, pyproject, "--diff-file", str(tmp_path / "no.diff"))
    assert rc == 2
    assert "**Could not run:**" in text and "no.diff" in text


def test_main_reports_an_unparseable_diff_header(tmp_path):
    cov_path, pyproject = _write_inputs(tmp_path)
    diff = tmp_path / "pr.diff"
    diff.write_text("--- src/pkg/a.py\n+++ src/pkg/a.py\n@@ -0,0 +1 @@\n+x\n")
    rc, text = _run(tmp_path, cov_path, pyproject, "--diff-file", str(diff))
    assert rc == 2
    assert "header" in text


def _source_root_args(tmp_path, diff):
    _packages(tmp_path, "src/pkg")
    return (
        "--diff-file",
        str(diff),
        "--source-root",
        "src/pkg",
        "--repo-root",
        str(tmp_path),
    )


def test_main_refuses_a_changed_source_the_report_does_not_list(tmp_path):
    cov_path, pyproject = _write_inputs(tmp_path)
    diff = tmp_path / "pr.diff"
    diff.write_text(_diff_for("src/pkg/a.py", [1]) + _diff_for("src/pkg/new.py", [1, 2]))
    rc, text = _run(tmp_path, cov_path, pyproject, *_source_root_args(tmp_path, diff))
    assert rc == 2
    assert "src/pkg/new.py" in text and "coverage did not report" in text


def test_main_source_root_passes_when_every_changed_source_is_reported(tmp_path):
    cov_path, pyproject = _write_inputs(tmp_path)
    diff = tmp_path / "pr.diff"
    diff.write_text(_diff_for("src/pkg/a.py", [1, 2]) + _diff_for("tests/x.py", [1]))
    rc, text = _run(tmp_path, cov_path, pyproject, *_source_root_args(tmp_path, diff))
    assert rc == 0, text
    assert "2 changed files, 1 matched the report" in text


def test_main_source_root_refuses_a_glob_omit_in_the_coverage_config(tmp_path):
    cov_path, pyproject = _write_inputs(tmp_path, run_omit=["src/pkg/gen_*.py"])
    diff = tmp_path / "pr.diff"
    diff.write_text(_diff_for("src/pkg/a.py", [1]))
    rc, text = _run(tmp_path, cov_path, pyproject, *_source_root_args(tmp_path, diff))
    assert rc == 2
    assert "--source-root" in text and "omit" in text


_NOT_GATED = "Not gated (named in `[tool.coverage.run] omit`)"


def _literal_omit_inputs(tmp_path, **kwargs):
    _omitted_file(tmp_path)
    _omitted_file(tmp_path, "src/pkg/_probe.py")
    return _write_inputs(tmp_path, run_omit=["src/pkg/_smoke.py", "src/pkg/_probe.py"], **kwargs)


def test_main_source_root_passes_a_change_to_a_literally_omitted_file(tmp_path):
    cov_path, pyproject = _literal_omit_inputs(tmp_path)
    diff = tmp_path / "pr.diff"
    diff.write_text(_diff_for("src/pkg/a.py", [1, 2]) + _diff_for("src/pkg/_smoke.py", [1]))
    rc, text = _run(tmp_path, cov_path, pyproject, *_source_root_args(tmp_path, diff))
    assert rc == 0, text
    assert "2 changed files, 1 matched the report" in text
    # only the CHANGED omitted file is named: _probe.py is omitted but untouched
    assert f"{_NOT_GATED}: `src/pkg/_smoke.py`\n" in text
    # an exempted file is named once, as not gated, never also as not measured
    assert "Not measured" not in text


def test_main_names_no_exemption_when_no_omitted_file_changed(tmp_path):
    cov_path, pyproject = _literal_omit_inputs(tmp_path)
    diff = tmp_path / "pr.diff"
    diff.write_text(_diff_for("src/pkg/a.py", [1, 2]))
    rc, text = _run(tmp_path, cov_path, pyproject, *_source_root_args(tmp_path, diff))
    assert rc == 0, text
    assert _NOT_GATED not in text


def test_main_does_not_call_an_omitted_file_the_report_still_measures_not_gated(tmp_path):
    # a .coveragerc or --cov-config can override pyproject's omit: the file is then scored
    files = {"src/pkg/a.py": _file([1, 2, 3, 4], [5]), "src/pkg/_smoke.py": _file([], [1])}
    cov_path, pyproject = _literal_omit_inputs(tmp_path, files=files)
    diff = tmp_path / "pr.diff"
    diff.write_text(_diff_for("src/pkg/_smoke.py", [1]))
    rc, text = _run(tmp_path, cov_path, pyproject, *_source_root_args(tmp_path, diff))
    assert rc == 1, text
    assert _NOT_GATED not in text and "`src/pkg/_smoke.py`: 1" in text


def test_main_source_root_still_refuses_an_unreported_file_beside_a_literal_omit(tmp_path):
    cov_path, pyproject = _literal_omit_inputs(tmp_path)
    diff = tmp_path / "pr.diff"
    diff.write_text(_diff_for("src/pkg/_smoke.py", [1]) + _diff_for("src/pkg/new.py", [1]))
    rc, text = _run(tmp_path, cov_path, pyproject, *_source_root_args(tmp_path, diff))
    assert rc == 2
    unmatched = text.split("coverage did not report changed source files under")[1]
    assert "src/pkg/new.py" in unmatched and "_smoke.py" not in unmatched


def test_main_resolves_omit_entries_against_repo_root_not_the_pyproject_dir(tmp_path):
    repo, cfg = tmp_path / "repo", tmp_path / "cfg"
    _omitted_file(repo)
    cfg.mkdir()
    cov_path, pyproject = _write_inputs(cfg, run_omit=["src/pkg/_smoke.py"])
    diff = tmp_path / "pr.diff"
    diff.write_text(_diff_for("src/pkg/_smoke.py", [1]))
    rc, text = _run(cfg, cov_path, pyproject, *_source_root_args(repo, diff))
    assert rc == 0, text
    assert f"{_NOT_GATED}: `src/pkg/_smoke.py`" in text


def test_main_source_root_is_checked_on_a_push_run_too(tmp_path):
    # no --base / --diff-file: the config check still runs, and so does the root check
    cov_path, pyproject = _write_inputs(tmp_path)
    pyproject.write_text("[tool.coverage.report]\nfail_under = 95\nskip_empty = true\n")
    _packages(tmp_path, "src/pkg")
    rc, text = _run(
        tmp_path, cov_path, pyproject, "--source-root", "src/pkg", "--repo-root", str(tmp_path)
    )
    assert rc == 2
    assert "skip_empty" in text


def _two_roots(tmp_path, diff):
    _packages(tmp_path, "pkg_a", "pkg_b")
    return (
        "--diff-file",
        str(diff),
        "--source-root",
        "pkg_a",
        "--source-root",
        "pkg_b",
        "--repo-root",
        str(tmp_path),
    )


def _two_root_inputs(tmp_path):
    cov = _cov(
        {"pkg_a/x.py": _file([1, 2], []), "pkg_b/y.py": _file([1], [])},
        totals={"percent_covered": 95.2, "percent_statements_covered": 95.2},
    )
    cov_path = tmp_path / "coverage.json"
    cov_path.write_text(json.dumps(cov))
    return cov_path, _pyproject(tmp_path, "[tool.coverage.report]\nfail_under = 95\n")


def test_main_checks_every_repeated_source_root(tmp_path):
    cov_path, pyproject = _two_root_inputs(tmp_path)
    diff = tmp_path / "pr.diff"
    # the unreported module sits under the FIRST root: a flag that kept only its last value
    # would check pkg_b alone and miss it
    diff.write_text(_diff_for("pkg_a/new.py", [1]) + _diff_for("pkg_b/y.py", [1]))
    rc, text = _run(tmp_path, cov_path, pyproject, *_two_roots(tmp_path, diff))
    assert rc == 2, text
    assert "pkg_a/new.py" in text and "pkg_a, pkg_b" in text


def test_main_exempts_a_literal_omit_under_any_repeated_source_root(tmp_path):
    cov_path, pyproject = _two_root_inputs(tmp_path)
    _omitted_file(tmp_path, "pkg_b/_smoke.py")
    pyproject.write_text(
        '[tool.coverage.run]\nomit = ["pkg_b/_smoke.py"]\n\n'
        "[tool.coverage.report]\nfail_under = 95\n"
    )
    diff = tmp_path / "pr.diff"
    diff.write_text(_diff_for("pkg_a/x.py", [1]) + _diff_for("pkg_b/_smoke.py", [1]))
    rc, text = _run(tmp_path, cov_path, pyproject, *_two_roots(tmp_path, diff))
    assert rc == 0, text
    assert f"{_NOT_GATED}: `pkg_b/_smoke.py`" in text


def test_main_checks_the_last_repeated_source_root_too(tmp_path):
    cov_path, pyproject = _two_root_inputs(tmp_path)
    diff = tmp_path / "pr.diff"
    # under the SECOND root: a loop that stopped after the first root would miss it
    diff.write_text(_diff_for("pkg_a/x.py", [1]) + _diff_for("pkg_b/new.py", [1]))
    rc, text = _run(tmp_path, cov_path, pyproject, *_two_roots(tmp_path, diff))
    assert rc == 2, text
    assert "pkg_b/new.py" in text


def test_main_passes_when_every_root_is_reported(tmp_path):
    cov_path, pyproject = _two_root_inputs(tmp_path)
    diff = tmp_path / "pr.diff"
    diff.write_text(_diff_for("pkg_a/x.py", [1, 2]) + _diff_for("pkg_b/y.py", [1]))
    rc, text = _run(tmp_path, cov_path, pyproject, *_two_roots(tmp_path, diff))
    assert rc == 0, text
    assert "2 changed files, 2 matched the report" in text


def test_main_names_python_outside_every_source_root_as_not_measured(tmp_path):
    cov_path, pyproject = _two_root_inputs(tmp_path)
    diff = tmp_path / "pr.diff"
    diff.write_text(
        _diff_for("pkg_a/x.py", [1])
        + _diff_for("pkg_b/y.py", [1])
        + _diff_for("tests/t.py", [1])
        + _diff_for("scripts/s.py", [1])
    )
    rc, text = _run(tmp_path, cov_path, pyproject, *_two_roots(tmp_path, diff))
    assert rc == 0, text
    block = text.split("Not measured: ")[1]
    assert "`scripts/s.py`, `tests/t.py`" in block
    assert "pkg_a/x.py" not in block and "pkg_b/y.py" not in block


def test_main_push_run_refuses_any_missing_repeated_root(tmp_path):
    cov_path, pyproject = _write_inputs(tmp_path)
    _packages(tmp_path, "src/pkg")
    rc, text = _run(
        tmp_path,
        cov_path,
        pyproject,
        # the missing root comes first: a flag that kept only its last value would miss it
        "--source-root",
        "src/nope",
        "--source-root",
        "src/pkg",
        "--repo-root",
        str(tmp_path),
    )
    assert rc == 2
    assert "--source-root src/nope" in text


def test_main_push_run_refuses_a_missing_last_root(tmp_path):
    cov_path, pyproject = _write_inputs(tmp_path)
    _packages(tmp_path, "src/pkg")
    rc, text = _run(
        tmp_path,
        cov_path,
        pyproject,
        # the missing root comes last: a check of the first root alone would miss it
        "--source-root",
        "src/pkg",
        "--source-root",
        "src/nope",
        "--repo-root",
        str(tmp_path),
    )
    assert rc == 2
    assert "--source-root src/nope" in text


def test_main_push_run_refuses_a_missing_source_root(tmp_path):
    cov_path, pyproject = _write_inputs(tmp_path)
    rc, text = _run(
        tmp_path, cov_path, pyproject, "--source-root", "src/nope", "--repo-root", str(tmp_path)
    )
    assert rc == 2
    assert "--source-root src/nope" in text


def test_main_names_every_cause_when_a_source_is_unreported(tmp_path, capsys):
    cov_path, pyproject = _write_inputs(tmp_path)
    diff = tmp_path / "pr.diff"
    diff.write_text(_diff_for("src/pkg/ns/new.py", [1]))
    rc, text = _run(tmp_path, cov_path, pyproject, *_source_root_args(tmp_path, diff))
    assert rc == 2
    assert "src/pkg/ns/new.py" in text
    # neutral: the report's paths, a file name coverage skips, or an unincluded namespace dir
    assert "coverage did not report" in text
    assert "path mismatch" in text
    assert "name coverage skips" in text
    assert "include_namespace_packages" in text
    assert "::error::" in capsys.readouterr().out


def test_main_writes_an_error_annotation_for_every_input_error(tmp_path, capsys):
    _, pyproject = _write_inputs(tmp_path)
    rc, _ = _run(tmp_path, tmp_path / "absent.json", pyproject)
    assert rc == 2
    out = capsys.readouterr().out
    assert "::error::coverage gates could not run:" in out and "absent.json" in out


def test_main_refuses_both_base_and_diff_file(tmp_path):
    cov_path, pyproject = _write_inputs(tmp_path)
    with pytest.raises(SystemExit):
        gate.main(
            [
                "--coverage-json",
                str(cov_path),
                "--pyproject",
                str(pyproject),
                "--base",
                "abc",
                "--diff-file",
                "x",
            ]
        )


def test_main_without_summary_path_prints(tmp_path, capsys):
    cov_path, pyproject = _write_inputs(tmp_path)
    rc = gate.main(["--coverage-json", str(cov_path), "--pyproject", str(pyproject)])
    assert rc == 0
    assert "### Coverage gates" in capsys.readouterr().out


def test_script_runs_as_a_program(tmp_path):
    cov_path, pyproject = _write_inputs(tmp_path)
    proc = subprocess.run(
        [
            sys.executable,
            str(_SCRIPT),
            "--coverage-json",
            str(cov_path),
            "--pyproject",
            str(pyproject),
        ],
        capture_output=True,
        text=True,
    )
    assert proc.returncode == 0, proc.stderr
    assert "### Coverage gates" in proc.stdout


# --- --no-ratchet -----------------------------------------------------------------------------

_NOT_CHECKED_ROW = "| Floor (`fail_under`) | not checked |"
_SKIPPED_LINE = "**Floor check:** skipped — a line-only (testmon) report"


def _line_only_inputs(tmp_path, pyproject_body, *, files=None):
    """A line-only report (no branch data) and a pyproject holding ``pyproject_body``."""
    cov = _cov(
        files or {"src/pkg/a.py": _file([1, 2, 3, 4], [5])},
        branch=False,
        totals={"percent_covered": 80.0, "percent_statements_covered": 80.0},
    )
    cov_path = tmp_path / "coverage.json"
    cov_path.write_text(json.dumps(cov))
    return cov_path, _pyproject(tmp_path, pyproject_body)


def test_no_ratchet_skips_a_missing_fail_under(tmp_path):
    cov_path, pyproject = _line_only_inputs(tmp_path, "[tool.coverage.run]\nbranch = false\n")
    rc, text = _run(tmp_path, cov_path, pyproject, "--no-ratchet")
    assert rc == 0, text
    assert _NOT_CHECKED_ROW in text
    assert _SKIPPED_LINE in text


def test_without_no_ratchet_a_missing_fail_under_is_still_an_input_error(tmp_path):
    cov_path, pyproject = _line_only_inputs(tmp_path, "[tool.coverage.run]\nbranch = false\n")
    rc, text = _run(tmp_path, cov_path, pyproject)
    assert rc == 2, text
    assert "has no [tool.coverage.report] fail_under to ratchet" in text


def test_no_ratchet_passes_a_total_far_above_the_floor(tmp_path):
    cov_path, pyproject = _write_inputs(tmp_path, floor=50, percent=95.5)
    rc, text = _run(tmp_path, cov_path, pyproject, "--no-ratchet")
    assert rc == 0, text
    (tmp_path / "plain").mkdir()
    rc, text = _run(tmp_path / "plain", cov_path, pyproject)
    assert rc == 1, text
    assert "more than 0.5 points above" in text


def test_no_ratchet_passes_a_total_below_the_floor(tmp_path):
    cov_path, pyproject = _write_inputs(tmp_path, floor=90, percent=66.67)
    rc, text = _run(tmp_path, cov_path, pyproject, "--no-ratchet")
    assert rc == 0, text
    (tmp_path / "plain").mkdir()
    rc, text = _run(tmp_path / "plain", cov_path, pyproject)
    assert rc == 1, text
    assert "below the floor" in text


def test_no_ratchet_keeps_diff_coverage(tmp_path):
    cov_path, pyproject = _write_inputs(tmp_path, files={"src/pkg/a.py": _file([1], [2, 3, 4])})
    diff = tmp_path / "pr.diff"
    diff.write_text(_diff_for("src/pkg/a.py", [1, 2, 3, 4]))
    rc, text = _run(tmp_path, cov_path, pyproject, "--no-ratchet", "--diff-file", str(diff))
    assert rc == 1, text
    assert "25.00% (1/4 lines, 0/0 branches; needs 90%) FAIL" in text
    assert _SKIPPED_LINE in text


def test_render_summary_without_floor_or_ratchet():
    t = gate.Totals(combined=80.0, lines=80.0, branches=None)
    text = gate.render_summary(t, None, None, None, diff_threshold=90.0)
    assert _NOT_CHECKED_ROW in text
    assert (
        "**Floor check:** skipped — a line-only (testmon) report; the floor is checked on full "
        "runs" in text
    )
    assert "pass —" not in text and "FAIL —" not in text


def test_no_ratchet_still_runs_the_source_root_checks(tmp_path):
    _packages(tmp_path, "src/pkg")
    cov_path, pyproject = _line_only_inputs(
        tmp_path, '[tool.coverage.report]\nomit = ["src/pkg/gen.py"]\n'
    )
    rc, text = _run(
        tmp_path,
        cov_path,
        pyproject,
        "--no-ratchet",
        "--source-root",
        "src/pkg",
        "--repo-root",
        str(tmp_path),
    )
    assert rc == 2, text
    assert "--source-root cannot vouch" in text


def test_no_ratchet_still_refuses_an_unreadable_pyproject(tmp_path):
    cov_path, _ = _line_only_inputs(tmp_path, "")
    rc, text = _run(tmp_path, cov_path, tmp_path / "absent.toml", "--no-ratchet")
    assert rc == 2, text
    assert "cannot read" in text


def test_no_ratchet_ignores_a_malformed_fail_under(tmp_path):
    cov_path, pyproject = _line_only_inputs(
        tmp_path, '[tool.coverage.report]\nfail_under = "high"\n'
    )
    rc, text = _run(tmp_path, cov_path, pyproject, "--no-ratchet")
    assert rc == 0, text
    assert _NOT_CHECKED_ROW in text
    (tmp_path / "plain").mkdir()
    rc, text = _run(tmp_path / "plain", cov_path, pyproject)
    assert rc == 2, text
    assert "fail_under must be a number" in text


def test_no_ratchet_still_refuses_malformed_toml(tmp_path):
    cov_path, pyproject = _line_only_inputs(tmp_path, "[tool.coverage")
    rc, text = _run(tmp_path, cov_path, pyproject, "--no-ratchet")
    assert rc == 2, text
    assert "cannot read" in text
