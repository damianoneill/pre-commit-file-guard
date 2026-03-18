#!/bin/sh
# file-guard.sh
#
# A generalised pre-commit guard: when watched files change, assert that
# required files are also updated according to a specified check strategy.
#
# Supports three invocation modes:
#
#   1. pre-commit framework (https://pre-commit.com)
#      pre-commit injects staged filenames as positional arguments:
#        file-guard.sh [--watch=<glob>...] [--require=<file>...] \
#                      [--check=<strategy>] [...] \
#                      -- path/to/staged/file1 path/to/staged/file2 ...
#
#   2. Standalone pre-commit hook (.git/hooks/pre-commit)
#        file-guard.sh [--watch=<glob>...] [--require=<file>...] \
#                      [--check=<strategy>] [...]
#        (script calls `git diff --cached --name-only` itself)
#
#   3. CI mode
#        file-guard.sh --ci [--watch=<glob>...] [--require=<file>...] \
#                      [--check=<strategy>] [...]
#        (script calls `git diff <base>...HEAD --name-only` itself)
#
# Arguments (flags):
#   --watch=<glob>      Path prefix or glob to watch for changes. Repeatable.
#                       Example: --watch=helm/
#   --require=<file>    File that must be updated when watched files change.
#                       Repeatable. Example: --require=helm/Chart.yaml
#   --check=<strategy>  Validation strategy. One of:
#                         version-bump  (default) old and new version differ
#                         non-empty     required file is non-empty in new state
#                         regex-match   required file content matches --pattern
#   --extract=<regex>   For version-bump: regex with one capture group to
#                       extract the version string. The first capture group
#                       is used. Defaults to the built-in version: extractor
#                       that handles YAML (bare and ="..." FluxCD style),
#                       JSON ("version": "..."), and TOML (version = "...").
#   --pattern=<regex>   For regex-match: ERE pattern that must match somewhere
#                       in the required file content.
#   --ci                Compare HEAD against remote base branch (CI mode).
#   --base-ref=<ref>    Base ref for CI mode. Defaults to origin/develop.
#                       Can also be set via CI_BASE_REF env var.
#
# Exit codes:
#   0  no watched files changed, or all checks passed
#   1  watched files changed but one or more checks failed

set -e

# ── Colour helpers ────────────────────────────────────────────────────────────
RED='\033[0;31m'
YELLOW='\033[1;33m'
GREEN='\033[0;32m'
BOLD='\033[1m'
RESET='\033[0m'

info()    { printf "${BOLD}[file-guard]${RESET} %s\n" "$*"; }
success() { printf "${GREEN}${BOLD}[file-guard]${RESET}${GREEN} %s${RESET}\n" "$*"; }
warn()    { printf "${YELLOW}${BOLD}[file-guard]${RESET}${YELLOW} %s${RESET}\n" "$*"; }
error()   { printf "${RED}${BOLD}[file-guard]${RESET}${RED} %s${RESET}\n" "$*" >&2; }

# ── Defaults ──────────────────────────────────────────────────────────────────
MODE="staged"       # staged | ci | precommit-framework
CHECK="version-bump"
EXTRACT=""          # empty = use built-in version extractor
PATTERN=""
BASE_REF="${CI_BASE_REF:-origin/develop}"

WATCH_LIST=""       # newline-separated list of watch globs
REQUIRE_LIST=""     # newline-separated list of required files
STAGED_FILES=""     # newline-separated list of changed files (populated below)

# ── Parse arguments ───────────────────────────────────────────────────────────
# Flags are parsed first; any remaining bare paths are treated as pre-commit
# framework injected filenames.
POSITIONAL=""

for arg in "$@"; do
    case "$arg" in
        --ci)
            MODE="ci"
            ;;
        --base-ref=*)
            BASE_REF="${arg#--base-ref=}"
            ;;
        --watch=*)
            val="${arg#--watch=}"
            WATCH_LIST="${WATCH_LIST}${val}
"
            ;;
        --require=*)
            val="${arg#--require=}"
            REQUIRE_LIST="${REQUIRE_LIST}${val}
"
            ;;
        --check=*)
            CHECK="${arg#--check=}"
            ;;
        --extract=*)
            EXTRACT="${arg#--extract=}"
            ;;
        --pattern=*)
            PATTERN="${arg#--pattern=}"
            ;;
        --*)
            warn "Unknown flag: ${arg} (ignored)"
            ;;
        *)
            # Bare path — injected by pre-commit framework
            POSITIONAL="${POSITIONAL}${arg}
"
            ;;
    esac
done

# ── Validate check strategy ───────────────────────────────────────────────────
case "$CHECK" in
    version-bump|non-empty|regex-match) ;;
    *)
        error "Unknown --check strategy: '${CHECK}'"
        error "Valid strategies: version-bump, non-empty, regex-match"
        exit 1
        ;;
esac

if [ "$CHECK" = "regex-match" ] && [ -z "$PATTERN" ]; then
    error "--check=regex-match requires --pattern=<regex>"
    exit 1
fi

# ── Validate required args ────────────────────────────────────────────────────
if [ -z "$WATCH_LIST" ]; then
    error "At least one --watch=<glob> is required"
    exit 1
fi

if [ -z "$REQUIRE_LIST" ]; then
    error "At least one --require=<file> is required"
    exit 1
fi

# ── Resolve staged/changed file list ─────────────────────────────────────────
if [ -n "$POSITIONAL" ]; then
    # Bare positional args are unexpected with pass_filenames: false but handle
    # gracefully by treating them as the staged file list
    STAGED_FILES="$POSITIONAL"
    info "Standalone mode: using provided file list (${#} files)"
elif [ "$MODE" = "ci" ]; then
    info "CI mode: comparing HEAD against ${BASE_REF}"
    if ! git rev-parse --verify "${BASE_REF}" > /dev/null 2>&1; then
        warn "Base ref '${BASE_REF}' not found — skipping file-guard check"
        exit 0
    fi
    STAGED_FILES=$(git diff --name-only "${BASE_REF}...HEAD" 2>/dev/null || true)
else
    # Standalone staged mode
    info "Standalone mode: reading staged files from git index"
    STAGED_FILES=$(git diff --cached --name-only 2>/dev/null || true)
fi

# ── Helper: get file content at old revision ─────────────────────────────────
get_old_content() {
    # $1 = file path
    if [ "$MODE" = "ci" ]; then
        git show "${BASE_REF}:${1}" 2>/dev/null || true
    else
        git show "HEAD:${1}" 2>/dev/null || true
    fi
}

# ── Helper: get file content at new revision ─────────────────────────────────
get_new_content() {
    # $1 = file path
    if [ "$MODE" = "ci" ]; then
        git show "HEAD:${1}" 2>/dev/null || true
    elif [ "$MODE" = "staged" ]; then
        # Standalone mode (and pre-commit framework with pass_filenames: false):
        # confirm the file is actually staged before reading.
        # git show ":file" would silently fall back to HEAD if not staged.
        if git ls-files --error-unmatch "$1" > /dev/null 2>&1 && \
           git diff --cached --name-only | grep -qF "$1"; then
            git show ":${1}" 2>/dev/null || true
        else
            # File is not staged — return empty to signal absence
            true
        fi
    fi
}

# ── Helper: extract version using built-in or custom regex ───────────────────
# Handles:
#   version: 1.2.3                  (YAML bare)
#   version: "=1.2.3"               (FluxCD HelmRelease)
#   version: "1.2.3"                (YAML quoted)
#   "version": "1.2.3"              (JSON)
#   version = "1.2.3"               (TOML)
#   version = '1.2.3'               (TOML single-quoted)
extract_version() {
    content="$1"
    if [ -n "$EXTRACT" ]; then
        # User-supplied regex: use first capture group via sed
        printf '%s' "$content" \
            | grep -E "$EXTRACT" \
            | head -1 \
            | sed -E "s/${EXTRACT}/\1/" \
            | tr -d '[:space:]'
    else
        # Built-in extractor
        printf '%s' "$content" \
            | grep -E '^\s*"?version"?\s*[:=]' \
            | head -1 \
            | sed 's/.*[:=][[:space:]]*//' \
            | tr -d '"'"'" \
            | sed 's/^=//' \
            | tr -d '[:space:]'
    fi
}

# ── Check whether any watched files changed ───────────────────────────────────
WATCHED_CHANGES=""

while IFS= read -r watch_glob; do
    [ -z "$watch_glob" ] && continue
    matches=$(printf '%s\n' "$STAGED_FILES" | grep "^${watch_glob}" || true)
    if [ -n "$matches" ]; then
        WATCHED_CHANGES="${WATCHED_CHANGES}${matches}
"
    fi
done << EOF
$WATCH_LIST
EOF

if [ -z "$WATCHED_CHANGES" ]; then
    success "No watched file changes detected — skipping checks"
    exit 0
fi

info "Watched changes detected:"
printf '%s\n' "$WATCHED_CHANGES" | grep -v '^$' | sed 's/^/  /'

# ── Run checks against each required file ────────────────────────────────────
FAILED=0

while IFS= read -r req_file; do
    [ -z "$req_file" ] && continue

    info "Checking ${req_file} (strategy: ${CHECK})..."

    case "$CHECK" in

        # ── version-bump ─────────────────────────────────────────────────────
        version-bump)
            old_content=$(get_old_content "$req_file")
            new_content=$(get_new_content "$req_file")

            new_version=$(extract_version "$new_content")
            old_version=$(extract_version "$old_content")

            if [ -z "$new_content" ]; then
                error "${req_file}: file is not staged"
                error "  Watched files were modified — please stage ${req_file} with an updated version"
                FAILED=1
            elif [ -z "$new_version" ]; then
                error "${req_file}: could not extract version from staged content"
                if [ -n "$EXTRACT" ]; then
                    error "  using --extract pattern: ${EXTRACT}"
                else
                    error "  using built-in extractor (YAML/JSON/TOML version field)"
                    error "  use --extract=<regex> to supply a custom extraction pattern"
                fi
                FAILED=1
            elif [ -z "$old_version" ]; then
                success "${req_file}: new file with version '${new_version}' ✓"
            elif [ "$old_version" = "$new_version" ]; then
                error "${req_file}: version '${new_version}' is unchanged"
                error "  Watched files were modified — please bump the version in ${req_file}"
                FAILED=1
            else
                success "${req_file}: version bumped ${old_version} → ${new_version} ✓"
                # Record new version for cross-file sync check (key=file, value=version)
                VERSIONS_NEW="${VERSIONS_NEW}${req_file}=${new_version}
"
            fi
            ;;

        # ── non-empty ────────────────────────────────────────────────────────
        non-empty)
            new_content=$(get_new_content "$req_file")

            if [ -z "$new_content" ]; then
                error "${req_file}: file is missing or empty in staged content"
                error "  Watched files were modified — ${req_file} must be non-empty"
                FAILED=1
            else
                success "${req_file}: is non-empty ✓"
            fi
            ;;

        # ── regex-match ──────────────────────────────────────────────────────
        regex-match)
            new_content=$(get_new_content "$req_file")

            if [ -z "$new_content" ]; then
                error "${req_file}: file is missing or empty in staged content"
                FAILED=1
            elif printf '%s' "$new_content" | grep -qE "$PATTERN"; then
                success "${req_file}: matches pattern '${PATTERN}' ✓"
            else
                error "${req_file}: content does not match pattern '${PATTERN}'"
                error "  Watched files were modified — ${req_file} must match the required pattern"
                FAILED=1
            fi
            ;;
    esac

done << EOF
$REQUIRE_LIST
EOF

# ── Cross-file version sync (version-bump only, multiple --require files) ─────
if [ "$CHECK" = "version-bump" ] && [ "$FAILED" -eq 0 ]; then
    VERSIONS_NEW="${VERSIONS_NEW:-}"
    if [ -n "$VERSIONS_NEW" ]; then
        FIRST_VER=""
        FIRST_FILE=""
        SYNC_FAILED=0
        while IFS='=' read -r rfile rver; do
            [ -z "$rfile" ] && continue
            if [ -z "$FIRST_VER" ]; then
                FIRST_VER="$rver"
                FIRST_FILE="$rfile"
            elif [ "$rver" != "$FIRST_VER" ]; then
                error "Version mismatch between required files:"
                error "  ${FIRST_FILE}: ${FIRST_VER}"
                error "  ${rfile}: ${rver}"
                error "All required files must carry the same version"
                SYNC_FAILED=1
            fi
        done << SYNCEOF
$VERSIONS_NEW
SYNCEOF
        if [ "$SYNC_FAILED" -eq 0 ] && [ -n "$FIRST_VER" ]; then
            success "All required files are in sync at version ${FIRST_VER} ✓"
        else
            FAILED=1
        fi
    fi
fi

# ── Final result ──────────────────────────────────────────────────────────────
if [ "$FAILED" -ne 0 ]; then
    error ""
    error "file-guard check failed. Watched paths that triggered this check:"
    printf '%s\n' "$WATCHED_CHANGES" | grep -v '^$' | sed 's/^/    /'
    error "Required files that must be updated:"
    printf '%s\n' "$REQUIRE_LIST" | grep -v '^$' | sed 's/^/    /'
    exit 1
fi

exit 0
