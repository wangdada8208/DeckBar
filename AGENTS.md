# AGENTS.md

This repository uses Swift `6.0.3` (`swift-tools-version: 6.0`) with the bundled `swift format` subcommand, `shellcheck`, and `scripts/check-source-hygiene.sh` for automated CI verification (see `.github/workflows/ci.yml`).

## Local Verification Commands

Run these commands from the repository root before committing or opening a pull request so local checks match CI exactly.

### 1. Source Hygiene

Enforces no shell heredocs in Swift files, `#if os(macOS)` placement for macOS-only imports in `Sources/DeckBarMacOS`, and no unresolved `TODO`/`FIXME` markers:

```bash
scripts/check-source-hygiene.sh
```

### 2. Swift Formatting

Format all Swift sources in place using the root `.swift-format` configuration:

```bash
swift format format --in-place --recursive --parallel Package.swift Sources Tests
```

Verify formatting strictly (matches CI; fails with a diff if any file is not formatted):

```bash
swift format format --in-place --recursive --parallel Package.swift Sources Tests
git diff --exit-code -- Package.swift Sources Tests
```

### 3. Swift Linting

Run strict `swift format` linting across `Package.swift`, `Sources`, and `Tests`:

```bash
swift format lint --recursive --strict --parallel Package.swift Sources Tests
```

### 4. Shell Script Linting

Run `shellcheck` in strict style mode across all repository shell scripts:

```bash
shellcheck --severity=style \
  scripts/build-app.sh \
  scripts/build-dmg.sh \
  scripts/check-source-hygiene.sh \
  scripts/setup-local-signing.sh \
  verification/run-tlc.sh
```

### 5. Build and Tests

Run the Swift test suite:

```bash
swift test
```

## Guidelines

- Do not disable rules in `.swift-format` or add inline warning suppressions to bypass real Swift lint or shellcheck issues.
- Keep macOS-only framework imports in `Sources/DeckBarMacOS` behind `#if os(macOS)` so Linux builds and `scripts/check-source-hygiene.sh` continue to pass.
