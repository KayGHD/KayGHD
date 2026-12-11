# Hi

## Rust + PyO3 + maturin: rust-pyo3.yml

A reusable workflow with two jobs. `rust` runs `cargo fmt --check`, `cargo clippy` (all targets, warnings denied) and optionally `cargo test` for each manifest you list, on a pinned toolchain. `python` builds a maturin project into a fresh venv, optionally checks that the native module imports, and runs pytest. Building wheels and publishing them stay in the caller's own workflows.

A minimal caller:

```yaml
jobs:
  rust-pyo3:
    uses: KayGHD/KayGHD/.github/workflows/rust-pyo3.yml@v2
    with:
      check-manifests: |
        core/Cargo.toml
        bindings/python/Cargo.toml
      test-manifests: core/Cargo.toml
      python-project: bindings/python
      native-module: my_ext
      pytest-args: bindings/python/tests -q
```

### Inputs

| Input | Type, default | Contract |
|---|---|---|
| `runs-on` | string, `'["ubuntu-latest"]'` | JSON label list for both jobs. |
| `rust-runs-on` | string, `''` | JSON label list for the `rust` job; empty uses `runs-on`. |
| `python-runs-on` | string, `''` | JSON label list for the `python` job; empty uses `runs-on`. |
| `check-manifests` | string, **required** | Newline list of `Cargo.toml` paths; each gets `cargo fmt --check` and `cargo clippy --locked --all-targets -- -D warnings`. |
| `test-manifests` | string, `''` | Newline list; each gets `cargo test --locked`. Name pyo3-free crates here; a binding crate is clippy-only and is tested through pytest. |
| `cargo-debug` | string, `'0'` | Value of `CARGO_PROFILE_DEV_DEBUG` and `CARGO_PROFILE_TEST_DEBUG`, e.g. `line-tables-only` for backtraces. |
| `python-version` | string, `'3.12'` | Interpreter for the `python` job, which needs 3.11 or later, and `PYO3_PYTHON` for the `rust` job. |
| `python-project` | string, `''` | Directory of the maturin `pyproject.toml`, relative to the repository root. Empty skips the `python` job. |
| `python-install` | string, `'pip'` | `pip` is the only supported value: `uv venv`, then `uv pip install` of the project with its extras. A uv-locked project calls `python-test.yml` with `native-package` instead (see below). |
| `python-extras` | string, `'test'` | Comma-separated extras installed with the project. |
| `native-module` | string, `''` | Dotted module imported before pytest; the job fails if it does not import. |
| `pytest-args` | string, `''` | Appended verbatim to pytest, which runs from the repository root. |
| `timeout-minutes` | number, `60` | Timeout for each job. |

There are no outputs; gate on the job result with `needs:`.

### Caller contract

- A root `rust-toolchain.toml` with an exact `channel` and the components the checks need:

  ```toml
  [toolchain]
  channel = "1.100.1"
  profile = "minimal"
  components = ["clippy", "rustfmt"]
  ```

- A committed `Cargo.lock` for every manifest. Cargo runs with `--locked`, so a stale lockfile fails the job.
- A maturin `pyproject.toml` (when `python-project` is set) whose extras install pytest.
- Dependabot with `package-ecosystem: rust-toolchain` to bump the pinned channel.

### GitHub-hosted runners

On GitHub-hosted runners both jobs restore and save `Swatinem/rust-cache` over the
workspaces of `check-manifests` and `test-manifests`, saving only on the default branch.
Each job caches under its own key. The `python` job's entry holds the release-profile
build artifacts of those workspaces' dependencies (what maturin and the caller's tests
compiled). The workspace crates themselves are rebuilt each run, since rust-cache never
caches them. Under uv's isolated PEP 517 build the pyo3 crates are rebuilt each run too,
since maturin hands cargo a fresh build-env interpreter every time.

### Self-hosted runners

The toolchain lives under the runner's own tool cache (`$RUNNER_TOOL_CACHE/rust`), one writer per home. There is no Rust cache step on self-hosted runners. Send this workflow to full runners only, never to a lint-only (light) runner. The runner `PATH` needs `cc` (rustc links through it), plus `curl` and `sha256sum` for the self-hosted toolchain install.

### Testing a change before `v2` moves

A caller may pin `rust-pyo3.yml@<branch or sha>`. The helper scripts are checked out from that same commit, so the branch under test is exercised as a whole.

### A uv-locked project with an extension

Call `python-test.yml` with `native-package: <dist name>` and `native-module: <module>` for the Python suite with its coverage floor and pyright ratchet, and `rust-pyo3.yml` with `python-project: ''` for fmt, clippy and cargo test. The same caller contract applies: a root `rust-toolchain.toml` and committed `Cargo.lock` files. The self-hosted runner requirements above apply to `native-package` as well.

| `python-test.yml` input | Type, default | Contract |
|---|---|---|
| `native-package` | string, `''` | Distribution name of a maturin package that `uv sync --locked` builds (a path or workspace dependency of the caller's project). Sets up the pinned Rust toolchain and names the package for reinstall, so the build always uses the current Rust source. |
| `native-module` | string, `''` | Dotted module imported from the job venv after the install and before the pyright ratchet; the job fails if it does not import. Usable without `native-package`. |

Testing both backends in one job is the caller's pytest suite, with a CI-only guard that fails when the extension is missing.
