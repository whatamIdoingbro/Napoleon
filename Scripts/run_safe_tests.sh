#!/bin/bash
# Run only explicitly allowlisted, fixture-only Napoleon tests.
#
# Safety contract:
#   * Scripts/safe-tests.txt is a positive allowlist of full XCTest specifiers.
#   * Every selected name is printed before execution.
#   * Any testReal* name aborts the run.
#   * A discovered non-real test that is not allowlisted aborts the run, so new
#     tests cannot run implicitly after `swift test list` changes.
#   * Tests that were allowlisted but no longer exist also abort.
#
# Usage: Scripts/run_safe_tests.sh [--check]
#   --check  validate and print the selection, but do not execute tests.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

ALLOWLIST="$ROOT/Scripts/safe-tests.txt"
MODE="${1:-run}"
if [[ "$MODE" != "run" && "$MODE" != "--check" ]]; then
    echo "usage: $0 [--check]" >&2
    exit 64
fi
if [[ ! -f "$ALLOWLIST" ]]; then
    echo "ABORT: missing allowlist $ALLOWLIST" >&2
    exit 65
fi

TMPDIR_RUN="$(mktemp -d "${TMPDIR:-/tmp}/napoleon-safe-tests.XXXXXX")"
trap 'rm -rf "$TMPDIR_RUN"' EXIT

# Strip comments/blanks, preserving the exact specifiers.
grep -vE '^[[:space:]]*(#|$)' "$ALLOWLIST" > "$TMPDIR_RUN/allow.txt" || true
if [[ ! -s "$TMPDIR_RUN/allow.txt" ]]; then
    echo "ABORT: allowlist is empty" >&2
    exit 65
fi

# Validate every allowlisted entry before trusting it.
while IFS= read -r spec; do
    if [[ ! "$spec" =~ ^NapoleonTests\.[A-Za-z0-9_]+/test[A-Za-z0-9_]+$ ]]; then
        echo "ABORT: malformed allowlist entry: $spec" >&2
        exit 65
    fi
    if [[ "$spec" == */testReal* ]]; then
        echo "ABORT: forbidden real-environment test in allowlist: $spec" >&2
        exit 65
    fi
done < "$TMPDIR_RUN/allow.txt"

if [[ "$(sort "$TMPDIR_RUN/allow.txt" | uniq -d)" != "" ]]; then
    echo "ABORT: duplicate allowlist entry" >&2
    exit 65
fi

# `swift test list` only builds/loads the test bundle and prints specifiers; it
# does not execute test bodies. That is why this discovery step is safe.
if ! swift test list > "$TMPDIR_RUN/discovered.raw" 2>&1; then
    echo "ABORT: swift test list failed; refusing to guess the test set" >&2
    cat "$TMPDIR_RUN/discovered.raw" >&2
    exit 66
fi

# Keep only real XCTest specifiers. ANSI/build noise is ignored.
grep -oE 'NapoleonTests\.[A-Za-z0-9_]+/test[A-Za-z0-9_]+' "$TMPDIR_RUN/discovered.raw" \
    | sort -u > "$TMPDIR_RUN/discovered.txt" || true
if [[ ! -s "$TMPDIR_RUN/discovered.txt" ]]; then
    echo "ABORT: no test specifiers discovered; refusing to run" >&2
    exit 66
fi

grep -v '/testReal' "$TMPDIR_RUN/discovered.txt" > "$TMPDIR_RUN/safe-discovered.txt" || true
grep '/testReal' "$TMPDIR_RUN/discovered.txt" > "$TMPDIR_RUN/forbidden.txt" || true

bad=0
while IFS= read -r spec; do
    if ! grep -Fxq "$spec" "$TMPDIR_RUN/discovered.txt"; then
        echo "ABORT: allowlisted test does not exist: $spec" >&2
        bad=1
    fi
done < "$TMPDIR_RUN/allow.txt"

while IFS= read -r spec; do
    if ! grep -Fxq "$spec" "$TMPDIR_RUN/allow.txt"; then
        echo "ABORT: discovered safe test is not allowlisted: $spec" >&2
        echo "       Add it deliberately to Scripts/safe-tests.txt after review." >&2
        bad=1
    fi
done < "$TMPDIR_RUN/safe-discovered.txt"

if [[ "$bad" != "0" ]]; then
    echo "ABORT: selection is not a provable subset of the positive allowlist." >&2
    exit 67
fi

allowed_count="$(wc -l < "$TMPDIR_RUN/allow.txt" | tr -d ' ')"
safe_count="$(wc -l < "$TMPDIR_RUN/safe-discovered.txt" | tr -d ' ')"
forbidden_count="$(wc -l < "$TMPDIR_RUN/forbidden.txt" | tr -d ' ')"

echo "Napoleon safe test selection"
echo "  Discovered safe tests: $safe_count"
echo "  Excluded testReal*:    $forbidden_count"
echo "  Selected (allowlist):  $allowed_count"
echo "  Selected names:"
while IFS= read -r spec; do
    echo "    $spec"
done < "$TMPDIR_RUN/allow.txt"

if [[ "$MODE" == "--check" ]]; then
    echo "Selection validated; not running (--check)."
    exit 0
fi

# Anchor the regex to complete specifiers so a short prefix cannot select a
# neighbouring test. XCTest accepts full `Class/test` specifiers.
filter="^($(paste -sd'|' - < "$TMPDIR_RUN/allow.txt"))$"

log="$TMPDIR_RUN/test.log"
set +e
swift test --filter "$filter" 2>&1 | tee "$log"
status=${PIPESTATUS[0]}
set -e

if grep -Eq 'Test Case .*testReal' "$log"; then
    echo "ABORT: a forbidden testReal* test executed despite the allowlist." >&2
    exit 99
fi
exit "$status"
