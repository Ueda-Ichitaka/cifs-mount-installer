#!/usr/bin/env bash
# run-all.sh - runs every bash test file in tests/ and reports the overall result.
# Exists as the single entry point for checking the tooling before installing
# it; the archived Python helper under archive/ is not part of this run.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
failed=0
for t in "$here"/test_*.sh; do
    echo "### $(basename "$t")"
    bash "$t" || failed=$((failed + 1))
    echo
done
if [ "$failed" -eq 0 ]; then echo "all test files passed"; else echo "$failed test file(s) failed"; fi
[ "$failed" -eq 0 ]
