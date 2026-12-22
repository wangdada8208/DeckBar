# Agent & Contributor Guidelines

## Local Hook Setup

Run the hook installer once after cloning to enable the tracked pre-commit hook (`.githooks/pre-commit`):

```sh
scripts/install-hooks.sh
```

This sets `git config core.hooksPath .githooks` and ensures `.githooks/pre-commit` is executable. On every commit, the hook runs `bash scripts/check-source-hygiene.sh` and, if `shellcheck` is installed, lints staged `*.sh` scripts and `.githooks/pre-commit`.

## Local CI Parity Checks

Before opening a pull request, run the same checks enforced by `.github/workflows/ci.yml`:

```sh
bash scripts/check-source-hygiene.sh
swift test
```

On macOS, also verify the full build and app bundle assembly:

```sh
swift build
swift test
scripts/build-app.sh
```
