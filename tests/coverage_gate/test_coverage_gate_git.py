"""``.github/scripts/coverage_gate.py`` against real git and a report coverage.py really wrote.

Every git call runs with the host's git config masked (``GIT_CONFIG_GLOBAL`` = an empty or
test-owned file, ``GIT_CONFIG_NOSYSTEM``, a pinned author and committer), so a host's
``diff.noprefix``, ``commit.gpgsign``, hooks or templates cannot change what the gate sees.
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent))

from _script_loader import load_script  # noqa: E402

_REPO = Path(__file__).resolve().parents[2]
gate = load_script("_ci_coverage_gate", _REPO / ".github" / "scripts" / "coverage_gate.py")

_IDENTITY = {
    "GIT_AUTHOR_NAME": "t",
    "GIT_AUTHOR_EMAIL": "t@example.invalid",
    "GIT_COMMITTER_NAME": "t",
    "GIT_COMMITTER_EMAIL": "t@example.invalid",
}


@pytest.fixture
def git_env(monkeypatch, tmp_path):
    """Mask host git config for this test and every git the gate spawns; return a config file
    the test may write to (it IS the global config).

    Every inherited ``GIT_*`` variable is cleared first: under a git hook ``GIT_DIR``,
    ``GIT_INDEX_FILE`` and ``GIT_WORK_TREE`` point at the outer repo and outrank ``-C``, and
    ``GIT_CONFIG_COUNT`` / ``GIT_CONFIG_PARAMETERS`` inject config after the global file.
    """
    for key in [k for k in os.environ if k.startswith("GIT_")]:
        monkeypatch.delenv(key)
    config = tmp_path / "gitconfig"
    config.write_text("")
    monkeypatch.setenv("GIT_CONFIG_GLOBAL", str(config))
    monkeypatch.setenv("GIT_CONFIG_NOSYSTEM", "1")
    for key, value in _IDENTITY.items():
        monkeypatch.setenv(key, value)
    return config


def _git(repo, *args):
    subprocess.run(
        ["git", "-C", str(repo), "-c", "commit.gpgsign=false", *args],
        check=True,
        capture_output=True,
    )


def _commit(repo, message):
    _git(repo, "add", "-A")
    _git(repo, "commit", "-q", "--no-verify", "-m", message)


def _init(repo):
    repo.mkdir(parents=True, exist_ok=True)
    _git(repo, "init", "-q", "-b", "main")


def _write(repo, rel, text):
    path = repo / rel
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)


def _cov(files):
    return {
        "meta": {"branch_coverage": True},
        "files": files,
        "totals": {
            "percent_covered": 95.2,
            "percent_statements_covered": 95.2,
            "percent_branches_covered": 90.0,
        },
    }


def _run_gate(tmp_path, repo, cov, *extra, fail_under=95, base="base"):
    """Run the gate on ``cov`` against ``repo``; ``fail_under=None`` writes a pyproject whose
    ``[tool.coverage.report]`` has no ``fail_under``."""
    cov_path = tmp_path / "coverage.json"
    cov_path.write_text(json.dumps(cov))
    pyproject = tmp_path / "pyproject.toml"
    floor_line = "" if fail_under is None else f"fail_under = {fail_under}\n"
    pyproject.write_text(f"[tool.coverage.report]\n{floor_line}")
    summary = tmp_path / "summary.md"
    rc = gate.main(
        [
            "--coverage-json",
            str(cov_path),
            "--pyproject",
            str(pyproject),
            "--summary",
            str(summary),
            "--base",
            base,
            "--repo-root",
            str(repo),
            *extra,
        ]
    )
    return rc, summary.read_text()


def test_a_pr_merge_ref_is_diffed_against_its_first_parent(git_env, tmp_path):
    """CI checks out the PR's merge commit; `--base HEAD^1` scores the PR's lines only, while
    the event's base sha, stale once the base branch moves, would score the base's new lines."""
    repo = tmp_path / "repo"
    _init(repo)
    _write(repo, "src/pkg/a.py", "a = 1\n")
    _write(repo, "src/pkg/b.py", "x = 1\n")
    _commit(repo, "fork point")
    _git(repo, "branch", "stale-base-sha")  # what pull_request.base.sha still names
    _git(repo, "checkout", "-q", "-b", "feature")
    _write(repo, "src/pkg/a.py", "a = 1\nb = 2\n")
    _commit(repo, "the PR's change")
    _git(repo, "checkout", "-q", "main")
    _write(repo, "src/pkg/b.py", "x = 1\ny = 2\nz = 3\n")
    _commit(repo, "the base branch moves on after the PR opened")
    _git(repo, "merge", "-q", "--no-ff", "--no-edit", "feature")  # HEAD = the merge ref
    cov = _cov({"src/pkg/a.py": _line_entry([1, 2], []), "src/pkg/b.py": _line_entry([1], [2, 3])})
    rc, text = _run_gate(tmp_path, repo, cov, base="HEAD^1")
    assert rc == 0, text
    assert "100.00% (1/1 lines" in text
    assert "1 changed files, 1 matched the report" in text
    assert "b.py" not in text
    # the stale sha pulls the base branch's own lines into the PR's score
    (tmp_path / "stale").mkdir()
    rc, text = _run_gate(tmp_path / "stale", repo, cov, base="stale-base-sha")
    assert rc == 1, text
    assert "- `src/pkg/b.py`: 2, 3" in text
    assert "2 changed files, 2 matched the report" in text


def _line_entry(executed, missing):
    return {
        "executed_lines": executed,
        "missing_lines": missing,
        "executed_branches": [],
        "missing_branches": [],
    }


def test_diffs_against_the_merge_base_not_the_base_tip(git_env, tmp_path):
    repo = tmp_path / "repo"
    _init(repo)
    _write(repo, "src/pkg/a.py", "a = 1\n")
    _write(repo, "src/pkg/b.py", "x = 1\ny = 2\nz = 3\n")
    _commit(repo, "fork point")
    _git(repo, "branch", "base")
    # the feature side adds two lines to a.py
    _write(repo, "src/pkg/a.py", "a = 1\nb = 2\nc = 3\n")
    _commit(repo, "feature")
    # the base side moves on: it drops b.py's last line, which a two-dot diff would report as
    # the feature "adding" it
    _git(repo, "checkout", "-q", "base")
    _write(repo, "src/pkg/b.py", "x = 1\ny = 2\n")
    _commit(repo, "base moves on")
    _git(repo, "checkout", "-q", "main")
    cov = _cov({"src/pkg/a.py": _line_entry([1, 2], [3]), "src/pkg/b.py": _line_entry([1, 2], [3])})
    rc, text = _run_gate(tmp_path, repo, cov)
    assert rc == 1, text  # a.py: line 2 covered, line 3 missed
    assert "- `src/pkg/a.py`: 3" in text
    assert "1/2 lines" in text
    assert "b.py" not in text
    assert "1 changed files, 1 matched the report" in text


def test_a_host_diff_noprefix_does_not_hide_the_diff(git_env, tmp_path):
    git_env.write_text("[diff]\n\tnoprefix = true\n\tmnemonicPrefix = true\n")
    repo = tmp_path / "repo"
    _init(repo)
    _write(repo, "src/pkg/a.py", "a = 1\n")
    _commit(repo, "base")
    _git(repo, "branch", "base")
    _write(repo, "src/pkg/a.py", "a = 1\nb = 2\n")
    _commit(repo, "change")
    rc, text = _run_gate(tmp_path, repo, _cov({"src/pkg/a.py": _line_entry([1], [2])}))
    assert rc == 1, text
    assert "- `src/pkg/a.py`: 2" in text


def test_a_rename_with_one_edit_scores_only_the_edited_line(git_env, tmp_path):
    # A host that turned rename detection off must not make the whole moved body "added".
    git_env.write_text("[diff]\n\trenames = false\n")
    repo = tmp_path / "repo"
    _init(repo)
    body = "".join(f"v{n} = {n}\n" for n in range(1, 21))
    _write(repo, "src/pkg/old.py", body)
    _commit(repo, "base")
    _git(repo, "branch", "base")
    _git(repo, "mv", "src/pkg/old.py", "src/pkg/new.py")
    _write(repo, "src/pkg/new.py", body.replace("v5 = 5\n", "v5 = 55\n"))
    _commit(repo, "rename")
    cov = _cov({"src/pkg/new.py": _line_entry([n for n in range(1, 21) if n != 7], [7])})
    rc, text = _run_gate(tmp_path, repo, cov)
    assert rc == 0, text  # only line 5 changed, and it ran
    assert "100.00% (1/1 lines" in text


def test_a_deleted_file_is_not_scored(git_env, tmp_path):
    repo = tmp_path / "repo"
    _init(repo)
    _write(repo, "src/pkg/a.py", "a = 1\n")
    _write(repo, "src/pkg/gone.py", "g = 1\nh = 2\n")
    _commit(repo, "base")
    _git(repo, "branch", "base")
    _git(repo, "rm", "-q", "src/pkg/gone.py")
    _write(repo, "src/pkg/a.py", "a = 1\nb = 2\n")
    _commit(repo, "delete")
    cov = _cov({"src/pkg/a.py": _line_entry([1, 2], [])})
    rc, text = _run_gate(tmp_path, repo, cov, "--source-root", "src/pkg")
    assert rc == 0, text
    assert "gone.py" not in text
    assert "1 changed files, 1 matched the report" in text


def test_a_host_inter_hunk_context_does_not_score_unchanged_lines(git_env, tmp_path):
    # diff.interHunkContext fuses the two -U0 hunks below into one carrying lines 3-5 as context
    git_env.write_text("[diff]\n\tinterHunkContext = 5\n")
    repo = tmp_path / "repo"
    _init(repo)
    _write(repo, "src/pkg/a.py", "".join(f"v{n} = {n}\n" for n in range(1, 11)))
    _commit(repo, "base")
    _git(repo, "branch", "base")
    _write(
        repo,
        "src/pkg/a.py",
        "".join(f"v{n} = {n * 10 if n in (2, 6) else n}\n" for n in range(1, 11)),
    )
    _commit(repo, "edit lines 2 and 6")
    # lines 3-5 never ran: scoring them would fail the gate on lines the PR did not touch
    cov = _cov({"src/pkg/a.py": _line_entry([1, 2, 6, 7, 8, 9, 10], [3, 4, 5])})
    rc, text = _run_gate(tmp_path, repo, cov)
    assert rc == 0, text
    assert "100.00% (2/2 lines" in text


def test_a_path_with_a_space_matches_the_report(git_env, tmp_path):
    repo = tmp_path / "repo"
    _init(repo)
    _write(repo, "src/pkg/sp ace.py", "a = 1\n")
    _commit(repo, "base")
    _git(repo, "branch", "base")
    _write(repo, "src/pkg/sp ace.py", "a = 1\nb = 2\n")
    _commit(repo, "change")
    rc, text = _run_gate(tmp_path, repo, _cov({"src/pkg/sp ace.py": _line_entry([1], [2])}))
    assert rc == 1, text
    assert "- `src/pkg/sp ace.py`: 2" in text
    assert "1 changed files, 1 matched the report" in text


@pytest.fixture
def outer_hook_env(monkeypatch, tmp_path):
    """What a git hook exports: variables that aim git at an outer repository."""
    outer = tmp_path / "outer"
    outer.mkdir()
    monkeypatch.setenv("GIT_DIR", str(outer / ".git"))
    monkeypatch.setenv("GIT_WORK_TREE", str(outer))
    monkeypatch.setenv("GIT_INDEX_FILE", str(outer / "index"))
    monkeypatch.setenv("GIT_CONFIG_COUNT", "1")
    monkeypatch.setenv("GIT_CONFIG_KEY_0", "diff.noprefix")
    monkeypatch.setenv("GIT_CONFIG_VALUE_0", "true")
    return outer


def test_git_env_clears_repo_redirecting_variables(outer_hook_env, git_env, tmp_path):
    for key in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_CONFIG_COUNT"):
        assert key not in os.environ, key
    repo = tmp_path / "repo"
    _init(repo)
    _write(repo, "src/pkg/a.py", "a = 1\n")
    _commit(repo, "base")
    _git(repo, "branch", "base")
    _write(repo, "src/pkg/a.py", "a = 1\nb = 2\n")
    _commit(repo, "change")
    rc, text = _run_gate(tmp_path, repo, _cov({"src/pkg/a.py": _line_entry([1, 2], [])}))
    assert rc == 0, text
    assert not (outer_hook_env / ".git").exists() and not (outer_hook_env / "index").exists()


def test_base_head1_refuses_a_head_that_is_not_a_merge_commit(git_env, tmp_path, capsys):
    """With a non-merge HEAD (e.g. a checkout of the PR head sha), HEAD^1 is the PR's previous
    commit: the gate would score only the last commit, so it refuses instead."""
    repo = tmp_path / "repo"
    _init(repo)
    _write(repo, "src/pkg/a.py", "a = 1\n")
    _commit(repo, "base")
    _write(repo, "src/pkg/a.py", "a = 1\nb = 2\nc = 3\n")  # uncovered, in an earlier commit
    _commit(repo, "the PR's real change")
    _write(repo, "README.md", "docs\n")
    _commit(repo, "the PR's last commit")
    cov = _cov({"src/pkg/a.py": _line_entry([1], [2, 3])})
    rc, text = _run_gate(tmp_path, repo, cov, base="HEAD^1")
    assert rc == 2, text
    assert "merge commit" in text and "Diff scope" not in text
    assert "::error::" in capsys.readouterr().out


def test_a_git_failure_is_an_input_error(git_env, tmp_path):
    repo = tmp_path / "not-a-repo"
    repo.mkdir()
    rc, text = _run_gate(tmp_path, repo, _cov({}))
    assert rc == 2
    assert "git diff base...HEAD failed" in text


# --- end to end with a report coverage.py wrote -----------------------------------------------

_BASE_MOD = "def f(x):\n    return x\n"
_FEATURE_MOD = _BASE_MOD + "\n\ndef g(x):\n    if x:\n        return 1\n    return 2\n"


def _child_env(repo):
    """The parent env (child envs are built as ``{**os.environ, ...}``) minus the
    outer pytest-cov run's COVERAGE_* variables, so the child records only its own run."""
    env = {k: v for k, v in os.environ.items() if not k.startswith("COVERAGE")}
    env.update(PYTHONPATH=str(repo / "src"), CUDA_VISIBLE_DEVICES="")
    return env


def _real_report(repo, tmp_path, driver, *, branch=True):
    """Run ``driver`` (written to an uncommitted ``drive.py``) under real coverage.py with
    ``--branch --source=pkg`` and return the JSON report's path. ``branch=False`` drops
    ``--branch``, so the report is line-only. coverage.py also reads
    ``repo/pyproject.toml``'s ``[tool.coverage.*]`` when the test writes one."""
    (repo / "drive.py").write_text(driver)
    env = _child_env(repo)
    data = repo / ".coverage-e2e"
    run = [
        sys.executable,
        "-m",
        "coverage",
        "run",
        *(["--branch"] if branch else []),
        "--source=pkg",
    ]
    subprocess.run(
        [*run, f"--data-file={data}", "drive.py"],
        cwd=repo,
        env=env,
        check=True,
        capture_output=True,
    )
    report = tmp_path / "coverage.json"
    subprocess.run(
        [sys.executable, "-m", "coverage", "json", f"--data-file={data}", "-o", str(report)],
        cwd=repo,
        env=env,
        check=True,
        capture_output=True,
    )
    return report


@pytest.mark.parametrize("namespace_packages", [True, False], ids=["included", "not-included"])
def test_end_to_end_a_changed_untested_namespace_module_fails(
    git_env, tmp_path, namespace_packages
):
    """A module in a directory without ``__init__.py`` ships (setuptools finds namespace
    packages) and must be scored: with ``include_namespace_packages`` the report lists it and
    the gate fails on its untested lines; without it the report omits it and the gate exits 2."""
    repo = tmp_path / "repo"
    _init(repo)
    flag = "true" if namespace_packages else "false"
    _write(
        repo,
        "pyproject.toml",
        "[tool.coverage.report]\nfail_under = 0\n" f"include_namespace_packages = {flag}\n",
    )
    _write(repo, "src/pkg/__init__.py", "")
    _write(repo, "src/pkg/mod.py", _BASE_MOD)
    _commit(repo, "base")
    _git(repo, "branch", "base")
    _write(repo, "src/pkg/ns/new.py", "def n():\n    return 1\n")
    _commit(repo, "feature: an untested module in a namespace dir")
    report = _real_report(repo, tmp_path, "from pkg.mod import f\nf(1)\n")
    assert ("src/pkg/ns/new.py" in json.loads(report.read_text())["files"]) is namespace_packages
    summary = tmp_path / "summary.md"
    args = ["--coverage-json", str(report), "--pyproject", str(repo / "pyproject.toml")]
    args += ["--summary", str(summary), "--base", "base", "--repo-root", str(repo)]
    rc = gate.main([*args, "--source-root", "src/pkg", "--ratchet-slack", "100"])
    text = summary.read_text()
    if namespace_packages:
        assert rc == 1, text
        assert "- `src/pkg/ns/new.py`: 1, 2" in text
    else:
        assert rc == 2, text
        assert "src/pkg/ns/new.py" in text and "coverage did not report" in text
        assert "include_namespace_packages" in text


def test_end_to_end_with_a_real_branch_coverage_report(git_env, tmp_path):
    repo = tmp_path / "repo"
    _init(repo)
    _write(repo, "src/pkg/__init__.py", "")
    _write(repo, "src/pkg/mod.py", _BASE_MOD)
    # The premise --source-root's exit 2 rests on: with source= and no omit/skip_empty, a module
    # nothing imports and a comment-only module are both still listed in the report.
    _write(repo, "src/pkg/unused.py", "def h():\n    return 3\n")
    _write(repo, "src/pkg/notes.py", "# only a comment\n")
    _commit(repo, "base")
    _git(repo, "branch", "base")
    _write(repo, "src/pkg/mod.py", _FEATURE_MOD)
    _commit(repo, "feature: g with one untested branch")
    # The driver lives outside the source package and is never committed.
    report = _real_report(repo, tmp_path, "from pkg.mod import f, g\nf(1)\ng(True)\n")
    cov = json.loads(report.read_text())
    assert "src/pkg/mod.py" in cov["files"]  # the key form CI's report uses
    assert "src/pkg/unused.py" in cov["files"] and "src/pkg/notes.py" in cov["files"]
    summary = tmp_path / "summary.md"
    pyproject = tmp_path / "pyproject.toml"
    pyproject.write_text("[tool.coverage.report]\nfail_under = 0\n")
    rc = gate.main(
        [
            "--coverage-json",
            str(report),
            "--pyproject",
            str(pyproject),
            "--summary",
            str(summary),
            "--base",
            "base",
            "--repo-root",
            str(repo),
            "--source-root",
            "src/pkg",
            "--ratchet-slack",
            "100",
        ]
    )
    text = summary.read_text()
    # g's lines 5-8: def/if/return 1 ran, `return 2` (8) did not; arc 6->8 never taken
    assert rc == 1, text
    assert "- `src/pkg/mod.py`: 8, 6->8" in text
    assert "3/4 lines, 1/2 branches" in text
    assert "66.67%" in text


def test_end_to_end_no_ratchet_on_a_line_only_report(git_env, tmp_path):
    """A line-only report on a PR merge ref, with no ``fail_under`` anywhere: ``--no-ratchet``
    scores the changed statements alone and skips the floor."""
    repo = tmp_path / "repo"
    _init(repo)
    _write(repo, "src/pkg/__init__.py", "")
    _write(repo, "src/pkg/mod.py", _BASE_MOD)
    _commit(repo, "fork point")
    _git(repo, "checkout", "-q", "-b", "feature")
    _write(repo, "src/pkg/mod.py", _FEATURE_MOD)
    _commit(repo, "feature: g")
    _git(repo, "checkout", "-q", "main")
    _git(repo, "merge", "-q", "--no-ff", "--no-edit", "feature")  # HEAD = the merge ref
    report = _real_report(
        repo, tmp_path, "from pkg.mod import f, g\nf(1)\ng(True)\ng(False)\n", branch=False
    )
    cov = json.loads(report.read_text())
    assert not cov["meta"]["branch_coverage"]
    rc, text = _run_gate(tmp_path, repo, cov, "--no-ratchet", base="HEAD^1", fail_under=None)
    assert rc == 0, text
    assert "100.00% (4/4 lines, 0/0 branches; needs 90%) pass" in text
    assert "| Floor (`fail_under`) | not checked |" in text
