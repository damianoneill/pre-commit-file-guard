#!/bin/sh
# run_tests.sh
#
# Test suite for file-guard.sh
# Tests all three check modes (version-bump, non-empty, regex-match)
# and all three invocation patterns (standalone, pre-commit framework, CI)
#
# Usage:
#   ./tests/run_tests.sh
#
# Requirements:
#   - git (for repo setup)
#   - sh (POSIX shell)

set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
HOOK="$SCRIPT_DIR/../hooks/file-guard.sh"
PASS=0
FAIL=0

# ── Colour helpers ────────────────────────────────────────────────────────────
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BOLD='\033[1m'
RESET='\033[0m'

pass() { printf "${GREEN}${BOLD}  PASS${RESET} %s\n" "$*"; PASS=$((PASS + 1)); }
fail() { printf "${RED}${BOLD}  FAIL${RESET} %s\n" "$*"; FAIL=$((FAIL + 1)); }
section() { printf "\n${YELLOW}${BOLD}▶ %s${RESET}\n" "$*"; }

# ── Test harness ─────────────────────────────────────────────────────────────
# assert_exit <expected_exit> <description> -- <cmd> [args...]
assert_exit() {
    expected="$1"; desc="$2"; shift 2
    # shift past the '--' separator
    [ "$1" = "--" ] && shift
    actual=0
    "$@" >/dev/null 2>&1 || actual=$?
    if [ "$actual" = "$expected" ]; then
        pass "$desc"
    else
        fail "$desc (expected exit $expected, got $actual)"
    fi
}

# run_hook <expected_exit> <description> [hook_args...]
run_hook() {
    expected="$1"; desc="$2"; shift 2
    actual=0
    sh "$HOOK" "$@" >/dev/null 2>&1 || actual=$?
    if [ "$actual" = "$expected" ]; then
        pass "$desc"
    else
        fail "$desc (expected exit $expected, got $actual)"
    fi
}

# ── Temp git repo setup ───────────────────────────────────────────────────────
setup_repo() {
    REPO=$(mktemp -d)
    cd "$REPO"
    git init -q
    git config user.email "test@example.com"
    git config user.name "Test"

    # Initial commit with baseline files
    mkdir -p helm cdp-flux src
    printf 'version: 1.0.0\nappVersion: "1.0.0"\n' > helm/Chart.yaml
    printf 'version: "=1.0.0"\n' > cdp-flux/release.yaml
    printf 'name: test-chart\n' > helm/values.yaml
    printf '# Changelog\n\n## v1.0.0\n- initial release\n' > CHANGELOG.md
    printf 'version = "1.0.0"\nname = "myapp"\n' > pyproject.toml
    printf 'package main\n' > src/main.go

    git add .
    git commit -q -m "initial commit"
}

teardown_repo() {
    cd "$SCRIPT_DIR"
    rm -rf "$REPO"
}

# ── Tests: version-bump ───────────────────────────────────────────────────────
section "version-bump: no watched files changed"

setup_repo
# Stage a file outside the watch path
printf 'new content\n' > README.md
git add README.md
run_hook 0 "exits 0 when no watched files changed" \
    --watch=helm/ \
    --require=helm/Chart.yaml \
    --require=cdp-flux/release.yaml \
    --check=version-bump
teardown_repo

section "version-bump: watched file changed, versions bumped correctly"

setup_repo
printf 'name: test-chart\nreplicaCount: 2\n' > helm/values.yaml
printf 'version: 1.0.1\nappVersion: "1.0.1"\n' > helm/Chart.yaml
printf 'version: "=1.0.1"\n' > cdp-flux/release.yaml
git add helm/values.yaml helm/Chart.yaml cdp-flux/release.yaml
run_hook 0 "exits 0 when both versions bumped and match" \
    --watch=helm/ \
    --require=helm/Chart.yaml \
    --require=cdp-flux/release.yaml \
    --check=version-bump
teardown_repo

section "version-bump: watched file changed, Chart.yaml not bumped"

setup_repo
printf 'name: test-chart\nreplicaCount: 2\n' > helm/values.yaml
printf 'version: "=1.0.1"\n' > cdp-flux/release.yaml
git add helm/values.yaml cdp-flux/release.yaml
run_hook 1 "exits 1 when Chart.yaml version not bumped" \
    --watch=helm/ \
    --require=helm/Chart.yaml \
    --require=cdp-flux/release.yaml \
    --check=version-bump
teardown_repo

section "version-bump: watched file changed, release.yaml not bumped"

setup_repo
printf 'name: test-chart\nreplicaCount: 2\n' > helm/values.yaml
printf 'version: 1.0.1\nappVersion: "1.0.1"\n' > helm/Chart.yaml
git add helm/values.yaml helm/Chart.yaml
run_hook 1 "exits 1 when release.yaml version not bumped" \
    --watch=helm/ \
    --require=helm/Chart.yaml \
    --require=cdp-flux/release.yaml \
    --check=version-bump
teardown_repo

section "version-bump: versions bumped but do not match each other"

setup_repo
printf 'name: test-chart\nreplicaCount: 2\n' > helm/values.yaml
printf 'version: 1.0.1\nappVersion: "1.0.1"\n' > helm/Chart.yaml
printf 'version: "=1.0.2"\n' > cdp-flux/release.yaml
git add helm/values.yaml helm/Chart.yaml cdp-flux/release.yaml
run_hook 1 "exits 1 when versions bumped but do not match" \
    --watch=helm/ \
    --require=helm/Chart.yaml \
    --require=cdp-flux/release.yaml \
    --check=version-bump
teardown_repo

section "version-bump: custom --extract pattern"

setup_repo
printf 'name: test-chart\nreplicaCount: 2\n' > helm/values.yaml
printf 'appVersion: "1.0.1"\nversion: 1.0.1\n' > helm/Chart.yaml
printf 'version: "=1.0.1"\n' > cdp-flux/release.yaml
git add helm/values.yaml helm/Chart.yaml cdp-flux/release.yaml
run_hook 0 "exits 0 with custom extract pattern matching appVersion" \
    --watch=helm/ \
    --require=helm/Chart.yaml \
    --check=version-bump \
    "--extract=^\s*appVersion:\s*[\"']?([0-9]+\.[0-9]+\.[0-9]+)"
teardown_repo

# ── Tests: non-empty ──────────────────────────────────────────────────────────
section "non-empty: watched file changed, required file staged and non-empty"

setup_repo
printf 'package main\nfunc main() {}\n' > src/main.go
printf '# Changelog\n\n## v1.0.1\n- added feature\n' > CHANGELOG.md
git add src/main.go CHANGELOG.md
run_hook 0 "exits 0 when required file is staged and non-empty" \
    --watch=src/ \
    --require=CHANGELOG.md \
    --check=non-empty
teardown_repo

section "non-empty: watched file changed, required file not staged"

setup_repo
printf 'package main\nfunc main() {}\n' > src/main.go
git add src/main.go
run_hook 1 "exits 1 when required file not staged" \
    --watch=src/ \
    --require=CHANGELOG.md \
    --check=non-empty
teardown_repo

section "non-empty: watched file changed, required file staged but empty"

setup_repo
printf 'package main\nfunc main() {}\n' > src/main.go
printf '' > CHANGELOG.md
git add src/main.go CHANGELOG.md
run_hook 1 "exits 1 when required file is staged but empty" \
    --watch=src/ \
    --require=CHANGELOG.md \
    --check=non-empty
teardown_repo

section "non-empty: no watched files changed"

setup_repo
printf '# Changelog\n\n## v1.0.1\n- something\n' > CHANGELOG.md
git add CHANGELOG.md
run_hook 0 "exits 0 when no watched files changed" \
    --watch=src/ \
    --require=CHANGELOG.md \
    --check=non-empty
teardown_repo

# ── Tests: regex-match ────────────────────────────────────────────────────────
section "regex-match: required file matches pattern"

setup_repo
printf 'name: test-chart\nreplicaCount: 2\n' > helm/values.yaml
printf 'version = "1.0.1"\nname = "myapp"\n' > pyproject.toml
git add helm/values.yaml pyproject.toml
run_hook 0 "exits 0 when required file content matches pattern" \
    --watch=helm/ \
    --require=pyproject.toml \
    --check=regex-match \
    '--pattern=^version\s*=\s*"[0-9]+\.[0-9]+\.[0-9]+"'
teardown_repo

section "regex-match: required file does not match pattern"

setup_repo
printf 'name: test-chart\nreplicaCount: 2\n' > helm/values.yaml
printf 'version = "latest"\nname = "myapp"\n' > pyproject.toml
git add helm/values.yaml pyproject.toml
run_hook 1 "exits 1 when required file content does not match pattern" \
    --watch=helm/ \
    --require=pyproject.toml \
    --check=regex-match \
    '--pattern=^version\s*=\s*"[0-9]+\.[0-9]+\.[0-9]+"'
teardown_repo

section "regex-match: required file not staged"

setup_repo
printf 'name: test-chart\nreplicaCount: 2\n' > helm/values.yaml
git add helm/values.yaml
run_hook 1 "exits 1 when required file not staged at all" \
    --watch=helm/ \
    --require=pyproject.toml \
    --check=regex-match \
    '--pattern=^version\s*=\s*"[0-9]+\.[0-9]+\.[0-9]+"'
teardown_repo

section "regex-match: no watched files changed"

setup_repo
printf 'version = "1.0.1"\nname = "myapp"\n' > pyproject.toml
git add pyproject.toml
run_hook 0 "exits 0 when no watched files changed" \
    --watch=helm/ \
    --require=pyproject.toml \
    --check=regex-match \
    '--pattern=^version\s*=\s*"[0-9]+\.[0-9]+\.[0-9]+"'
teardown_repo

# ── Tests: pre-commit framework mode (filenames as positional args) ───────────
section "pre-commit framework mode: filenames passed as positional args"

setup_repo
printf 'name: test-chart\nreplicaCount: 2\n' > helm/values.yaml
printf 'version: 1.0.1\nappVersion: "1.0.1"\n' > helm/Chart.yaml
printf 'version: "=1.0.1"\n' > cdp-flux/release.yaml
git add helm/values.yaml helm/Chart.yaml cdp-flux/release.yaml
# Simulate pre-commit injecting staged files as positional args
run_hook 0 "exits 0 in framework mode with versions bumped" \
    --watch=helm/ \
    --require=helm/Chart.yaml \
    --require=cdp-flux/release.yaml \
    --check=version-bump \
    -- helm/values.yaml helm/Chart.yaml cdp-flux/release.yaml
teardown_repo

setup_repo
printf 'name: test-chart\nreplicaCount: 2\n' > helm/values.yaml
git add helm/values.yaml
# Simulate pre-commit injecting only the non-requiring file
run_hook 1 "exits 1 in framework mode when required files not bumped" \
    --watch=helm/ \
    --require=helm/Chart.yaml \
    --require=cdp-flux/release.yaml \
    --check=version-bump \
    -- helm/values.yaml
teardown_repo

setup_repo
printf '# README update\n' > README.md
git add README.md
# Simulate pre-commit passing a file that doesn't match --watch
run_hook 0 "exits 0 in framework mode when no files match watch pattern" \
    --watch=helm/ \
    --require=helm/Chart.yaml \
    --check=version-bump \
    -- README.md
teardown_repo

# ── Tests: multiple --watch patterns ─────────────────────────────────────────
section "multiple --watch patterns"

setup_repo
printf 'package main\nfunc main() {}\n' > src/main.go
printf 'version: 1.0.1\nappVersion: "1.0.1"\n' > helm/Chart.yaml
printf 'version: "=1.0.1"\n' > cdp-flux/release.yaml
git add src/main.go helm/Chart.yaml cdp-flux/release.yaml
run_hook 0 "exits 0 when src/ change triggers version bump" \
    --watch=helm/ \
    --watch=src/ \
    --require=helm/Chart.yaml \
    --require=cdp-flux/release.yaml \
    --check=version-bump
teardown_repo

# ── Tests: missing required args ─────────────────────────────────────────────
section "argument validation"

setup_repo
# --check defaults to version-bump, so missing --check is valid.
# No watched files are staged here, so it exits 0 (skip).
run_hook 0 "exits 0 when --check is omitted (defaults to version-bump, no watched changes)" \
    --watch=helm/ \
    --require=helm/Chart.yaml
teardown_repo

setup_repo
run_hook 1 "exits 1 when --require is missing" \
    --watch=helm/ \
    --check=version-bump
teardown_repo

setup_repo
run_hook 1 "exits 1 when --watch is missing" \
    --require=helm/Chart.yaml \
    --check=version-bump
teardown_repo

setup_repo
run_hook 1 "exits 1 when --check=regex-match has no --pattern" \
    --watch=helm/ \
    --require=pyproject.toml \
    --check=regex-match
teardown_repo

setup_repo
run_hook 1 "exits 1 when --check is unknown value" \
    --watch=helm/ \
    --require=helm/Chart.yaml \
    --check=nonexistent-check
teardown_repo

# ── Summary ───────────────────────────────────────────────────────────────────
printf "\n${BOLD}Results: ${GREEN}%d passed${RESET}, ${RED}%d failed${RESET}\n" "$PASS" "$FAIL"

if [ "$FAIL" -gt 0 ]; then
    exit 1
fi
exit 0
