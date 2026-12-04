#!/usr/bin/env bash
# Imports a module with a given interpreter and prints `<module name>: <module file>`.
#
#   import-check.sh <python> <module>
#
# The exit status is the interpreter's, so an ImportError fails with its traceback.
set -euo pipefail

die() {
  echo "::error::$1"
  exit 1
}

(($# == 2)) || die "usage: import-check.sh <python> <module>"
python=$1
module=$2
[[ -f "$python" && -x "$python" ]] || die "'$python' is not an executable interpreter"

"$python" -c 'import importlib, sys; m = importlib.import_module(sys.argv[1]); print(f"{m.__name__}: {m.__file__}")' "$module"
