#!/usr/bin/env bash
# import-check.sh: imports a module with a given interpreter, refuses bad arguments.
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SCRIPT="$REPO_DIR/.github/scripts/import-check.sh"
PY=$(command -v python3)

# mk_stub_python: $SANDBOX/py, an interpreter stand-in that only logs its argv.
mk_stub_python() {
  cat >"$SANDBOX/py" <<'STUB'
#!/bin/sh
echo "py $*" >>"$CALLS_LOG"
exit 0
STUB
  chmod +x "$SANDBOX/py"
}

# I1 import ok
setup_sandbox
run_capture bash "$SCRIPT" "$PY" json
assert_eq 0 "$RC" "I1 exit"
[[ "$OUT" == "json: "* ]] || fail "I1 output starts with the module name: [$OUT]"
[[ "$OUT" == */json/__init__.py ]] || fail "I1 output ends with the module file: [$OUT]"
teardown_sandbox

# I1b dotted submodule prints its own name and file
setup_sandbox
run_capture bash "$SCRIPT" "$PY" json.decoder
assert_eq 0 "$RC" "I1b exit"
[[ "$OUT" == "json.decoder: "* ]] || fail "I1b output starts with the submodule name: [$OUT]"
[[ "$OUT" == */json/decoder.py ]] || fail "I1b output ends with the submodule file: [$OUT]"
teardown_sandbox

# I2 import fails
setup_sandbox
run_capture bash "$SCRIPT" "$PY" no_such_mod_xyz
if ((RC == 0)); then fail "I2 exit: expected non-zero"; fi
assert_contains "$OUT" "ModuleNotFoundError" "I2 traceback"
teardown_sandbox

# I3a no arguments
setup_sandbox
run_capture bash "$SCRIPT"
assert_eq 1 "$RC" "I3a exit"
assert_contains "$OUT" "::error::usage: import-check.sh <python> <module>" "I3a usage"
teardown_sandbox

# I3b one argument: the interpreter never runs
setup_sandbox
mk_stub_python
run_capture bash "$SCRIPT" "$SANDBOX/py"
assert_eq 1 "$RC" "I3b exit"
assert_contains "$OUT" "::error::usage: import-check.sh <python> <module>" "I3b usage"
assert_eq "" "$(<"$CALLS_LOG")" "I3b interpreter never called"
teardown_sandbox

# I3c a non-executable file
setup_sandbox
: >"$SANDBOX/notpy"
chmod 0644 "$SANDBOX/notpy"
run_capture bash "$SCRIPT" "$SANDBOX/notpy" json
assert_eq 1 "$RC" "I3c exit"
assert_contains "$OUT" "::error::'$SANDBOX/notpy' is not an executable interpreter" "I3c message"
teardown_sandbox

finish
