#!/usr/bin/env bash
# check-python-test-additive.sh: a caller of python-test.yml that sets neither
# native-package nor native-module runs the baseline steps unchanged. Compares the
# workflow at the pre-change baseline commit with the working copy:
#   (1) old inputs unchanged; the only new inputs are native-package and
#       native-module, both type string, default ''
#   (2) the new steps, minus those gated on inputs.native-*, equal the old steps
#       pairwise, apart from the two self-hosted predicates moved to
#       runner.environment and the one NATIVE_PACKAGE line (and env key) in
#       `uv sync (locked)`
#   (3) the gated steps sit where they belong, each with its gate
#   (4) the job id, job env, runs-on and timeout-minutes are unchanged, and so is
#       every workflow-level key other than jobs and on.workflow_call.inputs
# The next change to python-test.yml rebaselines BASELINE to its own pre-change
# commit, or retires this check.
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

BASELINE=4edfdf8
WORKFLOW=.github/workflows/python-test.yml

if ! git -C "$REPO_DIR" cat-file -e "$BASELINE^{commit}" 2>/dev/null; then
  echo "baseline commit $BASELINE is not in this clone: run git fetch origin" >&2
  exit 1
fi

old=$(mktemp)
trap 'rm -f "$old"' EXIT
git -C "$REPO_DIR" show "$BASELINE:$WORKFLOW" >"$old" || exit 1

uvx --from pyyaml==6.0.2 python - "$old" "$REPO_DIR/$WORKFLOW" "$REPO_DIR/.github/workflows/rust-pyo3.yml" <<'PY' || exit 1
import sys

import yaml

old_path, new_path, rust_path = sys.argv[1:4]


failures = []


def fail(n, msg):
    failures.append(f"({n}) {msg}")


def without(d, *keys):
    """The mapping d minus the given keys."""
    return {k: v for k, v in d.items() if k not in keys}


def label(s):
    """A step's name, or its uses when it has none."""
    return s.get("name", s.get("uses"))


def load(path):
    """The parsed file, or None when it is missing."""
    try:
        with open(path, encoding="utf-8") as f:
            return yaml.safe_load(f)
    except FileNotFoundError:
        return None


old_doc, new_doc, rust_doc = load(old_path), load(new_path), load(rust_path)
if not isinstance(old_doc, dict) or not isinstance(new_doc, dict):
    print("(4) python-test.yml is missing or not a mapping")
    sys.exit(1)

# PyYAML reads the bare `on:` key as boolean True (YAML 1.1).
ON = True if True in new_doc or True in old_doc else "on"


def workflow_call(doc):
    """The doc's on.workflow_call mapping, or None when it has none."""
    on = doc.get(ON)
    if not isinstance(on, dict) or not isinstance(on.get("workflow_call"), dict):
        return None
    return on["workflow_call"]


old_wc, new_wc = workflow_call(old_doc), workflow_call(new_doc)
if old_wc is None or new_wc is None:
    # Every other assertion would only repeat this one.
    which = "baseline python-test.yml" if old_wc is None else "python-test.yml"
    print(f"(1) {which} has no on.workflow_call")
    sys.exit(1)


NEW_INPUTS = {"native-package", "native-module"}
NATIVE_GATE = "inputs.native-"
EITHER_GATE = "${{ inputs.native-package != '' || inputs.native-module != '' }}"
PACKAGE_GATE = "${{ inputs.native-package != '' }}"
MODULE_GATE = "${{ inputs.native-module != '' }}"

# (1) inputs
old_in, new_in = old_wc.get("inputs") or {}, new_wc.get("inputs") or {}
for key, spec in old_in.items():
    if key not in new_in:
        fail(1, f"input {key!r} removed")
    elif new_in[key] != spec:
        fail(1, f"input {key!r} changed: {spec!r} -> {new_in[key]!r}")
added = set(new_in) - set(old_in)
if added != NEW_INPUTS:
    fail(1, f"new input keys are {sorted(added)}, expected {sorted(NEW_INPUTS)}")
for key in sorted(NEW_INPUTS & added):
    spec = new_in[key]
    if spec.get("type") != "string" or spec.get("default") != "":
        fail(1, f"input {key!r} must be type string, default '': got {spec!r}")

# (4) every workflow-level key but jobs and on.workflow_call.inputs: name, env,
# defaults, permissions, concurrency, other triggers, workflow_call secrets/outputs
def changed(path, old, new):
    for key in sorted(set(old) | set(new), key=str):
        if old.get(key) != new.get(key):
            fail(4, f"workflow key {path}{key} changed")


changed("", without(old_doc, "jobs", ON), without(new_doc, "jobs", ON))
old_on, new_on = old_doc.get(ON), new_doc.get(ON)
if isinstance(old_on, dict) and isinstance(new_on, dict):
    changed("on.", without(old_on, "workflow_call"), without(new_on, "workflow_call"))
elif old_on != new_on:
    fail(4, "workflow key on changed")
changed("on.workflow_call.", without(old_wc, "inputs"), without(new_wc, "inputs"))

# (4) job id, env, runs-on, timeout-minutes (every job key but steps)
old_jobs, new_jobs = old_doc.get("jobs") or {}, new_doc.get("jobs") or {}
if list(old_jobs) != ["test"] or list(new_jobs) != ["test"]:
    fail(4, f"job ids: old {list(old_jobs)}, new {list(new_jobs)}, expected ['test']")
old_job, new_job = old_jobs.get("test", {}), new_jobs.get("test", {})
for key in sorted((set(old_job) | set(new_job)) - {"steps"}):
    if old_job.get(key) != new_job.get(key):
        fail(4, f"job key {key!r} changed: {old_job.get(key)!r} -> {new_job.get(key)!r}")

# (2) the ungated steps equal the old steps, with the allowed differences only
old_steps = old_job.get("steps", [])
new_steps = new_job.get("steps", [])
ungated = [s for s in new_steps if NATIVE_GATE not in str(s.get("if", ""))]

ECHO_LINE = 'echo "uv sync --locked ${args[*]}"'
PKG_LINE = 'if [[ -n "$NATIVE_PACKAGE" ]]; then args+=(--reinstall-package "$NATIVE_PACKAGE"); fi'


def expected_new(old):
    """The new form of an old step: the old step with its allowed differences applied."""
    want = {k: (dict(v) if isinstance(v, dict) else v) for k, v in old.items()}
    name = old.get("name")
    if name == "Install uv":
        before = "${{ !contains(inputs.runs-on, 'self-hosted') }}"
        if old.get("with", {}).get("enable-cache") != before:
            fail(2, f"baseline Install uv enable-cache is not {before!r}")
        want["with"]["enable-cache"] = "${{ runner.environment != 'self-hosted' }}"
    elif name == "Persistent uv cache (self-hosted)":
        before = "${{ contains(inputs.runs-on, 'self-hosted') }}"
        if old.get("if") != before:
            fail(2, f"baseline persistent uv cache if is not {before!r}")
        want["if"] = "${{ runner.environment == 'self-hosted' }}"
    elif name == "uv sync (locked)":
        want["env"]["NATIVE_PACKAGE"] = "${{ inputs.native-package }}"
        lines = old["run"].split("\n")
        if lines.count(ECHO_LINE) != 1:
            fail(2, f"baseline uv sync run has {lines.count(ECHO_LINE)} echo lines, expected 1")
        else:
            i = lines.index(ECHO_LINE)
            want["run"] = "\n".join(lines[:i] + [PKG_LINE] + lines[i:])
    return want


if len(ungated) != len(old_steps):
    # A pairwise diff after an added or dropped step would only repeat the shift.
    fail(
        2,
        f"{len(ungated)} ungated steps, baseline has {len(old_steps)}: "
        f"{[s.get('name', s.get('uses')) for s in ungated]} vs "
        f"{[s.get('name', s.get('uses')) for s in old_steps]}",
    )
else:
    for i, (old, new) in enumerate(zip(old_steps, ungated)):
        want = expected_new(old)
        step_label = label(old)
        for key in sorted(set(want) | set(new)):
            if want.get(key) != new.get(key):
                fail(2, f"step {i} {step_label!r} key {key!r}: expected {want.get(key)!r}, got {new.get(key)!r}")

# (3) the gated steps: names, gates, places
names = [label(s) for s in new_steps]
gated = [s for s in new_steps if NATIVE_GATE in str(s.get("if", ""))]
GATED = [
    ("Locate this workflow's commit", EITHER_GATE),
    ("Check out the shared scripts", EITHER_GATE),
    ("Set up Rust", PACKAGE_GATE),
    ("Native build env", PACKAGE_GATE),
    ("Check the native package is installed", PACKAGE_GATE),
    ("Import the native module", MODULE_GATE),
]
got = [(s.get("name"), s.get("if")) for s in gated]
if got != GATED:
    fail(3, f"gated steps are {got}, expected {GATED}")

PLACES = [
    ("actions/checkout@v7", ["Locate this workflow's commit", "Check out the shared scripts"], "Install uv"),
    (
        "Set up Python ${{ inputs.python-version }}",
        ["Set up Rust", "Native build env"],
        "App token for private git dependencies",
    ),
    ("uv sync (locked)", ["Check the native package is installed"], "Host-matched installs"),
    ("Host-matched installs", ["Import the native module"], "pyright ratchet"),
]
for before, between, after in PLACES:
    if before not in names or after not in names:
        fail(3, f"anchor {before!r} or {after!r} missing")
        continue
    i, j = names.index(before), names.index(after)
    if names[i + 1 : j] != between:
        fail(3, f"between {before!r} and {after!r}: {names[i + 1:j]}, expected {between}")

by_name = {s.get("name"): s for s in new_steps}
if rust_doc is None:
    fail(3, "rust-pyo3.yml is missing")
else:
    rust_python = ((rust_doc.get("jobs") or {}) if isinstance(rust_doc, dict) else {}).get("python")
    if not isinstance(rust_python, dict):
        fail(3, "rust-pyo3.yml has no python job")
    else:
        rust_steps = {s.get("name"): s for s in rust_python.get("steps") or []}
        for name in ("Locate this workflow's commit", "Check out the shared scripts"):
            mine = {k: v for k, v in by_name.get(name, {}).items() if k != "if"}
            if mine != rust_steps.get(name):
                fail(3, f"{name!r} differs from rust-pyo3.yml's copy")
rust = by_name.get("Set up Rust", {})
if rust.get("run") != "bash .kayghd-ci/.github/scripts/setup-rust.sh" or "env" in rust:
    fail(3, f"Set up Rust must run setup-rust.sh with no env: {rust!r}")
build_env = by_name.get("Native build env", {}).get("run")
want_build_env = (
    'echo "MATURIN_PEP517_ARGS=--locked" >> "$GITHUB_ENV"\n'
    'echo "MATURIN_NO_INSTALL_RUST=1" >> "$GITHUB_ENV"\n'
)
if build_env != want_build_env:
    fail(3, f"Native build env run must be exactly {want_build_env!r}: got {build_env!r}")
pkg = by_name.get("Check the native package is installed", {})
if pkg.get("env") != {"NATIVE_PACKAGE": "${{ inputs.native-package }}"} or "${{" in str(pkg.get("run")):
    fail(3, f"Check the native package is installed must take NATIVE_PACKAGE through env only: {pkg!r}")
imp = by_name.get("Import the native module", {})
want_imp = 'bash .kayghd-ci/.github/scripts/import-check.sh .venv/bin/python "$NATIVE_MODULE"'
if imp.get("run") != want_imp or imp.get("env") != {"NATIVE_MODULE": "${{ inputs.native-module }}"}:
    fail(3, f"Import the native module must run import-check.sh on $NATIVE_MODULE: {imp!r}")

for line in sorted(failures, key=lambda f: f[:3]):
    print(line)
sys.exit(1 if failures else 0)
PY

echo "check-python-test-additive.sh: ok"
