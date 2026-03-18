# pre-commit-file-guard

[![CI](https://github.com/damianoneill/pre-commit-file-guard/actions/workflows/ci.yml/badge.svg)](https://github.com/damianoneill/pre-commit-file-guard/actions/workflows/ci.yml)

A portable shell hook that enforces **"if you change X, you must also update Y"** rules in your repository.

Works in three modes — no tooling required beyond `git` and `sh`:

| Mode                     | Invocation                                | Used by                                                    |
| ------------------------ | ----------------------------------------- | ---------------------------------------------------------- |
| **standalone**           | `./hooks/file-guard.sh --config=...`      | Hand-rolled git hooks (e.g. via `make pre-commit-install`) |
| **CI**                   | `./hooks/file-guard.sh --ci --config=...` | Pipeline scripts                                           |
| **pre-commit framework** | configured in `.pre-commit-config.yaml`   | [pre-commit](https://pre-commit.com) tool                  |

---

## Checks

### `version-bump`

Extracts a version string from the required file using `--extract` (a regex with one capture group) and fails if the value is unchanged between HEAD and the staged index.

Handles common version formats out of the box:

- `version: 0.0.19` (Chart.yaml)
- `version: "=0.0.19"` (FluxCD HelmRelease)
- `"version": "1.2.3"` (package.json)
- `version = "1.2.3"` (pyproject.toml / Cargo.toml)

### `non-empty`

Fails if the required file is absent from the staged index or has no content. Useful for enforcing that a `CHANGELOG.md` or `MIGRATION.md` is touched whenever source files change.

### `regex-match`

Fails if the staged content of the required file does not match the `--pattern` regex. The most flexible check — subsumes `non-empty` and can enforce format rules such as:

- A date stamp exists in CHANGELOG
- A version field conforms to semver
- A required header is present

---

## Arguments

| Flag                | Description                                                                 | Used by checks |
| ------------------- | --------------------------------------------------------------------------- | -------------- |
| `--watch=<glob>`    | Path prefix/glob to watch for changes. Repeat for multiple.                 | all            |
| `--require=<file>`  | File that must be updated when a watched file changes. Repeat for multiple. | all            |
| `--check=<type>`    | Check type: `version-bump`, `non-empty`, `regex-match`                      | all            |
| `--extract=<regex>` | Regex with one capture group to extract the version string                  | `version-bump` |
| `--pattern=<regex>` | Regex that the required file's content must match                           | `regex-match`  |
| `--ci`              | CI mode: diff HEAD vs `origin/develop` (or `$CI_BASE_REF`)                  | all            |
| `--base-ref=<ref>`  | Override the CI base ref (default: `origin/develop`)                        | CI mode        |

---

## Usage

### Standalone / hand-rolled git hook

Call the script directly from your `Makefile` or `.git/hooks/pre-commit`:

```sh
# Makefile target
helm-version-check:
    @./hooks/file-guard.sh \
        --watch=helm/ \
        --require=helm/Chart.yaml \
        --require=cdp-flux/release.yaml \
        --check=version-bump \
        --extract='^\s*version:\s*["=]?([0-9]+\.[0-9]+\.[0-9]+)'
```

Install as a git hook:

```sh
printf '#!/bin/sh\nmake helm-version-check\n' > .git/hooks/pre-commit
chmod +x .git/hooks/pre-commit
```

### CI pipeline

```sh
./hooks/file-guard.sh --ci \
    --watch=helm/ \
    --require=helm/Chart.yaml \
    --require=cdp-flux/release.yaml \
    --check=version-bump \
    --extract='^\s*version:\s*["=]?([0-9]+\.[0-9]+\.[0-9]+)'
```

Override the base ref:

```sh
./hooks/file-guard.sh --ci --base-ref=origin/main \
    --watch=helm/ \
    --require=helm/Chart.yaml \
    --check=version-bump \
    --extract='^\s*version:\s*["=]?([0-9]+\.[0-9]+\.[0-9]+)'
```

### pre-commit framework

Add to your `.pre-commit-config.yaml`:

```yaml
repos:
  - repo: https://github.com/damianoneill/pre-commit-file-guard
    rev: v1.0.0
    hooks:
      # Helm chart version must be bumped when helm/ changes
      - id: file-guard
        alias: helm-version-bump
        args:
          - --watch=helm/
          - --require=helm/Chart.yaml
          - --require=cdp-flux/release.yaml
          - --check=version-bump
          - --extract=^\s*version:\s*["=]?([0-9]+\.[0-9]+\.[0-9]+)

      # CHANGELOG must be touched when src/ changes
      - id: file-guard
        alias: changelog-non-empty
        args:
          - --watch=src/
          - --require=CHANGELOG.md
          - --check=non-empty

      # pyproject.toml version must follow semver when src/ changes
      - id: file-guard
        alias: pyproject-version-format
        args:
          - --watch=src/
          - --require=pyproject.toml
          - --check=regex-match
          - --pattern=^version\s*=\s*"[0-9]+\.[0-9]+\.[0-9]+"
```

---

## Multiple watch paths

Repeat `--watch` to trigger on changes in any of several directories:

```sh
./hooks/file-guard.sh \
    --watch=helm/ \
    --watch=charts/ \
    --require=helm/Chart.yaml \
    --check=version-bump \
    --extract='^\s*version:\s*([0-9]+\.[0-9]+\.[0-9]+)'
```

## Multiple required files

Repeat `--require` to enforce updates across several files:

```sh
./hooks/file-guard.sh \
    --watch=helm/ \
    --require=helm/Chart.yaml \
    --require=cdp-flux/release.yaml \
    --require=CHANGELOG.md \
    --check=version-bump \
    --extract='^\s*version:\s*["=]?([0-9]+\.[0-9]+\.[0-9]+)'
```

Note: when using `--check=non-empty` or `--check=regex-match` with multiple `--require` files, each file is checked independently.

---

## Cross-version sync

When `--check=version-bump` is used with multiple `--require` files, the hook additionally verifies that all required files end up on the **same version** after the bump — catching drift between `Chart.yaml` and `release.yaml`.

---

## Exit codes

| Code | Meaning                                        |
| ---- | ---------------------------------------------- |
| `0`  | No watched files changed, or all checks passed |
| `1`  | One or more checks failed                      |

---

## Running tests

```sh
cd tests
./run_tests.sh
```

Tests use plain shell with a temporary git repository — no external test framework required.

---

## Compatibility

- `sh` (POSIX) — no bash-isms
- Requires: `git`, `grep`, `sed`, `printf`
- Tested on: Linux, macOS
